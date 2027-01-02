import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/scale_library.dart' deferred as scale;
import 'package:vector_math/vector_math.dart';

/// The engine's work for large scenes: batching meshes that hold still, and
/// culling what a view's large occluders hide.
///
/// Neither helps a scene of a few meshes, so the code is a deferred library,
/// asked for the first time a scene holds [itemThreshold] items. A web page
/// that never does never downloads it. Until it arrives, and where it never
/// does, every mesh is drawn on its own and the frustum alone culls.
abstract final class SceneScale {
  /// Turns batching off everywhere, for comparing against drawing each mesh
  /// on its own.
  static bool batching = true;

  /// Turns occlusion culling off everywhere, for comparing against drawing
  /// what the frustum keeps.
  static bool occlusion = true;

  /// Frames a mesh holds still before it joins a batch.
  static int settleFrames = 30;

  /// How many items a scene holds before the library is asked for.
  static const int itemThreshold = 64;

  /// Whether this build has the library at all. A page that will never draw
  /// a large scene can leave it, and the loader a deferred library needs,
  /// out of its script with
  /// `--dart-define=flutter_scene.scene_scale=false`.
  static const bool compiled = bool.fromEnvironment(
    'flutter_scene.scene_scale',
    defaultValue: true,
  );

  /// Items the last pass of a view left out because occluders hid them.
  static int lastOcclusionCulled = 0;

  /// Once a frame: moves items that have held still into batches.
  static void Function(RenderScene scene, bool paused)? updateBatches;

  /// Takes a batch apart, putting its members back in the render scene.
  static void Function(RenderScene scene, StaticBatch batch)? dissolveBatch;

  /// Draws a view's large occluders and sets the scene's occlusion test.
  static void Function(
    RenderScene scene,
    Matrix4 viewProjection,
    Frustum frustum,
    Vector3 eye,
    int layerMask,
  )?
  beginOcclusion;

  /// Whether the library has arrived and set the hooks above.
  static bool get isLoaded => updateBatches != null;

  static Future<void>? _load;

  /// Asks for the library, once. Completes when its hooks are set, or at
  /// once in a build without it.
  static Future<void> request() {
    if (!compiled) return Future.value();
    return _load ??= scale.loadLibrary().then((_) => scale.installSceneScale());
  }
}
