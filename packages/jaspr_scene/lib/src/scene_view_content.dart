import 'package:scene3d/scene.dart';

/// What a `SceneView` draws, returned from its `create` callback.
///
/// The view owns [scene] from then on and disposes it when it leaves the
/// page.
final class SceneViewContent {
  SceneViewContent({required this.scene, required this.camera, this.onFrame});

  /// The scene drawn.
  final Scene scene;

  /// The camera drawn from. Assign another to switch.
  Camera camera;

  /// Called before each frame with the seconds since the last one, the place
  /// to move things.
  void Function(double deltaSeconds)? onFrame;
}
