import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/points/points_shaders.dart';
import 'package:scene_3d/src/post_process/post_effect.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart' show RenderInput;
import 'package:scene_3d/src/render/view_sizing.dart';

/// Eye-dome lighting, a post effect that shades each pixel by how far it
/// sits behind its neighbors.
///
/// It gives depth cues to geometry with no normals to light, which is what
/// an unlit point cloud needs to read as a shape instead of a flat patch of
/// color. Add one to `Scene.postProcess.customEffects`:
///
/// ```dart
/// scene.postProcess.customEffects.add(EyeDomeLighting());
/// ```
///
/// It works from the scene's depth, so it shades every opaque surface in
/// view, meshes included, and leaves the background alone. Its shaders load
/// the first time a scene draws with it, and the effect sits out until they
/// arrive; `Scene.preload(points: true)` loads them up front.
/// {@category Point clouds}
class EyeDomeLighting extends PostEffect {
  /// Creates the effect at [strength], reading neighbors [radius] logical
  /// pixels away.
  EyeDomeLighting({this.strength = 1.0, this.radius = 1.4, super.enabled})
    : super(
        insertion: PostInsertion.beforeTonemap,
        useFrameInfo: true,
        inputs: const {RenderInput.depth},
      );

  /// How dark a depth step shades. 0 leaves the image unchanged.
  double strength;

  /// How far away the neighbors a pixel is compared with are, in logical
  /// pixels. Larger values draw wider, softer outlines.
  double radius;

  gpu.Shader? _shader;

  @override
  bool prepare() {
    if (!pointsShadersReady()) return false;
    if (_shader == null) {
      final shader = loadedPointsShaderLibrary!['EyeDomeLightingFragment'];
      if (shader == null) return false;
      setFragmentShader(_shader = shader);
    }
    setUniformBlockFromFloats('EyeDomeInfo', [
      strength,
      radius * currentViewSizingPixelRatio,
      0.0,
      0.0,
    ]);
    return true;
  }

  @override
  Future<void>? get pendingLoad => pointsShaderLibraryLoad;
}
