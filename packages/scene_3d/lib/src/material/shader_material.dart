import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/gpu/storage_buffer.dart';

import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/engine_lighting.dart';
import 'package:scene_3d/src/material/instance_attributes.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/material/shader_interface.dart';
import 'package:scene_3d/src/material/shader_stage.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show FmatType;
import 'package:scene_3d/src/render/custom_render_pass.dart' show RenderInput;
import 'package:scene_3d/src/texture/texture2d.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/shader_uniform_bindings.dart'
    show PackedFloatBlocks, defaultSamplerOptions, linearClampSamplerOptions;

/// Inputs for a custom fragment shader under a planar reflector.
/// {@category Materials}
enum PlanarReflectionInput {
  /// The mirrored HDR color and capture transform.
  color,

  /// Also render the reflected view's opaque linear depth.
  colorAndDepth,
}

/// Scalar/vector type supplied once per instance to a raw shader pair.
/// {@category Materials}
enum ShaderInstanceAttributeType { float, vec2, vec3, vec4 }

/// A named custom value appended to an instanced mesh's instance record.
/// {@category Materials}
class ShaderInstanceAttribute {
  /// Creates a raw shader instance attribute declaration.
  const ShaderInstanceAttribute(this.name, this.type);

  /// Shader input suffix. The vertex shader receives `instance_<name>`.
  final String name;

  /// Number of components supplied for each instance.
  final ShaderInstanceAttributeType type;
}

