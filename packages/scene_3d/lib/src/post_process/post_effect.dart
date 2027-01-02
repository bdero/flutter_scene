import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/custom_render_pass.dart' show RenderInput;
import 'package:scene_3d/src/shader_uniform_bindings.dart';
import 'package:scene_3d/src/render/frame_transients.dart';

/// Where in the post-processing chain a [PostEffect] runs.
/// {@category Rendering}
enum PostInsertion {
  /// Runs on the linear HDR scene color, before tone mapping. The shader
  /// should output linear HDR premultiplied by alpha, the same contract as
  /// a material fragment shader.
  beforeTonemap,

  /// Runs on the display-referred image, after tone mapping.
  afterTonemap,
}

/// A custom, user-authored post-processing effect: a fragment shader that
/// reads the current color and writes a new one.
///
/// This is the post-processing counterpart of `ShaderMaterial`. Author a
/// fragment shader, compile it through the `flutter_gpu_shaders` build hook
/// into a `.shaderbundle`, load it, wrap it in a [PostEffect], and add it
/// to `Scene.postProcess.customEffects`.
///
/// ## Engine-bound resources
///
/// The engine binds the current color to a `sampler2D input_color`, which
/// the shader samples at the `v_uv` varying:
///
/// ```glsl
/// uniform sampler2D input_color;
/// in vec2 v_uv;
/// out vec4 frag_color;
/// void main() { frag_color = texture(input_color, v_uv); }
/// ```
///
/// Set [useFrameInfo] to also receive a `PostFrameInfo` block with the
/// target resolution, texel size, and a seconds time value:
///
/// ```glsl
/// uniform PostFrameInfo {
///   vec2 resolution;
///   vec2 texel_size;
///   float time;
///   float _pad;
/// } frame;
/// ```
///
/// ## Scene depth
///
/// Pass `inputs: {RenderInput.depth}` to also read the scene's depth. The
/// engine then draws its depth prepass and binds it to a
/// `sampler2D scene_depth`, whose red channel holds the planar view depth of
/// the nearest surface in world units, or the far depth where nothing drew.
/// Read it with `textureLod(scene_depth, uv, 0.0)`, since it is not
/// filtered. A shader that declares a `PostDepthInfo` block gets the
/// camera's depth range with it:
///
/// ```glsl
/// uniform PostDepthInfo {
///   vec4 depth_params; // x far depth, y near depth
/// } depth_info;
/// ```
///
/// Declare your own uniform blocks and textures and set them by name with
/// [setUniformBlock] / [setTexture], exactly like `ShaderMaterial`; the
/// std140 packing rules are the same (see `doc/materials.md`).
///
/// A [PostInsertion.beforeTonemap] effect should output linear HDR
/// premultiplied by alpha; a [PostInsertion.afterTonemap] effect works on
/// the display-referred image.
///
/// ## Reading the previous frame
///
/// Set [keepsHistory] for an effect that builds on its own last result, a
/// trail or an accumulation. The engine then keeps what the effect drew and
/// binds it the next frame as a second sampler:
///
/// ```glsl
/// uniform sampler2D previous_color;
/// ```
///
/// On a view's first frame, and the frame after it resizes, there is no last
/// result, and `previous_color` is the same image as `input_color`.
/// {@category Rendering}
class PostEffect {
  PostEffect({
    gpu.Shader? fragmentShader,
    this.insertion = PostInsertion.beforeTonemap,
    this.enabled = true,
    this.useFrameInfo = false,
    this.inputs = const {},
    this.keepsHistory = false,
  }) : assert(
         inputs.every((input) => input == RenderInput.depth),
         'A PostEffect reads RenderInput.depth only; use a CustomRenderPass '
         'for the other inputs.',
       ),
       _fragmentShader = fragmentShader;

  /// The engine buffers the shader reads besides the color. Only
  /// [RenderInput.depth] is available to a post effect; a `CustomRenderPass`
  /// reaches the rest.
  final Set<RenderInput> inputs;

  /// Readies the effect for a frame, returning false to sit this frame out
  /// (an effect whose shader is still loading).
  @internal
  bool prepare() => true;

  /// The load a [prepare] that returned false waits on, so the scene can
  /// repaint when it lands.
  @internal
  Future<void>? get pendingLoad => null;

  gpu.Shader? _fragmentShader;

  /// The fragment shader run for this effect. Set it via the constructor or
  /// [setFragmentShader]; reading it throws until one is set.
  gpu.Shader get fragmentShader {
    final shader = _fragmentShader;
    if (shader == null) {
      throw StateError('PostEffect has no fragment shader set.');
    }
    return shader;
  }

  /// Assigns the fragment shader run for this effect.
  void setFragmentShader(gpu.Shader shader) => _fragmentShader = shader;

  /// Where in the chain this effect runs.
  PostInsertion insertion;

  /// Whether this effect runs. Disabled effects are skipped.
  bool enabled;

  /// Whether the engine binds the `PostFrameInfo` block. Set this when the
  /// shader declares and uses it.
  bool useFrameInfo;

  /// Whether the engine keeps this effect's output and binds it the next
  /// frame as `sampler2D previous_color`. Costs a pair of textures the size
  /// of the view for as long as the effect runs. Fixed when the effect is
  /// made, so a build with no such effect carries none of the bookkeeping.
  final bool keepsHistory;

  /// The chunks of the engine's base shader bundle this effect draws with,
  /// for the effects the engine ships. A frame waits for them.
  @internal
  List<String> get shaderChunks => const [];

  /// Called before the effect draws, once its [shaderChunks] have loaded.
  /// [input] is the image it is about to read, and [copyInputTo] copies that
  /// image into a texture of the effect's own.
  @internal
  void prepareInput(
    gpu.Texture input,
    void Function(gpu.Texture destination) copyInputTo,
  ) {}

  final ShaderUniformBindings _bindings = ShaderUniformBindings();

  /// Assigns the byte contents of a uniform block by name (std140 layout).
  void setUniformBlock(String name, ByteData? bytes) =>
      _bindings.setUniformBlock(name, bytes);

  /// Convenience wrapper around [setUniformBlock] that packs floats.
  void setUniformBlockFromFloats(String name, List<double> floats) =>
      _bindings.setUniformBlockFromFloats(name, floats);

  /// Reads back a previously-set uniform block, or `null`.
  ByteData? getUniformBlock(String name) => _bindings.getUniformBlock(name);

  /// All currently-bound uniform block names.
  Iterable<String> get uniformBlockNames => _bindings.uniformBlockNames;

  /// Assigns a texture to a sampler uniform by name.
  void setTexture(
    String name,
    gpu.Texture? texture, {
    gpu.SamplerOptions? sampler,
  }) => _bindings.setTexture(name, texture, sampler: sampler);

  /// Reads back a previously-set texture binding, or `null`.
  gpu.Texture? getTexture(String name) => _bindings.getTexture(name);

  /// All currently-bound sampler names.
  Iterable<String> get textureNames => _bindings.textureNames;

  /// Binds this effect's own uniform blocks and textures. Engine-internal.
  void bindUniforms(gpu.RenderPass pass, TransientWriter transientsBuffer) =>
      _bindings.bind(pass, fragmentShader, transientsBuffer);
}
