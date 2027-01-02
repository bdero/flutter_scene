import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_3d/src/render/custom_render_pass.dart';
import 'package:scene_3d/src/shaders.dart';

/// Blurs each pixel along its motion on screen while the shutter is open, in
/// HDR before bloom and tone mapping.
///
/// Camera motion is reconstructed from depth, so the blur needs the depth
/// prepass, which it turns on. Geometry that moves with the camera, a vehicle
/// the camera rides in say, would smear unless [objectMotion] renders its own
/// motion.
///
/// ```dart
/// scene.postProcess.motionBlur
///   ..enabled = true
///   ..shutter = 0.5
///   ..objectMotion = true;
/// ```
///
/// Only the views a scene draws to the screen blur. A view that resumes after
/// a pause skips the blur for its first frame, so it never blurs against a
/// camera from before the pause.
/// {@category Rendering}
class MotionBlurSettings {
  /// Whether motion blur runs. Off by default.
  bool get enabled => _enabled;
  set enabled(bool value) {
    _enabled = value;
    if (value) _pass ??= MotionBlurPass(this);
  }

  bool _enabled = false;

  // Made when the blur is first turned on, so a build that never does
  // carries none of the pass.
  MotionBlurPass? _pass;

  /// The pass that draws the blur while it is [enabled], else null.
  @internal
  MotionBlurPass? get pass => _enabled ? _pass : null;

  /// The fraction of the frame interval the shutter is open, 0 to 1. 0.5
  /// matches a film camera's 180 degree shutter.
  double shutter = 0.5;

  /// The longest blur, as a fraction of the image width. A longer one is
  /// clamped, and one over four times it is treated as a cut and skipped.
  double maxBlur = 0.04;

  /// Taps along each pixel's motion, up to 16. More is smoother and costs
  /// more.
  int sampleCount = 8;

  /// Whether moving objects render a velocity buffer, so their own motion
  /// blurs and geometry moving with the camera stays sharp. Costs a geometry
  /// pass over the moving objects.
  bool objectMotion = false;
}

/// Most taps the motion blur shader takes, matching its kMaxSamples.
@visibleForTesting
const int kMaxMotionBlurSamples = 16;

/// Packs the motion blur shader's `MotionBlurInfo` block.
@visibleForTesting
Float32List packMotionBlurInfo(MotionBlurSettings settings, Size2D dimensions) {
  final info = Float32List(8);
  info[0] = settings.shutter.clamp(0.0, 1.0);
  info[1] = math.max(settings.maxBlur, 0.0);
  info[2] = settings.sampleCount.clamp(1, kMaxMotionBlurSamples).toDouble();
  info[4] = dimensions.width;
  info[5] = dimensions.height;
  info[6] = 1.0;
  info[7] = dimensions.width == 0 ? 1.0 : dimensions.height / dimensions.width;
  return info;
}

/// The engine-inserted [CustomRenderPass] that renders [MotionBlurSettings].
/// `Scene` adds it to the views that have a previous frame to blur against.
@internal
class MotionBlurPass extends CustomRenderPass {
  MotionBlurPass(this.settings);

  final MotionBlurSettings settings;

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  gpu.Shader? _shaderCache;
  gpu.Shader get _shader =>
      _shaderCache ??= baseShaderLibrary['MotionBlurFragment']!;

  @override
  String get name => 'motion_blur';

  @override
  RenderStage get stage => RenderStage.afterDepthOfField;

  static const Set<RenderInput> _cameraInputs = {RenderInput.depth};
  static const Set<RenderInput> _objectInputs = {
    RenderInput.depth,
    RenderInput.velocity,
  };

  @override
  Set<RenderInput> get inputs =>
      settings.objectMotion ? _objectInputs : _cameraInputs;

  @override
  void execute(RenderPassContext context) {
    final depth = context.sceneDepthLinear;
    if (depth == null) return;
    context.applyShader(
      _shader,
      // Without a velocity buffer the shader never reads that slot, and depth
      // fills it so every declared sampler is bound.
      textures: {
        'input_depth': depth,
        'input_velocity': context.velocityTexture ?? depth,
      },
      samplers: {'input_depth': _nearestClamp, 'input_velocity': _nearestClamp},
      uniforms: {
        'PostCameraPrevInfo': context.cameraPrevInfo,
        'MotionBlurInfo': ByteData.sublistView(
          packMotionBlurInfo(settings, context.dimensions),
        ),
      },
    );
  }
}