/// A [Material] backed by a caller-supplied fragment shader.
///
/// `ShaderMaterial` is the foundation for writing custom materials in
/// flutter_scene. Use it when [UnlitMaterial] and
/// [PhysicallyBasedMaterial] don't cover what you need: stylized
/// shading, custom alpha modes, screen-space effects, vertex-painted
/// looks, and so on.
///
/// ## Authoring a custom material
///
/// 1. Write a fragment shader. It should consume the engine's
///    standard vertex outputs and declare its own uniform blocks /
///    samplers for any parameters. See `doc/materials.md` for the full
///    contract.
/// 2. Compile the shader through the `flutter_gpu_shaders` build hook with
///    `ShaderBundleAssetMode.dataAssetsRequired`. The generated
///    `.shaderbundle` is a managed DataAsset, not a source file.
/// 3. Load the bundle at runtime with
///    `await gpu.loadShaderLibraryAsync('packages/<package>/flutter_gpu_shaders/shaderbundles/<name>.shaderbundle')` and
///    pull out the fragment shader entry.
/// 4. Construct a `ShaderMaterial` pointing at the shader, populate
///    its uniform blocks and textures by name, and attach it to a
///    [MeshPrimitive].
///
/// ## Engine-bound resources available to your fragment shader
///
/// These vertex outputs are written by the engine's standard vertex
/// shader and are always available as `in` declarations in your
/// fragment shader (the names are part of the engine contract):
///
/// ```glsl
/// in vec3 v_position;        // world space
/// in vec3 v_normal;          // world space (not necessarily unit)
/// in vec3 v_viewvector;      // camera_position - vertex_position, world space
/// in vec2 v_texture_coords;
/// in vec2 v_texture_coords_1;
/// in vec4 v_color;           // per-vertex color, white when absent
/// in vec4 v_tangent;         // world tangent + bitangent sign, zero when absent
/// ```
///
/// Setting [useEnvironment] to `true` makes the engine bind the active
/// environment's IBL textures by their standard names when your fragment
/// shader declares them, `prefiltered_radiance` and `brdf_lut`. Declare
/// `brdf_lut` as `sampler2D`, and `prefiltered_radiance` as `RadianceSampler`
/// (from `texture.glsl`), whose type follows the environment layout the
/// backend built. Sample it with
/// `SampleRadianceEnv(prefiltered_radiance, direction, roughness)`, and build a
/// second bundle entry defining `FLUTTER_SCENE_RADIANCE_CUBE` to pass as
/// `radianceCubeFragmentShader`, or a cubemap environment binds to a sampler
/// type the shader cannot read. See `doc/materials.md` for the full contract.
/// The diffuse irradiance SH coefficients are not bound generically; declare
/// them in your own uniform block if you need them.
///
/// ## Per-instance attributes
///
/// [ShaderInstanceAttribute] declarations widen the instance-rate vertex
/// buffer of every `InstancedMesh` this material draws. Declare each one in
/// your vertex shader as an `in` input named `instance_<name>`, and set its
/// value per instance with `InstancedMesh.setInstanceAttribute`. A `vec3`
/// occupies four floats in the record, as it does in a `.fmat`.
///
/// The engine's standard vertex shader does not declare these inputs, so a
/// material declaring attributes supplies its own `vertexShader` (and a
/// skinned or depth variant for the meshes it draws in those passes).
///
/// TODO(shader-instance-attributes): fail the draw when a material declares
/// attributes with no vertex shader to read them, the way the `.fmat` parser
/// rejects the same pairing.
///
/// ## Uniform block packing
///
/// Flutter GPU resolves uniform blocks by name (via
/// [gpu.Shader.getUniformSlot]) but the block's contents are a flat
/// byte buffer that your code packs and the GPU interprets according
/// to the shader's std140 layout. Common rules:
///
/// * `float`, `int`, `bool` occupy 4 bytes.
/// * `vec2` occupies 8 bytes aligned to 8.
/// * `vec3`, `vec4` occupy 16 bytes aligned to 16.
/// * `mat4` occupies 64 bytes; `mat3` occupies 48 bytes laid out as
///   three `vec4` columns (12 bytes of padding).
/// * Array elements stride to the next 16 bytes.
///
/// Put a `Float32List` together that matches the block's declared
/// member order (including padding) and pass it via
/// [setUniformBlock].
///
/// TODO(fmat-codegen): generate this packing from the shader's
/// reflection at build time so callers don't write it by hand, the
/// way `FmatMaterial` packs a `.fmat`.
/// {@category Materials}
class ShaderMaterial extends Material {
  /// Creates a [ShaderMaterial] wrapping [fragmentShader].
  ///
  /// The shader is typically loaded from a `.shaderbundle` produced
  /// by `flutter_gpu_shaders`. May be omitted at construction and
  /// assigned later via [setFragmentShader]; rendering throws until a
  /// shader is set. Set [useEnvironment] to `true` to have the engine
  /// bind the scene environment's IBL textures by their standard
  /// names, and pass `instanceAttributes` to widen the instance record
  /// this material's instanced meshes carry.
  ShaderMaterial({
    gpu.Shader? fragmentShader,
    gpu.Shader? radianceCubeFragmentShader,
    gpu.Shader? vertexShader,
    gpu.Shader? skinnedVertexShader,
    gpu.Shader? depthVertexShader,
    this.useEnvironment = false,
    this.planarReflection,
    this.cullingMode = gpu.CullMode.backFace,
    this.windingOrder = gpu.WindingOrder.counterClockwise,
    this.isOpaqueOverride = true,
    this.writeTranslucentDepth = false,
    Set<RenderInput> sceneInputs = const {},
    List<ShaderInstanceAttribute> instanceAttributes = const [],
    this.debugViews = false,
  }) : _sceneInputs = _normalizeSceneInputs(sceneInputs),
       _instanceAttributes = _buildInstanceAttributes(instanceAttributes) {
    // A material constructed with inputs is not in the frame's cached summary
    // yet. Attaching it to a mounted mesh invalidates through the mesh
    // component, but constructing before the first render does not, so cover
    // the declaration itself.
    if (_sceneInputs.isNotEmpty) {
      markMaterialSceneInputsChanged();
    }
    if (fragmentShader != null) {
      setFragmentShader(fragmentShader);
    }
    setRadianceCubeFragmentShader(radianceCubeFragmentShader);
    setVertexShader(vertexShader);
    setVertexShader(skinnedVertexShader, variant: MeshVariant.skinned);
    setVertexShader(depthVertexShader, variant: MeshVariant.depth);
  }

  // Reads the stage interfaces of the libraries this material's shaders came
  // from, so the pipeline build can check them. The scene holds its frames
  // until that lands rather than drawing a pairing it has not checked.
  @override
  void setFragmentShader(gpu.Shader shader) {
    super.setFragmentShader(shader);
    requestStageInterfaces([shader]);
  }

