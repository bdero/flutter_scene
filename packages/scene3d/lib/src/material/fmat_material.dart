import 'dart:async';
import 'dart:math' as math;

import 'dart:typed_data';
import 'package:meta/meta.dart' show RecordUse;
import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene3d/src/fmat/fmat_ast.dart';
import 'package:scene3d/src/geometry/geometry.dart' show Geometry;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene3d/src/render/render_pass_compat.dart'
    show supportsNativeMinMaxBlend;
import 'package:scene3d/src/hot_reload/hot_reloadable_fmat.dart';
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/material/blend_state.dart';
import 'package:scene3d/src/material/engine_lighting.dart';
import 'package:scene3d/src/material/environment.dart';
import 'package:scene3d/src/material/instance_attributes.dart';
import 'package:scene3d/src/material/vertex_attributes.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/material/material_parameters.dart';
import 'package:scene3d/src/material/physically_based_material.dart';
import 'package:scene3d/src/pre_pass_epoch.dart';
import 'package:scene3d/src/material/shader_features.dart';
import 'package:scene3d/src/shader_variants/fmat_variants.dart';
import 'package:scene3d/src/render/custom_render_pass.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/texture/texture2d.dart';
import 'package:vector_math/vector_math.dart' show Matrix4, Vector3;
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/fmat/fmat_emitter.dart'
    show
        kVelocityMaterialParamsBlock,
        radianceCubeEntryName,
        sidecarSamplesEnvironment;
import 'package:scene3d/src/material/material_blending.dart';
import 'package:scene3d/src/fmat/material_registry.dart'
    show FmatMaterialFactory, loadFmatMaterialInto, loadFmatMaterialOf;

/// A material driven by a `.fmat` custom-material shader and its sidecar
/// metadata (produced at build time by `buildMaterials`).
///
/// Prefer `loadFmatMaterial`, which resolves the generated DataAssets by the
/// checked-in `.fmat` source path, then set parameters through [parameters]:
///
/// ```dart
/// final toon = await loadFmatMaterial('assets/toon.fmat');
/// toon.parameters.setColor('base_color', const Color(0xff8844ff));
/// ```
///
/// A `lit` material is lit by the engine's physically based pipeline (the
/// shader's `Surface()` fills the surface description); an `unlit` material
/// outputs its `base_color` directly. The render state (blending, culling)
/// comes from the material's metadata.
/// {@category Materials}
class FmatMaterial extends Material implements HotReloadableFmat {
  /// Defines the selection of [source]'s [features] that materials draw with.
  ///
  /// This call is the declaration the build reads to compile the shaders an
  /// app uses, so write [features] as a `const` set of the material type's
  /// feature constants and keep the result in a top-level or static `final`.
  /// A set built at run time still works, drawing with shaders general
  /// enough for any selection.
  ///
  /// ```dart
  /// final carBody = FmatMaterial.define(
  ///   PhysicallyBasedMaterial.source,
  ///   features: const {PhysicallyBasedFeature.clearcoat},
  /// );
  /// final body = PhysicallyBasedMaterial(definition: carBody)..clearcoat = 0.3;
  /// ```
  @RecordUse()
  static FmatDefinition<F> define<F extends FmatFeature>(
    FmatSource<F> source, {
    Set<F> features = const {},
  }) => FmatDefinition<F>.unrecorded(source, features);

  /// Loads a material that draws with [definition], from the `.fmat` its
  /// source names.
  ///
  /// ```dart
  /// extension type const GlowFeature._(String name) implements FmatFeature {
  ///   static const rim = GlowFeature._('rim');
  /// }
  /// const glowSource = FmatSource<GlowFeature>('shaders/glow.fmat');
  /// final glow = FmatMaterial.define(
  ///   glowSource,
  ///   features: const {GlowFeature.rim},
  /// );
  ///
  /// final material = await FmatMaterial.load(glow);
  /// ```
  ///
  /// [factory] constructs a typed subclass, as for `loadFmatMaterial`.
  static Future<FmatMaterial> load<F extends FmatFeature>(
    FmatDefinition<F> definition, {
    AssetSource? bundle,
    FmatMaterialFactory? factory,
  }) => loadFmatMaterialOf(definition, bundle: bundle, factory: factory);

  @override
  bool get participatesInDebugViews => true;

  /// A material that draws with [definition], loading the `.fmat` its source
  /// names in the background.
  ///
  /// It can go on a mesh and take parameter values at once. Values set
  /// before the load lands are kept and applied when it does, and reading
  /// one before then throws. A scene holds its previous frame while one of
  /// its materials is loading. [whenLoaded] completes when this one has.
  ///
  /// ```dart
  /// final material = FmatMaterial(glow)
  ///   ..parameters.setColor('tint', const Rgba(1, 0.5, 0.2, 1));
  /// ```
  FmatMaterial(FmatDefinition<FmatFeature> definition, {AssetSource? bundle})
    : this._(metadata: const {}, pendingDefinition: definition, bundle: bundle);

  /// A material over an already loaded [fragmentShader] and its sidecar
  /// [metadata], as a loader builds one.
  FmatMaterial.loaded({
    required gpu.Shader fragmentShader,
    required Map<String, Object?> metadata,
    Map<String, gpu.Shader>? vertexShaders,
    gpu.Shader? radianceCubeFragmentShader,
  }) : this._(
         fragmentShader: fragmentShader,
         metadata: metadata,
         vertexShaders: vertexShaders,
         radianceCubeFragmentShader: radianceCubeFragmentShader,
       );

  FmatMaterial._({
    gpu.Shader? fragmentShader,
    required Map<String, Object?> metadata,
    Map<String, gpu.Shader>? vertexShaders,
    gpu.Shader? radianceCubeFragmentShader,
    FmatDefinition<FmatFeature>? pendingDefinition,
    AssetSource? bundle,
  }) : _shadingModel = _parseShadingModel(metadata['shading_model']),
       _blending = _parseBlending(metadata['blending']),
       _culling = _parseCulling(metadata['culling']),
       _depthWrite = metadata['depth_write'] == true,
       _effectsDepth = metadata['effects_depth'] == true,
       _writesDepthOverride = metadata['writes_depth_override'] == true,
       _depthOverrideFallback = metadata['depth_override_fallback'] == true,
       _depthCompare = _parseDepthCompare(metadata['depth_test']),
       _sceneInputs = _parseSceneInputs(metadata['engine_inputs']),
       _environmentLighting = metadata['environment_lighting'] != false,
       _instanceAttributes = InstanceAttributeSchema.fromMetadata(metadata),
       _vertexAttributes = VertexAttributeSchema.fromMetadata(metadata),
       _vertexNeedsFullAttributes =
           metadata['vertex_needs_full_attributes'] == true,
       _vertexDisplacesPosition =
           metadata['vertex_displaces_position'] != false,
       _usesPlanarReflection = parsePlanarReflectionInput(
         metadata['engine_inputs'],
       ),
       _sceneColorReach = _parseSceneColorReach(metadata['scene_color_reach']),
       _vertexShaders = vertexShaders,
       _velocityParameterNames = _parseVelocityParameterNames(
         metadata['velocity_parameters'],
       ),
       _vertexReadsCameraPosition =
           metadata['vertex_reads_camera_position'] == true,
       _features = _parseFeatures(metadata['features']),
       _skipsOcclusion = sidecarSkipsOcclusion(metadata),
       parameters = fragmentShader == null
           ? MaterialParameters.pending()
           : MaterialParameters.fromMetadata(fragmentShader, metadata) {
    if (fragmentShader != null) {
      setFragmentShader(fragmentShader);
      setRadianceCubeFragmentShader(radianceCubeFragmentShader);
    }
    _declaredDepthLayer = _parseDepthLayer(metadata['depth_layer']);
    depthLayer = _declaredDepthLayer;
    _declaredRenderOrder = _parseRenderOrder(metadata['render_order']);
    renderOrder = _declaredRenderOrder;
    _declaredBlendState = resolveDeclaredBlendState(
      _blending,
      metadata['blend_equation'],
    );
    blendState = _declaredBlendState;
    _rebuildEffectiveSceneInputs();
    blending = _materialBlending(_blending);
    if (pendingDefinition != null) {
      _definition = pendingDefinition;
      _startLoad(pendingDefinition, bundle);
    }
  }

