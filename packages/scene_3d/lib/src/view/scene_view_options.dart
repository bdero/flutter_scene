import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Ray, Vector2;

import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/raycast.dart';

/// A pointer over a view, with what it is over in the scene.
/// {@category Picking and input}
@immutable
final class ScenePointerEvent {
  /// Describes a pointer at [position] casting [ray], which found [hit].
  const ScenePointerEvent({
    required this.position,
    required this.ray,
    required this.hit,
  });

  /// Where the pointer is, in the view's logical pixels from its top left.
  final Vector2 position;

  /// The world-space ray from the camera through [position].
  final Ray ray;

  /// The nearest surface under the pointer, or null over empty space.
  final SceneRaycastHit? hit;

  /// The node under the pointer, or null over empty space.
  Node? get node => hit?.node;
}