  @override
  void setRadianceCubeFragmentShader(gpu.Shader? shader) {
    super.setRadianceCubeFragmentShader(shader);
    requestStageInterfaces([shader]);
  }

  @internal
  @override
  bool get awaitsDeferredResources => stageInterfacesPending;

  /// Whether the engine should bind the active environment's IBL textures
  /// (`prefiltered_radiance`, `brdf_lut`) when the fragment shader
  /// declares them. Defaults to `false`.
  bool useEnvironment;

  /// Requests `planar_reflection` and `PlanarReflectionInfo` in the fragment shader.
  ///
  /// The block holds a world-to-clip mat4 and a vec4 with the active flag,
  /// maximum mip, roughness cutoff and depth flag. With
  /// [PlanarReflectionInput.colorAndDepth], also declare the sampler2D
  /// `planar_reflection_depth`. Its red channel is linear depth in world
  /// units along the reflected camera's forward axis. Both flags are zero
  /// without a capture and inside other mirrors.
  final PlanarReflectionInput? planarReflection;

  @internal
  @override
  bool get usesPlanarReflection => planarReflection != null;

  @internal
  @override
  bool get usesPlanarReflectionDepth =>
      planarReflection == PlanarReflectionInput.colorAndDepth;

  /// Backface culling mode applied before drawing. Defaults to
  /// [gpu.CullMode.backFace] to match the standard materials.
  gpu.CullMode cullingMode;

  /// Triangle winding order. Defaults to [gpu.WindingOrder.counterClockwise] to
  /// project right-handed model-space Counter-Clockwise (CCW) front faces.
  gpu.WindingOrder windingOrder;

  /// Whether the fragment shader defines `FLUTTER_SCENE_DEBUG_VIEWS`,
  /// includes `material_debug.glsl`, and selects its output through
  /// `DebugViewOutput()`, so the scene's surface debug views can show its
  /// resolved surface. Defaults to `false`, in which case an active view draws
  /// this material through the engine's fallback debug shader (geometry and
  /// identity channels only).
  final bool debugViews;

  @override
  bool get participatesInDebugViews => debugViews;

  /// Whether this material participates in the opaque pass.
  ///
  /// Returned from [isOpaque]. Set to `false` for translucent
  /// materials, which the encoder defers to the back-to-front
  /// translucent pass with alpha blending.
  bool isOpaqueOverride;

  /// Writes depth during the translucent pass so a refractive surface can
  /// occlude itself and later translucent draws. Opaque draws always write depth.
  ///
  /// {@category Materials}
  final bool writeTranslucentDepth;

  @internal
  @override
  bool get translucentDepthWrite => writeTranslucentDepth;

  /// The inputs a material may declare. The rest of [RenderInput] is for
  /// custom render passes; a material asking for one would neither bind
  /// anything nor make the engine produce it, while still costing the frame
  /// its cached whole-scene summary.
  static const _materialInputs = <RenderInput>{
    RenderInput.opaqueSceneColor,
    RenderInput.filteredSceneColor,
    RenderInput.depth,
  };

  static Set<RenderInput> _normalizeSceneInputs(Set<RenderInput> value) {
    for (final input in value) {
      if (!_materialInputs.contains(input)) {
        throw ArgumentError.value(
          input,
          'sceneInputs',
          'a material can declare only ${_materialInputs.join(', ')}. '
              'The rest of RenderInput is for CustomRenderPass.inputs',
        );
      }
    }
    // The filtered atlas is built from the scene-color snapshot, so asking for
    // it asks for that too. `.fmat` normalizes the same way; doing it here
    // keeps one meaning of the set no matter which path declared it.
    final normalized = {...value};
    if (normalized.contains(RenderInput.filteredSceneColor)) {
      normalized.add(RenderInput.opaqueSceneColor);
    }
    // Copied and frozen so a caller mutating the set it passed in, or the set
    // this hands back, cannot change what the material asks for behind the
    // invalidation below.
    return Set.unmodifiable(normalized);
  }

  Set<RenderInput> _sceneInputs;