  // Whether the `.fmat` of a material made from a definition is still
  // loading.
  bool _loading = false;
  Future<void>? _whenLoaded;

  /// Completes when this material's `.fmat` has loaded, at once for a
  /// material that was loaded when it was made.
  ///
  /// Completes with the error when the load fails, which is also reported.
  /// The material then draws nothing.
  Future<void> get whenLoaded => _whenLoaded ?? Future<void>.value();

  /// Whether this material has its shaders. False while a material made
  /// from a definition is loading, and after a load that failed.
  bool get isLoaded => _mainShader != null;

  @override
  @internal
  bool get awaitsDeferredResources => _loading;

  @override
  @internal
  bool get drawsNothing => _mainShader == null;

  // Until the shaders arrive. A failed load never brings them, and a later
  // reload still may.
  @override
  @internal
  bool get drawsNothingCanChange => _mainShader == null;

  void _startLoad(FmatDefinition<FmatFeature> definition, AssetSource? bundle) {
    _loading = true;
    _materialLoadsInFlight++;
    final done = Completer<void>();
    // Reported below, so a load nobody awaits is not an unhandled error.
    _whenLoaded = done.future..ignore();
    void settle() {
      _loading = false;
      // A scene holding its frame for this material draws again, whatever
      // other loads are still in flight.
      notifyMaterialMutated();
      if (--_materialLoadsInFlight > 0) return;
      _materialLoadsSettled?.complete();
      _materialLoadsSettled = null;
    }

    loadFmatMaterialInto(this, definition, bundle: bundle).then<void>(
      (_) {
        settle();
        done.complete();
      },
      onError: (Object error, StackTrace stack) {
        settle();
        reportEngineError(
          error,
          stack,
          context:
              'while loading the material ${definition.source.path}, which '
              'draws nothing',
        );
        done.completeError(error, stack);
      },
    );
  }

  /// Gives a material made from a definition what its load found, keeping
  /// the parameter values and render state set on it in the meantime.
  ///
  /// Throws an [ArgumentError] when the definition names a feature the
  /// `.fmat` does not declare.
  @internal
  void adoptLoaded({
    required gpu.Shader fragmentShader,
    required Map<String, Object?> metadata,
    Map<String, gpu.Shader>? vertexShaders,
  }) {
    _checkFeatures(_definition, _parseFeatures(metadata['features']));
    // What was set while loading outranks what the `.fmat` declares.
    final set = _setWhileLoading;
    final wasBlending = blending;
    final wasDepthLayer = depthLayer;
    final wasRenderOrder = renderOrder;
    final wasBlendState = blendState;
    _vertexShaders = vertexShaders;
    updateFromMetadata(fragmentShader, metadata);
    _setWhileLoading = 0;
    if (set & _setBlending != 0) super.blending = wasBlending;
    if (set & _setDepthLayer != 0) super.depthLayer = wasDepthLayer;
    if (set & _setRenderOrder != 0) super.renderOrder = wasRenderOrder;
    if (set & _setBlendState != 0) super.blendState = wasBlendState;
  }

  // Which render state was assigned while the material was loading.
  static const int _setBlending = 1;
  static const int _setDepthLayer = 2;
  static const int _setRenderOrder = 4;
  static const int _setBlendState = 8;
  int _setWhileLoading = 0;

  @override
  set blending(MaterialBlending value) {
    if (_loading) _setWhileLoading |= _setBlending;
    super.blending = value;
  }

  @override
  set depthLayer(int value) {
    if (_loading) _setWhileLoading |= _setDepthLayer;
    super.depthLayer = value;
  }

  @override
  set renderOrder(double value) {
    if (_loading) _setWhileLoading |= _setRenderOrder;
    super.renderOrder = value;
  }

  @override
  set blendState(MaterialBlendState? value) {
    if (_loading) _setWhileLoading |= _setBlendState;
    super.blendState = value;
  }

  late Set<RenderInput> _effectiveSceneInputs;

  void _rebuildEffectiveSceneInputs() {
    if (_needsMinMaxSceneColor &&
        !supportsNativeMinMaxBlend &&
        !_sceneInputs.contains(RenderInput.opaqueSceneColor)) {
      _effectiveSceneInputs = Set.unmodifiable({
        ..._sceneInputs,
        RenderInput.opaqueSceneColor,
      });
    } else {
      _effectiveSceneInputs = _sceneInputs;
    }
  }

  MaterialBlendState? _declaredBlendState;

  // The `.fmat`'s `depth_layer:`, reapplied on reload only when it changes so
  // a layer set at runtime survives an unrelated edit.
  int _declaredDepthLayer = 0;

  /// The `depth_layer:` this material's `.fmat` declares, the [depthLayer]
  /// it starts with.
  @internal
  int get declaredDepthLayer => _declaredDepthLayer;

  static int _parseDepthLayer(Object? value) =>
      value is num ? value.toInt() : 0;

  // The `.fmat`'s `render_order:`, reapplied on reload like the depth layer.
  double _declaredRenderOrder = 0;

  /// The `render_order:` this material's `.fmat` declares, the [renderOrder]
  /// it starts with.
  @internal
  double get declaredRenderOrder => _declaredRenderOrder;

  static double _parseRenderOrder(Object? value) =>
      value is num ? value.toDouble() : 0;

  /// Parses the sidecar's `engine_inputs` list into requested render inputs.
  static Set<RenderInput> _parseSceneInputs(Object? value) {
    if (value is! List) return const {};
    final inputs = <RenderInput>{};
    for (final entry in value) {
      switch (entry) {
        case 'scene_color':
          inputs.add(RenderInput.opaqueSceneColor);
        case 'filtered_scene_color':
          inputs.add(RenderInput.filteredSceneColor);
        case 'scene_depth':
          inputs.add(RenderInput.depth);
      }
    }
    return inputs;
  }

  /// Whether the sidecar's `engine_inputs` declares `planar_reflection`.
  @visibleForTesting
  static bool parsePlanarReflectionInput(Object? value) =>
      value is List && value.contains('planar_reflection');

  /// Reads the sidecar's `scene_color_reach` (local units), or null for a
  /// material that may sample anywhere on screen.
  static double? _parseSceneColorReach(Object? value) =>
      value is num ? value.toDouble() : null;

  Set<RenderInput> _sceneInputs;

  // False when the material supplies its own indirect light
  // (`environment_lighting: false`), so the engine IBL samplers are absent.
  bool _environmentLighting;
  bool _vertexNeedsFullAttributes;
  bool _vertexDisplacesPosition;
  bool _writesDepthOverride;
  bool _depthOverrideFallback;
  bool _warnedDepthOverrideFallback = false;
  bool _usesPlanarReflection;
  double? _sceneColorReach;
  double _reflectionRoughnessFactor = 1.0;
  double _reflectionMetallicFactor = 0.0;
  final Vector3 _reflectionBaseColor = Vector3(1.0, 1.0, 1.0);

