import 'package:jaspr/jaspr.dart';
import 'package:meta/meta.dart' show internal;
import 'package:scene3d/scene.dart' show Camera, ResourceGroup, Scene, Size2D;
import 'package:vector_math/vector_math.dart' show Vector2, Vector3;

/// Hands a `SceneView`'s scene to the components below it.
///
/// Read it with [SceneScope.of] from anything a view's `builder` returns.
class SceneScope extends InheritedComponent {
  const SceneScope({
    required this.scene,
    required this.elapsed,
    required this.frame,
    required this.reducedMotion,
    required this.internalChildLoads,
    required this.worldToView,
    required this.internalCamera,
    required this.internalViewSize,
    required super.child,
    super.key,
  });

  /// The scene the view draws.
  final Scene scene;

  /// How long the view has been drawing. It stands still while frames stop,
  /// so time-driven components pause with the view.
  final ValueListenable<Duration> elapsed;

  /// Notifies after each frame reaches the canvas.
  final Listenable frame;

  /// Whether the visitor asked for less motion, as the view's
  /// `reducedMotion` policy reports it.
  final bool reducedMotion;

  /// Loads the view waits for before it reveals itself. Models add theirs.
  @internal
  final ResourceGroup internalChildLoads;

  /// Where a world-space point lands on the view, in CSS pixels from its
  /// top left, or null while it is behind the camera.
  final Vector2? Function(Vector3 worldPoint) worldToView;

  /// The camera the last frame drew from, or null before the first.
  @internal
  final Camera? Function() internalCamera;

  /// The view's size in CSS pixels.
  @internal
  final Size2D Function() internalViewSize;

  /// The scope of the nearest view above [context].
  static SceneScope of(BuildContext context) {
    final scope = maybeOf(context);
    if (scope == null) {
      throw StateError(
        'No SceneView was found above this component. Scene components go '
        'in what a SceneView builder returns.',
      );
    }
    return scope;
  }

  /// The scope of the nearest view above [context], or null.
  static SceneScope? maybeOf(BuildContext context) =>
      context.dependOnInheritedComponentOfExactType<SceneScope>();

  @override
  bool updateShouldNotify(SceneScope oldComponent) =>
      !identical(scene, oldComponent.scene) ||
      reducedMotion != oldComponent.reducedMotion;
}