  /// Per-frame engine textures this material samples.
  ///
  /// [RenderInput.opaqueSceneColor] binds `scene_opaque_color`, the scene
  /// composed behind this draw, [RenderInput.filteredSceneColor] adds its
  /// roughness-filtered atlas as `scene_filtered_color` (and implies the
  /// snapshot), and [RenderInput.depth] binds `scene_depth`, the opaque
  /// geometry's linear view-space depth. Together they are what a translucent
  /// surface needs for refraction and depth-fade absorption.
  ///
  /// Include `<scene_inputs.glsl>` to get the samplers and their accessors
  /// rather than declaring them by hand. It gates each read on whether the
  /// engine produced the input this frame, which a raw shader cannot otherwise
  /// know, and it derives the screen UV from a `SceneInputInfo` block the
  /// engine binds. Hand-rolling that means sampling an opaque-white placeholder
  /// on the frames an input is missing.
  ///
  /// **Declaring an input the shader does not sample is a crash, not a
  /// no-op.** A declared-but-unsampled sampler is eliminated by the compiler
  /// while the runtime reflection still lists it, and the bind then writes into
  /// a slot that does not exist. Keep this set and the shader's
  /// `FLUTTER_SCENE_*` defines in step.
  ///
  /// This is a declaration, not a per-frame knob. Producing an input is not
  /// free: [RenderInput.depth] forces the depth prepass, and the scene-color
  /// inputs split the scene pass around every screen-reading layer. Any
  /// non-empty set also moves the frame off its cached whole-scene answer onto
  /// a per-view collection, and each change re-summarizes the whole scene.
  @override
  Set<RenderInput> get sceneInputs => _sceneInputs;

  set sceneInputs(Set<RenderInput> value) {
    final normalized = _normalizeSceneInputs(value);
    if (setEquals(_sceneInputs, normalized)) return;
    _sceneInputs = normalized;
    // The frame's input set is summarized across materials and cached, so a
    // change has to invalidate it or the engine keeps producing (or skipping)
    // last frame's buffers.
    markMaterialSceneInputsChanged();
  }

  final Map<String, ByteData> _uniformBlocks = {};
  final Map<String, _BoundTexture> _textures = {};
  final Map<String, ByteData> _vertexUniformBlocks = {};
  final PackedFloatBlocks _packed = PackedFloatBlocks();
  final PackedFloatBlocks _vertexPacked = PackedFloatBlocks();
  final Map<String, _BoundTexture> _vertexTextures = {};
  final Map<MeshVariant, gpu.Shader> _vertexShaders = {};
  final InstanceAttributeSchema? _instanceAttributes;

  static InstanceAttributeSchema? _buildInstanceAttributes(
    List<ShaderInstanceAttribute> declarations,
  ) {
    if (declarations.isEmpty) return null;
    final names = <String>{};
    final slots = <InstanceAttributeSlot>[];
    var offset = 0;
    for (final declaration in declarations) {
      if (declaration.name.isEmpty || !names.add(declaration.name)) {
        throw ArgumentError.value(
          declaration.name,
          'instanceAttributes',
          'Names must be non-empty and unique.',
        );
      }
      final type = switch (declaration.type) {
        ShaderInstanceAttributeType.float => FmatType.float_,
        ShaderInstanceAttributeType.vec2 => FmatType.vec2,
        ShaderInstanceAttributeType.vec3 => FmatType.vec3,
        ShaderInstanceAttributeType.vec4 => FmatType.vec4,
      };
      slots.add(
        InstanceAttributeSlot(
          name: declaration.name,
          type: type,
          floatOffset: offset,
        ),
      );
      offset += type == FmatType.vec3 ? 4 : type.componentCount;
    }
    return InstanceAttributeSchema(slots);
  }

  /// The schema built from the `instanceAttributes` declarations, or null
  /// when this material declared none.
  @override
  InstanceAttributeSchema? get instanceAttributes => _instanceAttributes;

  PackedFloatBlocks _packedFor(ShaderStage stage) =>
      stage == ShaderStage.vertex ? _vertexPacked : _packed;

  Map<String, ByteData> _blocksFor(ShaderStage stage) =>
      stage == ShaderStage.vertex ? _vertexUniformBlocks : _uniformBlocks;

  Map<String, _BoundTexture> _texturesFor(ShaderStage stage) =>
      stage == ShaderStage.vertex ? _vertexTextures : _textures;