  /// Roughness factor written to the depth-normal prepass for screen-space
  /// reflections (`0.0` mirror to `1.0` matte, which disables SSR).
  @override
  @internal
  double get reflectionRoughnessFactor => _reflectionRoughnessFactor;
  @internal
  set reflectionRoughnessFactor(double value) {
    _reflectionRoughnessFactor = value.clamp(0.0, 1.0);
  }

  /// Metallic factor written to the depth-normal prepass for screen-space
  /// reflections (`0.0` dielectric to `1.0` conductor).
  @override
  @internal
  double get reflectionMetallicFactor => _reflectionMetallicFactor;
  @internal
  set reflectionMetallicFactor(double value) {
    _reflectionMetallicFactor = value.clamp(0.0, 1.0);
  }

  /// Linear RGB base color tinting metallic screen-space reflections.
  @override
  @internal
  Vector3 get reflectionBaseColor => _reflectionBaseColor;
  @internal
  set reflectionBaseColor(Vector3 value) {
    _reflectionBaseColor.setFrom(value);
  }

  // The loaded shaders, by what each was built for. A lit material built
  // without a no-shadow twin samples the shadow atlas in every one.
  gpu.Shader? _mainShader;
  gpu.Shader? _shadowShader;
  gpu.Shader? _cubeShader;
  gpu.Shader? _cubeShadowShader;
  gpu.Shader? _textShader;
  gpu.Shader? _textShadowShader;
  gpu.Shader? _textCubeShader;
  gpu.Shader? _textCubeShadowShader;
  bool _skipsOcclusion = false;

  @override
  @internal
  Iterable<gpu.Shader> get reloadedShaders => [
    ?_mainShader,
    ?_shadowShader,
    ?_cubeShader,
    ?_cubeShadowShader,
    ?_textShader,
    ?_textShadowShader,
    ?_textCubeShader,
    ?_textCubeShadowShader,
    ...?_vertexShaders?.values,
    ...?_depthSurfaceShaders?.values,
    ?_shadowTransmissionShader,
  ];

  // Declares the loaded shaders as variants, each under the features its
  // shader carries (see fmatFragmentVariants, which the build names them by).
  void _declareFragmentVariants() {
    final main = _mainShader;
    if (main == null) return;
    final lit = shadingModel != FmatShadingModel.unlit;
    // A shader that samples the shadow atlas holds every part of doing so.
    final shadows = ShaderFeature3D.shadows.bit | shadowPathFeatureBits;
    final cube = ShaderFeature3D.radianceCube.bit;
    // A physical shader loaded here carries every extension, whichever
    // ones the material needs.
    final surface =
        (materialShaderFeatureBits & ~physicalExtensionFeatureBits) |
        (shadingModel == FmatShadingModel.physical
            ? physicalExtensionFeatureBits
            : 0) |
        fmatLightingFeatureBits(lit: lit, skipsOcclusion: _skipsOcclusion);
    final text =
        ShaderFeature3D.text.bit |
        fmatLightingFeatureBits(lit: lit, skipsOcclusion: true);
    final variants = <(ShaderKey, gpu.Shader)>[];
    void declare(int bits, gpu.Shader? plain, gpu.Shader? shadowed) {
      // Without a twin for the shadow atlas, the plain shader is the one
      // that samples it.
      final plainBits = lit && shadowed == null ? bits | shadows : bits;
      if (plain != null) variants.add((ShaderKey.lanes(plainBits, 0), plain));
      if (shadowed != null) {
        variants.add((ShaderKey.lanes(bits | shadows, 0), shadowed));
      }
    }

    declare(surface, main, _shadowShader);
    // A cube shader follows the plain one when it has no twin of its own.
    if (_cubeShader case final shader?) {
      final twinned = _cubeShadowShader != null || _shadowShader != null;
      final bits = surface | cube;
      variants.add((
        ShaderKey.lanes(lit && !twinned ? bits | shadows : bits, 0),
        shader,
      ));
    }
    if (_cubeShadowShader case final shader?) {
      variants.add((ShaderKey.lanes(surface | cube | shadows, 0), shader));
    }
    declare(text, _textShader, _textShadowShader);
    declare(text | cube, _textCubeShader, _textCubeShadowShader);
    setFragmentVariants(variants);
  }

  @override
  void setFragmentShader(gpu.Shader shader) {
    _mainShader = shader;
    _declareFragmentVariants();
  }

  @override
  void setRadianceCubeFragmentShader(gpu.Shader? shader) {
    _cubeShader = shader;
    _cubeShadowShader = null;
    _declareFragmentVariants();
  }

  /// Sets the fragment shader used when a shadow atlas is active.
  @internal
  void setShadowFragmentShader(gpu.Shader shader) {
    _shadowShader = shader;
    _declareFragmentVariants();
  }

  /// Sets the variants compiled for a cubemap prefiltered radiance, used when
  /// the bound environment carries that layout. [shadow] is the twin for a
  /// draw that also binds a shadow atlas.
  @internal
  void setRadianceCubeFragmentShaders(gpu.Shader shader, {gpu.Shader? shadow}) {
    _cubeShader = shader;
    _cubeShadowShader = shadow;
    _declareFragmentVariants();
  }

  /// Sets the text variants (a `.fmat` declaring `text: true`), which shade
  /// glyph quads: [shader] and its twins for a bound shadow atlas and for
  /// cube radiance, matching the twins of the main entry.
  @internal
  void setTextFragmentShaders(
    gpu.Shader shader, {
    gpu.Shader? shadow,
    gpu.Shader? cube,
    gpu.Shader? cubeShadow,
  }) {
    _textShader = shader;
    _textShadowShader = shadow;
    _textCubeShader = cube;
    _textCubeShadowShader = cubeShadow;
    _declareFragmentVariants();
  }

  /// Sets the text variant the sidecar [metadata] names (`text`) and its
  /// cube twin when the material samples the environment, looking each up
  /// with [shaderFor].
  // TODO(text-fmat-hot-reload): a hot reload keeps the text variants it
  // loaded with, as it keeps the cube twin.
  @internal
  void setTextShadersFromMetadata(
    Map<String, Object?> metadata,
    gpu.Shader? Function(String entryName) shaderFor,
  ) {
    final entry = metadata['text'];
    if (entry is! String) return;
    gpu.Shader require(String name) =>
        shaderFor(name) ??
        (throw StateError('Text shader entry "$name" is missing.'));
    setTextFragmentShaders(
      require(entry),
      cube: sidecarSamplesEnvironment(metadata)
          ? require(radianceCubeEntryName(entry))
          : null,
    );
  }

  Map<DepthSurfaceKind, gpu.Shader>? _depthSurfaceShaders;

  /// Sets the depth-pass fragments named by a sidecar's `depth_surface` map
  /// and its `shadow_transmission` entry, looking each entry up with
  /// [shaderFor]. Missing entries leave the engine's shaders in place for
  /// that pass.
  @internal
  void setDepthSurfaceShadersFromMetadata(
    Map<String, Object?> metadata,
    gpu.Shader? Function(String entryName) shaderFor,
  ) {
    _shadowTransmissionShader = switch (metadata['shadow_transmission']) {
      final String entry => shaderFor(entry),
      _ => null,
    };
    final meta = metadata['depth_surface'];
    if (meta is! Map) {
      setDepthSurfaceShaders(null);
      return;
    }
    setDepthSurfaceShaders({
      for (final kind in DepthSurfaceKind.values)
        if (meta[kind.sidecarKey] case final String entry)
          if (shaderFor(entry) case final gpu.Shader shader) kind: shader,
    });
  }

