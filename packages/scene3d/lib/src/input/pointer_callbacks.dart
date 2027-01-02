import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Ray, Vector2;

import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/raycast.dart';

/// A pointer over a view, with what it is over in the scene.
///
/// A node's [ScenePointerCallbacks] get one, and so do the nodes above it in
/// turn, until one calls [stopPropagation].
/// {@category Picking and input}
final class ScenePointerEvent {
  /// Describes a pointer at [position] casting [ray], which found [hit].
  ScenePointerEvent({
    required this.position,
    required this.ray,
    required this.hit,
    this.pointer = 0,
    this.buttons = 0,
  });

  /// Where the pointer is, in the view's logical pixels from its top left,
  /// or null for one that was aimed by a ray alone.
  final Vector2? position;

  /// The world-space ray the pointer casts.
  final Ray ray;

  /// The nearest surface under the pointer, or null over empty space.
  ///
  /// While a press is held this is whatever the pointer is over now, which
  /// need not be the node that was pressed.
  final SceneRaycastHit? hit;

  /// Tells pointers apart. It stays the same from a press to its release.
  final int pointer;

  /// The buttons held, as bits. The primary button or a finger is 1, the
  /// secondary button 2 and the middle button 4.
  final int buttons;

  bool _stopped = false;
  bool _claimed = false;

  /// The node under the pointer, or null over empty space.
  Node? get node => hit?.node;

  /// Keeps the event from the nodes above the one handling it.
  void stopPropagation() => _stopped = true;

  /// Whether [stopPropagation] has been called.
  bool get isPropagationStopped => _stopped;

  /// Takes the whole press for the scene, so a camera controller or a
  /// scrollable around the view does not follow it too.
  ///
  /// Call it from `onPointerDown` to drag a node. It does nothing at any
  /// other time, and the press no longer ends in a tap.
  void claim() => _claimed = true;

  /// Whether [claim] has been called.
  bool get isClaimed => _claimed;
}

/// Called with a pointer event from the scene.
/// {@category Picking and input}
typedef ScenePointerCallback = void Function(ScenePointerEvent event);

/// What a [Node] does when a pointer touches it or anything below it.
///
/// The declarative scene elements set these from their own properties. Set
/// [Node.pointerCallbacks] to add them to a node built in code.
///
/// An event goes to the nearest surface under the pointer and then up the
/// tree, so callbacks on a model's node cover every mesh in the model. A
/// surface in front blocks what is behind it whether or not it has callbacks
/// of its own, unless its [Node.raycastable] is false.
/// {@category Picking and input}
@immutable
final class ScenePointerCallbacks {
  /// Makes a set of callbacks. Leave out the ones you do not need, since a
  /// scene with no hover callback casts no ray as the mouse moves.
  const ScenePointerCallbacks({
    this.onTap,
    this.onHover,
    this.onPointerDown,
    this.onPointerMove,
    this.onPointerUp,
    this.onPointerCancel,
    this.cursor,
  });

  /// Called when the primary button or a finger is pressed and released on
  /// the node without becoming a drag.
  final ScenePointerCallback? onTap;

  /// Called with true when a mouse moves onto the node or anything below it,
  /// and with false when it leaves. A touch does not hover.
  ///
  /// It is found out as the mouse moves, so a node that moves away from a
  /// still mouse hears about it on the next movement.
  final void Function(bool hovering)? onHover;

  /// Called when a button or a finger is pressed on the node.
  ///
  /// The node then holds the pointer. Its [onPointerMove], [onPointerUp] and
  /// [onPointerCancel] get the rest of the press wherever the pointer goes.
  final ScenePointerCallback? onPointerDown;

  /// Called when a pointer pressed on the node moves, and when a mouse with
  /// no button held moves over it.
  final ScenePointerCallback? onPointerMove;

  /// Called when a press that began on the node ends.
  final ScenePointerCallback? onPointerUp;

  /// Called in place of [onPointerUp] when the platform takes the press away.
  final void Function()? onPointerCancel;

  /// The mouse cursor over the node, in the host's own type, a `MouseCursor`
  /// in Flutter and a CSS `cursor` value on a page. The innermost node with
  /// one wins.
  final Object? cursor;

  /// Whether a mouse moving with no button held matters to these callbacks.
  bool get wantsHover =>
      onHover != null || onPointerMove != null || cursor != null;
}