  /// Assigns the vertex shader this material draws [variant] meshes with, or
  /// clears it when [shader] is null.
  ///
  /// With no vertex shader the engine's standard one runs, which is the
  /// fragment-only workflow. Supplying one takes over the vertex stage for
  /// that mesh kind, and the shader must then satisfy the engine contract
  /// (see `doc/materials.md`): it declares the `FrameInfo` block, the
  /// attributes its geometry's layout provides, and the `v_*` outputs the
  /// fragment stage reads.
  ///
  /// A mesh kind with no shader falls back to the engine's, so a material can
  /// customize static meshes and leave skinned ones alone. Supply
  /// [MeshVariant.depth] when the vertex stage moves geometry and the shadow
  /// and depth passes should see the same displacement.
  void setVertexShader(
    gpu.Shader? shader, {
    MeshVariant variant = MeshVariant.unskinned,
  }) {
    if (shader == null) {
      _vertexShaders.remove(variant);
      return;
    }
    _vertexShaders[variant] = shader;
    requestStageInterfaces([shader]);
  }

  /// The vertex shader assigned for [variant], or null when the engine's
  /// standard one runs.
  gpu.Shader? vertexShaderFor(MeshVariant variant) => _vertexShaders[variant];

  final Set<MeshVariant> _warnedMissingVariants = <MeshVariant>{};

  @override
  gpu.Shader? materialVertexShader(String variant) {
    final kind = MeshVariant.fromName(variant);
    final shader = _vertexShaders[kind];
    // Falling back to the engine's shader is fine when the fragment shader
    // only reads engine varyings, and fatal when it reads one this material's
    // own vertex shader writes: the engine's does not write it, and pipeline
    // creation fails with a backend interface error naming an anonymous
    // location. Say which variant is missing while the author can still act
    // on it. Debug-only, and once per variant.
    assert(() {
      if (shader == null && _vertexShaders.isNotEmpty) {
        _warnMissingVertexVariant(kind);
      }
      return true;
    }());
    return shader;
  }

  // Validates a uniform block against the shader's reflection before binding
  // it. Debug-only (the reflection lookup is a native call, and it must stay
  // fresh across a shader hot reload rather than being memoized), and it turns
  // two silent-or-fatal mistakes into named exceptions: a block the shader
  // does not declare, and a buffer smaller than the block's std140 size.
  bool _checkBlock(
    gpu.UniformSlot slot,
    String name,
    ByteData bytes,
    ShaderStage stage,
  ) {
    final size = slot.sizeInBytes;
    if (size == null) {
      throw StateError(
        'ShaderMaterial: the ${stage.name} shader declares no uniform block '
        'named "$name". Check the spelling (a block binds by its type name, '
        'not its instance name), and note that a block nothing in the shader '
        'reads is optimized out and reflects as absent.',
      );
    }
    if (bytes.lengthInBytes < size) {
      throw StateError(
        'ShaderMaterial: uniform block "$name" on the ${stage.name} shader '
        'needs $size bytes but was given ${bytes.lengthInBytes}. std140 pads '
        'a vec3 to 16 bytes and strides array elements to 16, so a packed '
        'Float32List is usually short; see the std140 table in '
        'doc/materials.md.',
      );
    }
    return true;
  }

  void _warnMissingVertexVariant(MeshVariant kind) {
    if (!_warnedMissingVariants.add(kind)) return;
    debugPrint(missingVertexVariantMessage(_vertexShaders.keys, kind));
  }

  /// Assign the byte contents of a uniform block by name.
  ///
  /// [bytes] must already match the block's std140 layout. Replacing
  /// an existing assignment overrides the previous value. Pass `null`
  /// to clear the binding. [stage] picks which shader the block binds
  /// against; a block declared in both stages must be set for both.
  void setUniformBlock(
    String name,
    ByteData? bytes, {
    ShaderStage stage = ShaderStage.fragment,
  }) {
    _packedFor(stage).release(name);
    final blocks = _blocksFor(stage);
    if (bytes == null) {
      blocks.remove(name);
    } else {
      blocks[name] = bytes;
    }
  }