  /// Sets the material's own depth-pass fragments (see
  /// [Material.depthSurfaceShader]), resolved by the loader from the
  /// sidecar's `depth_surface` map.
  @internal
  void setDepthSurfaceShaders(Map<DepthSurfaceKind, gpu.Shader>? shaders) {
    _depthSurfaceShaders = shaders == null || shaders.isEmpty ? null : shaders;
  }

  @override
  @internal
  gpu.Shader? depthSurfaceShader(DepthSurfaceKind kind) =>
      _depthSurfaceShaders?[kind];

  // The sidecar's `shadow_transmission` entry, which runs the material's
  // `ShadowTransmission()`.
  gpu.Shader? _shadowTransmissionShader;

  @override
  @internal
  gpu.Shader? get shadowTransmissionShader => _shadowTransmissionShader;

  @override
  @internal
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
    Matrix4? viewProjection,
  }) {
    // The pass may read the camera through either engine block, and the
    // clock through FragInfo, which a lit shader and a shadow transmission
    // entry keep. Both are zero apart from those.
    _bindCameraBlock(
      pass,
      shader,
      transientsBuffer,
      'FragInfo',
      cameraPosition,
      cameraForward,
    );
    _bindCameraBlock(
      pass,
      shader,
      transientsBuffer,
      'ViewInfo',
      cameraPosition,
      cameraForward,
      orthographic: orthographic,
    );
    if (_writesDepthOverride) {
      bindPassDepth(
        pass,
        shader,
        transientsBuffer,
        viewProjection: viewProjection ?? Matrix4.identity(),
        cameraPosition: cameraPosition,
        cameraForward: cameraForward,
        orthographic: orthographic,
      );
    }
    parameters.bind(pass, shader, transientsBuffer);
    pass.bindUniform(
      shader.cachedUniformSlot('FragmentKeepAlive'),
      transientsBuffer.emplace(_zeroKeepAlive),
    );
  }

  static final Float32List _passDepthScratch = Float32List(20);
  static final ByteData _passDepthBytes = ByteData.sublistView(
    _passDepthScratch,
  );

  @override
  @internal
  void bindPassDepth(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Matrix4 viewProjection,
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
  }) {
    if (!_writesDepthOverride) return;
    final slot = shader.cachedUniformSlot('PassDepthInfo');
    if (slot.sizeInBytes == null || slot.sizeInBytes == 0) return;
    final s = viewProjection.storage;
    _passDepthScratch.setRange(0, 16, s);
    final fx0 = cameraForward.x;
    final fy0 = cameraForward.y;
    final fz0 = cameraForward.z;
    final flen2 = fx0 * fx0 + fy0 * fy0 + fz0 * fz0;
    final double fx, fy, fz;
    if (flen2 > 1e-12) {
      final inv = 1.0 / math.sqrt(flen2);
      fx = fx0 * inv;
      fy = fy0 * inv;
      fz = fz0 * inv;
    } else {
      fx = 0.0;
      fy = 0.0;
      fz = -1.0;
    }
    // Project eye + 0*fwd and eye + 1*fwd without allocating temporary vectors
    // to derive exact clip-z <-> linear view_depth parameters.
    final ex = cameraPosition.x;
    final ey = cameraPosition.y;
    final ez = cameraPosition.z;
    final eyeZ = s[2] * ex + s[6] * ey + s[10] * ez + s[14];
    final eyeW = s[3] * ex + s[7] * ey + s[11] * ez + s[15];
    final fwdZ = s[2] * fx + s[6] * fy + s[10] * fz;
    final fwdW = s[3] * fx + s[7] * fy + s[11] * fz;
    if (orthographic || fwdW.abs() < 1e-6) {
      final w0 = eyeW.abs() > 1e-6 ? eyeW : 1.0;
      final a = fwdZ / w0;
      final b = eyeZ / w0;
      if (a.abs() > 1e-6) {
        _passDepthScratch[16] = -b / a;
        _passDepthScratch[17] = 1.0 / a;
      } else {
        _passDepthScratch[16] = 0.0;
        _passDepthScratch[17] = 0.0;
      }
      _passDepthScratch[18] = 1.0;
    } else {
      // z_ndc(d) = (fwdZ / fwdW) + (eyeZ / fwdW) / d = A + B / d.
      _passDepthScratch[16] = fwdZ / fwdW;
      _passDepthScratch[17] = eyeZ / fwdW;
      _passDepthScratch[18] = 0.0;
    }
    _passDepthScratch[19] = 0.0;
    pass.bindUniform(slot, transientsBuffer.emplace(_passDepthBytes));
  }

  static void _bindCameraBlock(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
    String name,
    Vector3 position,
    Vector3 forward, {
    bool orthographic = false,
  }) {
    final slot = shader.cachedUniformSlot(name);
    final size = slot.sizeInBytes;
    if (size == null || size == 0) return;
    final data = ByteData(size);
    void put(String member, Vector3 v) {
      final offset = slot.getMemberOffsetInBytes(member);
      if (offset == null || offset + 12 > size) return;
      data
        ..setFloat32(offset, v.x, Endian.little)
        ..setFloat32(offset + 4, v.y, Endian.little)
        ..setFloat32(offset + 8, v.z, Endian.little);
    }

    put('camera_position', position);
    put('camera_forward', forward);
    // The clock GetTime() reads, as the color pass sets it, so a surface or
    // a hook animates the same in a depth pass.
    final inputs = slot.getMemberOffsetInBytes('scene_inputs');
    if (inputs != null && inputs + 16 <= size) {
      data.setFloat32(inputs + 8, materialClockSeconds(), Endian.little);
    }
    // ViewInfo's camera_forward.w marks an orthographic camera.
    final forwardOffset = slot.getMemberOffsetInBytes('camera_forward');
    if (orthographic && forwardOffset != null && forwardOffset + 16 <= size) {
      data.setFloat32(forwardOffset + 12, 1.0, Endian.little);
    }
    pass.bindUniform(slot, transientsBuffer.emplace(data));
  }

  /// Whether this material draws with its baked-lightmap variant, which reads
  /// the diffuse ambient from a lightmap instead of the environment's SH
  /// coefficients (and so declares no `sh_coefficients` sampler).
  ///
  /// The shaders assigned here must already be the lightmap entries; this only
  /// tells [bind] which engine resources those entries declare.
  @protected
  bool get usesLightmapVariant => false;

  // A physical material's own source may read any extension, so its draws
  // need every one.
  @internal
  @protected
  @override
  int get materialShaderFeatureBits => shadingModel == FmatShadingModel.physical
      ? physicalExtensionFeatureBits
      : 0;

  /// Binds the lightmap sampler and its `LightmapInfo` block, called only when
  /// [usesLightmapVariant] is true. See
  /// [EngineLightingUniforms.bindLightmap].
  @protected
  void bindLightmap(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {}

  static final Float32List _fragInfoScratch = Float32List(
    EngineLightingUniforms.fragInfoFloatCount,
  );
  static final ByteData _fragInfoBytes = ByteData.sublistView(_fragInfoScratch);

  /// Packs the engine lighting fields plus this draw's punctual-light slice
  /// into the shared `FragInfo` scratch, then lets [adjustEngineLighting]
  /// apply per-material overrides before the caller emplaces it.
  void _packEngineFragInfo(Lighting lighting, EnvironmentMap env) {
    final fragInfo = _fragInfoScratch;
    EngineLightingUniforms.packInto(
      fragInfo,
      lighting,
      env,
      nodeChannelMask: lightChannelMask,
      modelScaleX: modelScaleX,
      modelScaleY: modelScaleY,
      modelScaleZ: modelScaleZ,
      receivesContactShadows: receivesContactShadows,
      receivesShadows: drawReceivesShadows,
    );
    // radiance_blend.zw [162]/[163]: this item's punctual-light slice
    // (count, offset) into the per-frame light-index buffer.
    fragInfo[162] = lightListCount.toDouble();
    fragInfo[163] = lightListOffset.toDouble();
    // Signal in-shader min/max emulation (> 1.5) only when this pass actually
    // uses replace blending against a bound scene snapshot; normal scene_color
    // reads (> 0.5) keep working and hardware min/max passes leave it <= 1.0.
    if (emulatesMinMaxInShader && lighting.opaqueSceneColor != null) {
      fragInfo[16] = 2.0;
    }
    adjustEngineLighting(fragInfo);
  }

  /// Hook for subclasses to override packed `FragInfo` lighting fields for
  /// this draw (a per-material shadow softness, say) without touching any
  /// scene-wide setting. Runs after the engine fields are packed and before
  /// the block is uploaded. The base implementation changes nothing.
  @protected
  void adjustEngineLighting(Float32List fragInfo) {}

  bool get _needsMinMaxSceneColor =>
      _blending == FmatBlending.min || _blending == FmatBlending.max;

  @override
  @internal
  bool get emulatesMinMaxInShader =>
      _needsMinMaxSceneColor && !supportsNativeMinMaxBlend;

  @override
  Set<RenderInput> get sceneInputs => _effectiveSceneInputs;

  @override
  @internal
  gpu.Shader? vertexShaderForGeometry(Geometry geometry, {bool depth = false}) {
    if (depth && !_vertexDisplacesPosition) return null;
    return super.vertexShaderForGeometry(geometry, depth: depth);
  }

  @override
  @internal
  gpu.Shader? velocityVertexShaderForGeometry(Geometry geometry) {
    if (!_vertexDisplacesPosition) return null;
    if (geometry.materialVertexVariant != 'unskinned') return null;
    if (!geometry.bindsModelTransformInstance) return null;
    return _vertexShaders?['velocity'];
  }

  // The parameters the velocity variant carries, from the sidecar.
  List<String> _velocityParameterNames;

  // Whether the hook may read the camera position, from the sidecar.
  bool _vertexReadsCameraPosition;

  static List<String> _parseVelocityParameterNames(Object? raw) => [
    if (raw is List)
      for (final name in raw)
        if (name is String) name,
  ];

  // The frame the parameter history below was last advanced to.
  int _velocityFrameSerial = -1;

  // The parameter block as that frame first saw it, and as the frame before
  // did. The latter is null unless the two frames are consecutive, so a
  // material that sat out some frames comes back without motion.
  ByteData? _velocityCurrentBlock;
  ByteData? _velocityPreviousBlock;
  bool _velocityParametersChanged = false;
  VelocityParameterBlock? _velocityBlock;
  gpu.Shader? _velocityBlockShader;

  void _resetVelocityParams() {
    _velocityFrameSerial = -1;
    _velocityCurrentBlock = null;
    _velocityPreviousBlock = null;
    _velocityParametersChanged = false;
    _velocityBlock = null;
    _velocityBlockShader = null;
  }

  VelocityParameterBlock? _velocityBlockFor(gpu.Shader shader) {
    if (identical(shader, _velocityBlockShader)) return _velocityBlock;
    _velocityBlockShader = shader;
    if (_velocityParameterNames.isEmpty) return _velocityBlock = null;
    final slot = shader.cachedUniformSlot(kVelocityMaterialParamsBlock);
    return _velocityBlock = parameters.velocityBlock(
      _velocityParameterNames,
      sizeInBytes: slot.sizeInBytes ?? 0,
      offsetOf: slot.getMemberOffsetInBytes,
    );
  }

  // Moves the parameter history on to [frameSerial], once per frame. A
  // negative serial is a render with no frame to count, which has no history.
  // TODO(vertex-stage-velocity): a material two scenes draw in turn never sees
  // consecutive serials, so its parameters add no motion. Keep a history per
  // scene to cover it.
  void _advanceVelocityHistory(int frameSerial, gpu.Shader shader) {
    if (frameSerial >= 0 && frameSerial == _velocityFrameSerial) return;
    final block = _velocityBlockFor(shader);
    final consecutive =
        frameSerial >= 0 && frameSerial == _velocityFrameSerial + 1;
    _velocityFrameSerial = frameSerial;
    if (block == null || frameSerial < 0) {
      _velocityCurrentBlock = _velocityPreviousBlock = null;
      _velocityParametersChanged = false;
      return;
    }
    final last = consecutive ? _velocityCurrentBlock : null;
    _velocityCurrentBlock = parameters.snapshotBlock(
      reuse:
          _velocityPreviousBlock ??
          (consecutive ? null : _velocityCurrentBlock),
    );
    _velocityPreviousBlock = last;
    _velocityParametersChanged = last != null && block.differsFrom(last);
  }

  @override
  @internal
  bool vertexStageMoved(
    Geometry geometry, {
    required int frameSerial,
    required bool cameraMoved,
  }) {
    final shader = velocityVertexShaderForGeometry(geometry);
    if (shader == null) return false;
    _advanceVelocityHistory(frameSerial, shader);
    return _velocityParametersChanged ||
        (cameraMoved && _vertexReadsCameraPosition);
  }

  @override
  @internal
  void bindVelocityVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer, {
    required int frameSerial,
  }) {
    _advanceVelocityHistory(frameSerial, vertexShader);
    final block = _velocityBlockFor(vertexShader);
    if (block != null) {
      pass.bindUniform(
        vertexShader.cachedUniformSlot(kVelocityMaterialParamsBlock),
        transientsBuffer.emplace(block.pack(_velocityPreviousBlock)),
      );
    }
    parameters.bindVertexSamplers(pass, vertexShader);
    pass.bindUniform(
      vertexShader.cachedUniformSlot('VertexKeepAlive'),
      transientsBuffer.emplace(_zeroKeepAlive),
    );
  }

  @override
  @internal
  bool needsFullVertexForDepth(Geometry geometry) =>
      _vertexDisplacesPosition &&
      ((_vertexNeedsFullAttributes &&
              vertexShaderForGeometry(geometry) != null) ||
          super.needsFullVertexForDepth(geometry));

  @override
  @internal
  bool get depthPrepassParticipates {
    if (_depthOverrideFallback) {
      _warnDepthOverrideFallbackOnce();
      return false;
    }
    return super.depthPrepassParticipates;
  }

  @override
  @internal
  bool get supportsShadowCasting {
    if (_depthOverrideFallback) {
      _warnDepthOverrideFallbackOnce();
      return false;
    }
    return true;
  }

  void _warnDepthOverrideFallbackOnce() {
    if (_warnedDepthOverrideFallback) return;
    _warnedDepthOverrideFallback = true;
    debugPrint(
      'flutter_scene: skipping depth prepass and shadow casting for '
      'writes_depth_override material whose depth surfaces fell back at build '
      'time so proxy geometry depth does not disagree with color.',
    );
  }

  @override
  @internal
  bool get usesPlanarReflection => _usesPlanarReflection;

  @override
  double? get sceneColorSampleBoundsExpansion =>
      _sceneColorReach ?? (emulatesMinMaxInShader ? 0.0 : null);

  /// The material's parameters, set by name. See [MaterialParameters].
  final MaterialParameters parameters;

  /// The features this material's `.fmat` declares, in declared order.
  List<String> get features => _features;
  List<String> _features;

  /// The definition this material draws with, or null for the one with none
  /// of its `.fmat`'s features.
  ///
  /// Throws an [ArgumentError] when the definition names a feature the
  /// `.fmat` does not declare.
  FmatDefinition<FmatFeature>? get definition => _definition;
  FmatDefinition<FmatFeature>? _definition;
  set definition(FmatDefinition<FmatFeature>? value) {
    // While loading the features are not known, and the load checks them.
    if (!_loading) _checkFeatures(value, _features);
    _definition = value;
    _applyFeatures();
    _updateVariantFamily();
  }

  // The package and source path the build names this material's variants
  // by. Null for a material no build plans variants of.
  String? _variantPackage;
  String? _variantSource;

  /// Names the `.fmat` this material was loaded from, [source] being its
  /// path in [package], so the variants a link hook built for its definition
  /// join the ones it loaded with.
  @internal
  void setVariantSource(String package, String source) {
    _variantPackage = package;
    _variantSource = source;
    _updateVariantFamily();
  }

  void _updateVariantFamily() {
    final package = _variantPackage;
    final source = _variantSource;
    if (package == null || source == null) return;
    fragmentVariantFamilyName = fmatVariantFamily(package, source, [
      for (final feature in _definition?.features ?? const <FmatFeature>{})
        feature.name,
    ]);
  }

  static void _checkFeatures(
    FmatDefinition<FmatFeature>? definition,
    List<String> declared,
  ) {
    if (definition == null) return;
    for (final feature in definition.features) {
      if (declared.contains(feature.name)) continue;
      throw ArgumentError(
        '$definition names the feature "${feature.name}", which the material '
        'does not declare'
        '${declared.isEmpty ? '' : ' (it declares ${declared.join(', ')})'}'
        '. Add it to `features:` in the .fmat.',
      );
    }
  }

  void _applyFeatures() {
    final on = {
      for (final feature in _definition?.features ?? const <FmatFeature>{})
        feature.name,
    };
    for (final feature in _features) {
      parameters.setFeature(feature, on.contains(feature));
    }
  }

  static List<String> _parseFeatures(Object? raw) => [
    if (raw is List) ...raw.whereType<String>(),
  ];

  bool _depthMasked = false;
  bool _depthMaskHashed = false;
  TextureSource? _depthMaskTexture;
  TextureTransform _depthMaskTransform = TextureTransform();
  double _depthMaskCutoff = 0.5;
  double _depthMaskAlpha = 1.0;
  int _depthMaskTexCoord = 0;

  /// Configures cutout coverage for the depth-writing passes: the camera
  /// depth, the shadow maps, and the main pass's coverage pre-draw, which is
  /// what cuts the surface out on screen.
  ///
  /// [masked] defaults to whether a [texture] is given; pass true to mask by
  /// the constant and vertex-color alpha alone (sampling white). Pass [hashed]
  /// true for scale-adaptive hashed alpha testing instead of a hard [cutoff].
  /// The [texture]'s color also tints metallic screen-space reflections, so
  /// pass the base color map.
  @protected
  void configureDepthAlphaMask({
    bool? masked,
    required TextureSource? texture,
    TextureTransform? transform,
    int texCoord = 0,
    double cutoff = 0.5,
    double alpha = 1.0,
    bool hashed = false,
  }) {
    _depthMasked = masked ?? texture != null;
    _depthMaskHashed = hashed;
    _depthMaskTexture = texture;
    _depthMaskTransform = transform ?? TextureTransform();
    _depthMaskTexCoord = texCoord.clamp(0, 1);
    _depthMaskCutoff = cutoff;
    _depthMaskAlpha = alpha;
  }

  /// The generated vertex shaders for a `vertex { }` material, keyed by the
  /// variant the geometry selects (`'unskinned'`, `'skinned'`, `'depth'`), or
  /// null when the material does not customize the vertex stage. Resolved by
  /// the loader from the sidecar's `vertex` map and the shader bundle.
  Map<String, gpu.Shader>? _vertexShaders;

  @override
  gpu.Shader? materialVertexShader(String variant) => _vertexShaders?[variant];

  InstanceAttributeSchema? _instanceAttributes;

  @override
  InstanceAttributeSchema? get instanceAttributes => _instanceAttributes;

  VertexAttributeSchema? _vertexAttributes;

  @override
  VertexAttributeSchema? get vertexAttributes => _vertexAttributes;

  /// Replaces the generated vertex variants after a shader-library refresh (a
  /// hot-reloaded `.fmat` gaining, losing, or recompiling its `vertex { }`
  /// block). Pair with [updateFromMetadata].
  @internal
  void updateVertexShaders(Map<String, gpu.Shader>? shaders) {
    _vertexShaders = shaders;
    _resetVelocityParams();
  }

  // 16 zero bytes (a std140 vec4) for the VertexKeepAlive block below.
  static final ByteData _zeroKeepAlive = ByteData(16);

  @override
  void bindVertexStage(
    gpu.RenderPass pass,
    gpu.Shader vertexShader,
    TransientWriter transientsBuffer,
  ) {
    // The generated vertex variant declares the same MaterialParams block as
    // the fragment shader, so a parameter reads the same value in both stages.
    // The variant's keep-alive references the block (see
    // MATERIAL_PARAMS_KEEP_ALIVE in the emitter) so it survives compilation
    // even when Vertex() reads no parameter; binding an optimized-out block
    // crashes the Metal backend.
    parameters.bindUniformBlock(pass, vertexShader, transientsBuffer);
    parameters.bindVertexSamplers(pass, vertexShader);
    // Bind the keep-alive block (name must match kVertexKeepAliveBlock in the
    // emitter) to zero: the generated shader multiplies the mesh inputs by it
    // so the optimizer cannot strip a declared attribute when a Vertex() hook
    // replaces the outputs, and zero makes it invisible.
    pass.bindUniform(
      vertexShader.cachedUniformSlot('VertexKeepAlive'),
      transientsBuffer.emplace(_zeroKeepAlive),
    );
  }

  /// The engine shading model used by this material.
  FmatShadingModel get shadingModel => _shadingModel;

  FmatShadingModel _shadingModel;
  FmatBlending _blending;
  FmatCulling _culling;
  bool _depthWrite;
  bool _effectsDepth;
  gpu.CompareFunction _depthCompare;

  /// Re-reads the render state and parameters from a regenerated [fragmentShader]
  /// and sidecar [metadata] (a hot-reloaded `.fmat`), in place.
  ///
  /// Updates culling, blending, shading model, and the parameter layout without
  /// replacing the material instance, so every primitive already using it picks
  /// up the change. Explicitly-set parameter values are preserved; see
  /// [MaterialParameters.updateFromMetadata].
  @override
  void updateFromMetadata(
    gpu.Shader fragmentShader,
    Map<String, Object?> metadata,
  ) {
    // A material that loads in the background, or failed to, draws nothing
    // until its shaders arrive here. No setter on a mesh or node sees that,
    // so the scene pre-pass walks every node again, including those that
    // settled while it loaded.
    if (drawsNothing) PrePassEpoch.bump();
    _shadingModel = _parseShadingModel(metadata['shading_model']);
    final declaredBlending = _parseBlending(metadata['blending']);
    // Reapplied only when the `.fmat` changes it, so blending set at runtime
    // survives an unrelated edit.
    if (declaredBlending != _blending) {
      blending = _materialBlending(declaredBlending);
    }
    _blending = declaredBlending;
    _culling = _parseCulling(metadata['culling']);
    _depthWrite = metadata['depth_write'] == true;
    _effectsDepth = metadata['effects_depth'] == true;
    _writesDepthOverride = metadata['writes_depth_override'] == true;
    _depthOverrideFallback = metadata['depth_override_fallback'] == true;
    _warnedDepthOverrideFallback = false;
    _depthCompare = _parseDepthCompare(metadata['depth_test']);
    _sceneInputs = _parseSceneInputs(metadata['engine_inputs']);
    _rebuildEffectiveSceneInputs();
    _environmentLighting = metadata['environment_lighting'] != false;
    // A reloaded declaration is a new schema object, which invalidates the
    // widened vertex layouts and instance buffers keyed on the old one.
    _instanceAttributes = InstanceAttributeSchema.fromMetadata(metadata);
    _vertexAttributes = VertexAttributeSchema.fromMetadata(metadata);
    _vertexNeedsFullAttributes =
        metadata['vertex_needs_full_attributes'] == true;
    _vertexDisplacesPosition = metadata['vertex_displaces_position'] != false;
    _velocityParameterNames = _parseVelocityParameterNames(
      metadata['velocity_parameters'],
    );
    _vertexReadsCameraPosition =
        metadata['vertex_reads_camera_position'] == true;
    _usesPlanarReflection = parsePlanarReflectionInput(
      metadata['engine_inputs'],
    );
    _sceneColorReach = _parseSceneColorReach(metadata['scene_color_reach']);
    final declaredDepthLayer = _parseDepthLayer(metadata['depth_layer']);
    if (declaredDepthLayer != _declaredDepthLayer) {
      _declaredDepthLayer = declaredDepthLayer;
      depthLayer = declaredDepthLayer;
    }
    final declaredRenderOrder = _parseRenderOrder(metadata['render_order']);
    if (declaredRenderOrder != _declaredRenderOrder) {
      _declaredRenderOrder = declaredRenderOrder;
      renderOrder = declaredRenderOrder;
    }
    final declaredBlendState = resolveDeclaredBlendState(
      _blending,
      metadata['blend_equation'],
    );
    if (declaredBlendState != _declaredBlendState) {
      _declaredBlendState = declaredBlendState;
      blendState = declaredBlendState;
    }
    markMaterialSceneInputsChanged();
    _skipsOcclusion = sidecarSkipsOcclusion(metadata);
    setFragmentShader(fragmentShader);
    parameters.updateFromMetadata(fragmentShader, metadata);
    _resetVelocityParams();
    // The rebuilt block holds the features' defaults again. A feature the
    // edit removed is dropped from what the definition switches on.
    _features = _parseFeatures(metadata['features']);
    _applyFeatures();
  }

  /// Per-material image-based-lighting environment, overriding the scene-wide
  /// environment when set. Only used for [FmatShadingModel.lit] materials.
  EnvironmentMap? environment;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    pass.setCullMode(renderCullMode);
    pass.setWindingOrder(drawWindingOrder);
    final shader = fragmentShaderForLighting(lighting);
    // A text variant swaps SSAO for glyph data and never takes the lightmap.
    final text = lighting.drawsTextGlyphs && supportsTextGlyphs;
    final lightmap = usesLightmapVariant && !text;

    if (shadingModel == FmatShadingModel.shadowCatcher) {
      _packEngineFragInfo(lighting, lighting.environmentMap);
      pass.bindUniform(
        shader.cachedUniformSlot('FragInfo'),
        transientsBuffer.emplace(_fragInfoBytes),
      );
      // The catcher's generated fragment samples only the shadow atlas, the
      // occlusion chain, and (in its shadow variant) the punctual textures.
      // The radiance/BRDF/SH samplers and the fog block are compiled out of
      // it, and binding an absent slot fails, so it takes its own bind set.
      EngineLightingUniforms.bindShadowCatcherTextures(
        pass,
        shader,
        lighting,
        bindShadows: !usesNoShadowVariant(lighting),
      );
    } else {
      final lit = shadingModel != FmatShadingModel.unlit;
      final env = environment ?? lighting.environmentMap;
      // An unlit material that declares engine inputs carries the FragInfo
      // block too (the screen-UV mapping, the input gates, and the camera
      // basis its accessors unproject with), but none of the lighting
      // samplers, so it costs no texture unit. The generated shader declares
      // the block only in that case, so this condition must match the
      // emitter's.
      final bindSceneInputs =
          _needsMinMaxSceneColor &&
              !_sceneInputs.contains(RenderInput.opaqueSceneColor)
          ? {..._sceneInputs, RenderInput.opaqueSceneColor}
          : _sceneInputs;
      if (lit || bindSceneInputs.isNotEmpty) {
        _packEngineFragInfo(lighting, env);
        pass.bindUniform(
          shader.cachedUniformSlot('FragInfo'),
          transientsBuffer.emplace(_fragInfoBytes),
        );
        if (bindSceneInputs.isNotEmpty) {
          EngineLightingUniforms.bindSceneInputTextures(
            pass,
            shader,
            lighting,
            bindSceneInputs,
          );
        }
      }
      if (lit) {
        // TODO(material-permutations): add an SSAO sampler to filtered scene
        // color permutations without exceeding the backend sampler limit.
        EngineLightingUniforms.bindEngineTextures(
          pass,
          shader,
          lighting,
          env,
          bindSsao:
              !text &&
              _environmentLighting &&
              !_sceneInputs.contains(RenderInput.filteredSceneColor),
          bindEnvironment: _environmentLighting,
          bindShadows: !usesNoShadowVariant(lighting),
          bindDiffuseSh: !lightmap,
          cubeShader: usesRadianceCubeVariant(lighting),
        );
        if (lightmap) {
          bindLightmap(pass, shader, transientsBuffer);
        }
        if (_usesPlanarReflection) {
          EngineLightingUniforms.bindPlanarReflection(
            pass,
            shader,
            transientsBuffer,
            lighting,
            this,
          );
        }
        // Lit `.fmat` shaders include the lighting framework (and thus
        // fog.glsl), so they carry the FogInfo block. Unlit `.fmat` shaders do
        // not; fog on those is a TODO(fog): give the unlit `.fmat` template
        // the fog block.
        EngineLightingUniforms.bindFog(
          pass,
          shader,
          transientsBuffer,
          lighting,
        );
      }
    }
    // Every shading model's Surface() and debug hook may read
    // GetViewDirection.
    EngineLightingUniforms.bindViewInfo(
      pass,
      shader,
      transientsBuffer,
      lighting,
    );

    parameters.bind(pass, shader, transientsBuffer);
    // Bind the fragment keep-alive block (name matches kFragmentKeepAliveBlock
    // in the emitter) to zero. The generated fragment references every
    // declared resource through it (the MaterialParams block, any unreferenced
    // sampler, and the engine scene inputs) so none can be optimized out; the
    // emitter declares it whenever the material has a parameter or an engine
    // input, so this condition must match. `planar_reflection` is an engine
    // input to the emitter but not a scene input here, so it is named
    // separately.
    if (parameters.hasAnyParameters ||
        _sceneInputs.isNotEmpty ||
        _usesPlanarReflection ||
        _writesDepthOverride ||
        _needsMinMaxSceneColor) {
      pass.bindUniform(
        shader.cachedUniformSlot('FragmentKeepAlive'),
        transientsBuffer.emplace(_zeroKeepAlive),
      );
    }
  }

  @override
  bool isOpaque() => _blending == FmatBlending.opaque;

  @override
  @internal
  bool get depthAlphaMasked => _depthMasked;

  static final gpu.SamplerOptions _depthMaskSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.repeat,
    heightAddressMode: gpu.SamplerAddressMode.repeat,
  );

  static final Float32List _depthMaskScratch = Float32List(12);
  static final ByteData _depthMaskBytes = ByteData.sublistView(
    _depthMaskScratch,
  );

  @override
  @internal
  void bindDepthAlphaMask(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    final transform = _depthMaskTransform;
    final rotation = transform.rotation;
    _depthMaskScratch
      ..[0] = _depthMaskCutoff
      ..[1] = _depthMaskAlpha
      ..[2] = 1.0
      ..[3] = _depthMaskHashed ? 1.0 : 0.0
      ..[4] = transform.offset.x
      ..[5] = transform.offset.y
      ..[6] = transform.scale.x
      ..[7] = transform.scale.y
      ..[8] = math.cos(rotation)
      ..[9] = math.sin(rotation)
      ..[10] = _depthMaskTexCoord.toDouble()
      ..[11] = 0.0;
    pass.bindUniform(
      shader.cachedUniformSlot('MaskInfo'),
      transientsBuffer.emplace(_depthMaskBytes),
    );
    final source = _depthMaskTexture;
    final resolved = resolveTextureSource(source);
    pass.bindTexture(
      shader.cachedUniformSlot('mask_texture'),
      Material.whitePlaceholder(resolved),
      sampler: samplerOrPlaceholder(
        resolved,
        textureSourceSampler(source) ?? _depthMaskSampler,
      ),
    );
  }

  @override
  @internal
  gpu.CullMode get renderCullMode {
    if (_culling == FmatCulling.back && doubleSided) {
      return gpu.CullMode.none;
    }
    return _cullMode(_culling);
  }

  @override
  @internal
  bool get translucentDepthWrite => _depthWrite;

  @override
  @internal
  bool get translucentEffectsDepth => _depthWrite || _effectsDepth;

  @override
  @internal
  gpu.CompareFunction get depthCompare => _depthCompare;
}