  /// Convenience wrapper around [setUniformBlock] that packs a list
  /// of float values. The caller is still responsible for std140
  /// padding; see the class doc.
  void setUniformBlockFromFloats(
    String name,
    List<double> floats, {
    ShaderStage stage = ShaderStage.fragment,
  }) {
    final blocks = _blocksFor(stage);
    blocks[name] = _packedFor(stage).pack(name, blocks[name], floats);
  }

  /// Read back a previously-set uniform block, or `null` when none
  /// has been set.
  ByteData? getUniformBlock(
    String name, {
    ShaderStage stage = ShaderStage.fragment,
  }) {
    _packedFor(stage).release(name);
    return _blocksFor(stage)[name];
  }

  /// All currently-bound fragment uniform block names, in insertion order.
  Iterable<String> get uniformBlockNames => _uniformBlocks.keys;

  /// All currently-bound vertex uniform block names, in insertion order.
  Iterable<String> get vertexUniformBlockNames => _vertexUniformBlocks.keys;

  /// Assign a texture to a sampler uniform by name.
  ///
  /// [texture] accepts a raw [gpu.Texture] (the low-level custom-shader path),
  /// a [Texture2D], or a `RenderTexture` (sampled live; an explicit [sampler]
  /// overrides the source's own sampling). Pass `null` to clear the binding.
  void setTexture(
    String name,
    Object? texture, {
    gpu.SamplerOptions? sampler,
    ShaderStage stage = ShaderStage.fragment,
  }) {
    final textures = _texturesFor(stage);
    if (texture == null) {
      textures.remove(name);
      return;
    }
    if (texture is! gpu.Texture && texture is! TextureSource) {
      throw ArgumentError.value(
        texture,
        'texture',
        'Expected a gpu.Texture, a Texture2D, or a RenderTexture',
      );
    }
    textures[name] = _BoundTexture(texture, sampler);
  }

  /// Read back a previously-set texture binding, or `null` when none
  /// has been set.
  ///
  /// A slot holding a `RenderTexture` resolves to its latest completed
  /// frame (null before the first render).
  gpu.Texture? getTexture(
    String name, {
    ShaderStage stage = ShaderStage.fragment,
  }) => _resolveShaderTexture(_texturesFor(stage)[name]?.source);

  // ShaderMaterial accepts a raw gpu.Texture in addition to a TextureSource, so
  // it resolves locally rather than through the material.dart helpers.
  static gpu.Texture? _resolveShaderTexture(Object? source) =>
      source is TextureSource ? source.sampledTexture : source as gpu.Texture?;
  static gpu.SamplerOptions? _shaderTextureSampler(Object? source) =>
      source is TextureSource ? source.sampledSampler : null;

  /// All currently-bound fragment sampler names, in insertion order.
  Iterable<String> get textureNames => _textures.keys;

  /// All currently-bound vertex sampler names, in insertion order.
  Iterable<String> get vertexTextureNames => _vertexTextures.keys;

  final Map<String, StorageBuffer> _storageBuffers = {};
  final Map<String, StorageBuffer> _vertexStorageBuffers = {};

  Map<String, StorageBuffer> _storageBuffersFor(ShaderStage stage) =>
      stage == ShaderStage.vertex ? _vertexStorageBuffers : _storageBuffers;

  /// Assigns a read-only [StorageBuffer] to a shader storage-buffer binding by
  /// [name]. Pass null to clear.
  void setStorageBuffer(
    String name,
    StorageBuffer? buffer, {
    ShaderStage stage = ShaderStage.fragment,
  }) {
    final map = _storageBuffersFor(stage);
    if (buffer == null) {
      map.remove(name);
    } else {
      map[name] = buffer;
    }
  }

  /// Returns the [StorageBuffer] currently bound to [name] for [stage], or
  /// null when none is bound.
  StorageBuffer? getStorageBuffer(
    String name, {
    ShaderStage stage = ShaderStage.fragment,
  }) => _storageBuffersFor(stage)[name];

  /// All currently-bound fragment storage buffer names, in insertion order.
  Iterable<String> get storageBufferNames => _storageBuffers.keys;

  /// All currently-bound vertex storage buffer names, in insertion order.
  Iterable<String> get vertexStorageBufferNames => _vertexStorageBuffers.keys;

  @override
  bool isOpaque() => isOpaqueOverride;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    pass.setCullMode(cullingMode);
    pass.setWindingOrder(windingOrder);

    // The variant the pipeline was built from, which differs from
    // [fragmentShader] when an environment-sampling material supplied a
    // cube-layout twin and the bound environment uses that layout.
    final shader = fragmentShaderForLighting(lighting);

    _bindStage(pass, shader, transientsBuffer, ShaderStage.fragment);

    if (usesPlanarReflection) {
      EngineLightingUniforms.bindPlanarReflection(
        pass,
        shader,
        transientsBuffer,
        lighting,
        this,
      );
    }
    if (useEnvironment) {
      _bindEnvironmentTextures(pass, shader, lighting);
    }

    // A shader that includes material_varyings.glsl and reads
    // GetViewDirection declares this block.
    EngineLightingUniforms.bindViewInfo(
      pass,
      shader,
      transientsBuffer,
      lighting,
    );

    if (_sceneInputs.isNotEmpty) {
      EngineLightingUniforms.bindSceneInputTextures(
        pass,
        shader,
        lighting,
        _sceneInputs,
      );
      EngineLightingUniforms.bindSceneInputInfo(
        pass,
        shader,
        lighting,
        transientsBuffer,
      );
    }
  }

  @override
  void bindVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer,
  ) {
    _bindStage(pass, vertexShader, transientsBuffer, ShaderStage.vertex);
  }

  void _bindStage(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
    ShaderStage stage,
  ) {
    final blocks = _blocksFor(stage);
    // Keys and a lookup, since iterating `entries` allocates a MapEntry each.
    for (final name in blocks.keys) {
      final bytes = blocks[name]!;
      final slot = shader.cachedUniformSlot(name);
      assert(_checkBlock(slot, name, bytes, stage));
      pass.bindUniform(slot, transientsBuffer.emplace(bytes));
    }
    final textures = _texturesFor(stage);
    for (final name in textures.keys) {
      final bound = textures[name]!;
      // An empty render texture (no completed frame yet) binds the white
      // placeholder so the sampler slot is never left dangling.
      final resolved = _resolveShaderTexture(bound.source);
      pass.bindTexture(
        shader.cachedUniformSlot(name),
        Material.whitePlaceholder(resolved),
        sampler: samplerOrPlaceholder(
          resolved,
          bound.sampler ??
              _shaderTextureSampler(bound.source) ??
              defaultSamplerOptions,
        ),
      );
    }
    final storageBuffers = _storageBuffersFor(stage);
    for (final name in storageBuffers.keys) {
      final storage = storageBuffers[name]!;
      final slot = gpu.getStorageBufferSlot(shader, name);
      gpu.bindRenderPassStorageBuffer(pass, slot, storage.asBufferView());
    }
  }

  void _bindEnvironmentTextures(
    gpu.RenderPass pass,
    gpu.Shader shader,
    Lighting lighting,
  ) {
    EngineLightingUniforms.bindPrefilteredRadiance(
      pass,
      shader,
      lighting.environmentMap,
      cubeShader: usesRadianceCubeVariant(lighting),
    );
    pass.bindTexture(
      shader.cachedUniformSlot('brdf_lut'),
      Material.getBrdfLutTexture(),
      sampler: linearClampSamplerOptions,
    );
  }
}

class _BoundTexture {
  _BoundTexture(this.source, this.sampler);

  /// A gpu.Texture or a RenderTexture (see checkTextureSource).
  final Object source;
  final gpu.SamplerOptions? sampler;
}

/// The warning a [ShaderMaterial] prints when it is asked for a vertex shader
/// for [missing] while supplying [supplied]. Library-visible for tests.
@visibleForTesting
String missingVertexVariantMessage(
  Iterable<MeshVariant> supplied,
  MeshVariant missing,
) =>
    'flutter_scene: a ShaderMaterial supplies a vertex shader for '
    '${supplied.map((v) => v.name).join(', ')} but not for ${missing.name}, '
    'so this draw pairs the engine\'s ${missing.name} vertex shader with '
    'your fragment shader. That works only if the fragment shader reads '
    'engine varyings alone; a custom varying the engine shader does not write '
    'fails pipeline creation. Supply a ${missing.name} variant, or keep the '
    'fragment shader to the engine varyings.';