gpu.CullMode _cullMode(FmatCulling culling) => switch (culling) {
  FmatCulling.back => gpu.CullMode.backFace,
  FmatCulling.front => gpu.CullMode.frontFace,
  FmatCulling.none => gpu.CullMode.none,
};

FmatShadingModel _parseShadingModel(Object? value) => switch (value) {
  'unlit' => FmatShadingModel.unlit,
  'physical' => FmatShadingModel.physical,
  'shadowCatcher' => FmatShadingModel.shadowCatcher,
  _ => FmatShadingModel.lit,
};

MaterialBlending _materialBlending(FmatBlending blending) => switch (blending) {
  // Min and max have no preset, the declared blend state carries them.
  FmatBlending.opaque ||
  FmatBlending.alpha ||
  FmatBlending.min ||
  FmatBlending.max => MaterialBlending.normal,
  FmatBlending.additive => MaterialBlending.additive,
  FmatBlending.multiply => MaterialBlending.multiply,
  FmatBlending.screen => MaterialBlending.screen,
  FmatBlending.subtract => MaterialBlending.subtract,
};

FmatBlending _parseBlending(Object? value) => switch (value) {
  'alpha' => FmatBlending.alpha,
  'additive' => FmatBlending.additive,
  'multiply' => FmatBlending.multiply,
  'screen' => FmatBlending.screen,
  'subtract' => FmatBlending.subtract,
  'min' => FmatBlending.min,
  'max' => FmatBlending.max,
  _ => FmatBlending.opaque,
};

MaterialBlendOperation _parseBlendOp(Object? value) => switch (value) {
  'subtract' => MaterialBlendOperation.subtract,
  'reverse_subtract' => MaterialBlendOperation.reverseSubtract,
  'min' => MaterialBlendOperation.min,
  'max' => MaterialBlendOperation.max,
  _ => MaterialBlendOperation.add,
};

MaterialBlendFactor _parseBlendFactor(
  Object? value,
  MaterialBlendFactor fallback,
) => switch (value) {
  'zero' => MaterialBlendFactor.zero,
  'one' => MaterialBlendFactor.one,
  'src_color' => MaterialBlendFactor.sourceColor,
  'one_minus_src_color' => MaterialBlendFactor.oneMinusSourceColor,
  'src_alpha' => MaterialBlendFactor.sourceAlpha,
  'one_minus_src_alpha' => MaterialBlendFactor.oneMinusSourceAlpha,
  'dst_color' => MaterialBlendFactor.destinationColor,
  'one_minus_dst_color' => MaterialBlendFactor.oneMinusDestinationColor,
  'dst_alpha' => MaterialBlendFactor.destinationAlpha,
  'one_minus_dst_alpha' => MaterialBlendFactor.oneMinusDestinationAlpha,
  'src_alpha_saturated' => MaterialBlendFactor.sourceAlphaSaturated,
  _ => fallback,
};

/// Resolves the initial [Material.blendState] from a sidecar's `blending` mode
/// and optional `blend_equation` block.
///
/// Returns null for `opaque`, `alpha`, and `additive` without an explicit
/// `blend_equation`, preserving the zero-overhead default translucent path.
@visibleForTesting
MaterialBlendState? resolveDeclaredBlendState(
  FmatBlending blending,
  Object? blendEquationMeta,
) {
  if (blending == FmatBlending.opaque) return null;
  if (blendEquationMeta is Map) {
    return MaterialBlendState(
      colorOperation: _parseBlendOp(blendEquationMeta['color_op']),
      alphaOperation: _parseBlendOp(blendEquationMeta['alpha_op']),
      sourceColorFactor: _parseBlendFactor(
        blendEquationMeta['src_color'],
        MaterialBlendFactor.one,
      ),
      destinationColorFactor: _parseBlendFactor(
        blendEquationMeta['dst_color'],
        MaterialBlendFactor.oneMinusSourceAlpha,
      ),
      sourceAlphaFactor: _parseBlendFactor(
        blendEquationMeta['src_alpha'],
        MaterialBlendFactor.one,
      ),
      destinationAlphaFactor: _parseBlendFactor(
        blendEquationMeta['dst_alpha'],
        MaterialBlendFactor.oneMinusSourceAlpha,
      ),
    );
  }
  return switch (blending) {
    FmatBlending.multiply => MaterialBlendState.multiply,
    FmatBlending.screen => MaterialBlendState.screen,
    FmatBlending.subtract => MaterialBlendState.subtract,
    FmatBlending.min => MaterialBlendState.min,
    FmatBlending.max => MaterialBlendState.max,
    FmatBlending.opaque || FmatBlending.alpha || FmatBlending.additive => null,
  };
}

gpu.CompareFunction _parseDepthCompare(Object? value) => switch (value) {
  'always' => gpu.CompareFunction.always,
  _ => gpu.CompareFunction.lessEqual,
};

FmatCulling _parseCulling(Object? value) => switch (value) {
  'front' => FmatCulling.front,
  'none' => FmatCulling.none,
  _ => FmatCulling.back,
};

int _materialLoadsInFlight = 0;
Completer<void>? _materialLoadsSettled;

/// Whether a material made from a definition is still loading its `.fmat`.
@internal
bool get fmatMaterialLoadsPending => _materialLoadsInFlight > 0;

/// Completes when every such load in flight has settled, successfully or
/// not, or null when none is in flight. Never completes with an error.
@internal
Future<void>? get fmatMaterialLoadsSettled => _materialLoadsInFlight == 0
    ? null
    : (_materialLoadsSettled ??= Completer<void>()).future;

/// The earlier name of [FmatMaterial].
/// {@category Materials}
@Deprecated('Use FmatMaterial.')
typedef PreprocessedMaterial = FmatMaterial;
