import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' show Offset, Size;
import 'package:flutter_scene/src/flutter/geometry_conversions.dart';
import 'package:scene3d/src/camera.dart';
import 'package:flutter_scene/src/components/semantics_component.dart';
import 'package:flutter_scene/src/components/widget_component.dart';
import 'package:scene3d/src/input/node_pointer_router.dart';
import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/raycast.dart';
import 'package:scene3d/src/scene.dart';
import 'package:vector_math/vector_math.dart' show Ray, Vector2;

/// A programmatic pointer into a scene: a crosshair, a gamepad-driven
/// cursor, a VR laser, or the built-in pointer behind automatic widget
/// input.
///
/// The caller decides where the ray comes from ([pointAt] from a screen
/// position, or [pointAlong] for an arbitrary ray); the pointer owns
/// everything downstream: the raycast, widget-surface UV mapping, event
/// forwarding, capture, and hover state. Several pointers coexist, each
/// with independent capture and hover.
///
/// What it touches hears it. A widget surface gets ordinary Flutter pointer
/// events, and anything else gets its `Node.pointerCallbacks`, from the
/// nearest surface up the tree. A press and release over the same node is a
/// tap, which also calls the `onTap` of a [SemanticsComponent] on a node with
/// no tap callback of its own.
///
/// Filtering has two distinct axes:
///
///  * [layerMask] / [where] / [maxDistance] control what the ray HITS (the
///    occlusion set). Defaults hit everything raycastable, so blocking is
///    physically correct out of the box; a wall in front of a panel stops
///    the pointer.
///  * [interactionMask] controls what this pointer may DRIVE. Widget
///    surfaces and node callbacks hear it only when the nearest hit's node
///    intersects this mask.
///
/// While pressed, the interaction is captured: moves and the release route
/// to the pressed surface or node even when the ray slides off it, the
/// standard pointer-capture semantics that keep drags alive at surface edges.
///
/// Hover over a widget surface ([hoveredWidget], [hoverChanged]) is query
/// state for the caller (crosshair highlights, cursor feedback); it is not
/// forwarded into the widgets (widget-level hover needs MouseTracker
/// integration, a planned follow-up).
/// {@category Picking and input}
class ScenePointer {
  /// Creates a pointer into [scene].
  ScenePointer(
    this.scene, {
    this.layerMask = 0xFFFFFFFF,
    this.interactionMask = 0xFFFFFFFF,
    this.where,
    this.maxDistance = double.infinity,
  });

  /// The scene this pointer casts into.
  final Scene scene;

  /// The occlusion set: layers the ray tests (against [Node.layers]).
  int layerMask;

  /// Which nodes this pointer may drive (against [Node.layers]).
  int interactionMask;

  /// Optional occlusion predicate (exclude the player model, etc.).
  bool Function(Node node)? where;

  /// The pointer's reach, world units.
  double maxDistance;

  static int _nextPointerId = 1;

  /// This pointer's id within each widget surface's forwarding state;
  /// distinct per [ScenePointer] so concurrent pointers never share
  /// capture.
  final int pointerId = _nextPointerId++;

  SceneRaycastHit? _hit;
  WidgetComponent? _hovered;
  WidgetComponent? _captured;
  Offset _lastUv = Offset.zero;
  Offset? _pressUv;
  double _pressTravel = 0.0;

  late final NodePointerRouter _router = NodePointerRouter(
    fallbackTapOf: semanticsTapOf,
  );
  Ray? _ray;
  Vector2? _position;
  // The hit is looked up when asked for while a press is held that hears no
  // moves, so orbiting from a tappable model casts no ray per event.
  bool _hitIsStale = false;

  /// The routing behind the node callbacks, for the view that owns this
  /// pointer.
  @internal
  NodePointerRouter get internalRouter => _router;

  /// Whether moving the pointer hovers what is under it. A finger does not.
  @internal
  bool internalHovers = true;

  /// Whether pointing tells the nodes the pointer moved. Off while a view
  /// aims at where a press or a release happened.
  @internal
  bool internalMoves = true;

  /// The id node callbacks see, or null for [pointerId].
  @internal
  int? internalEventId;

  /// Whether the last move or press reached a node callback.
  @internal
  bool internalHeard = false;

  /// What a pointer tap on [node] calls when the node has no tap callback.
  @internal
  static ScenePointerCallback? semanticsTapOf(Node node) {
    for (final component in node.getComponents<SemanticsComponent>()) {
      if (!component.enabled) continue;
      final onTap = component.onTap ?? component.properties?.onTap;
      if (onTap != null) return (_) => onTap();
    }
    return null;
  }

  /// Notifies when [hoveredWidget] changes.
  final ChangeNotifier hoverChanged = _HoverNotifier();

  /// The latest raycast hit (from the occlusion set), or null when the ray
  /// misses everything in range.
  SceneRaycastHit? get hit {
    if (_hitIsStale) _hit = _cast();
    return _hit;
  }

  /// The widget component the pointer is over (nearest hit, interaction
  /// mask passed), or null. While pressed this stays the captured surface.
  WidgetComponent? get hoveredWidget => _captured ?? _hovered;

  /// Whether a press is in progress.
  bool get isPressed => _captured != null || _router.isPressed;

  /// UV-space distance traveled between the last press and now (or the
  /// release), for click-versus-drag discrimination.
  double get pressTravel => _pressTravel;

  /// Points along the ray leaving [camera] through [screenPosition] inside
  /// a view of [viewSize] logical pixels.
  void pointAt(
    Offset screenPosition, {
    required Camera camera,
    required Size viewSize,
  }) {
    final position = screenPosition.toVector2();
    _pointAlong(
      camera.screenPointToRay(position, viewSize.toSize2D()),
      position,
    );
  }

  /// Points along [ray] (world space; direction need not be normalized).
  void pointAlong(Ray ray) => _pointAlong(ray, null);

  SceneRaycastHit? _cast() {
    _hitIsStale = false;
    final ray = _ray;
    return ray == null
        ? null
        : scene.raycast(
            ray,
            maxDistance: maxDistance,
            layerMask: layerMask,
            where: where,
          );
  }

  // The event for the nodes. Masked surfaces still block, and hear nothing.
  ScenePointerEvent _nodeEvent(int buttons) {
    final found = hit;
    return ScenePointerEvent(
      position: _position,
      ray: _ray!,
      hit: found != null && (found.node.layers & interactionMask) != 0
          ? found
          : null,
      pointer: internalEventId ?? pointerId,
      buttons: buttons,
    );
  }

  void _pointAlong(Ray ray, Vector2? position) {
    _ray = ray;
    _position = position;
    internalHeard = false;
    if (_router.isPressed) {
      _hitIsStale = true;
      if (internalMoves && _router.wantsMoves) {
        internalHeard = true;
        _router.move(_nodeEvent(_buttons));
      }
      return;
    }
    final captured = _captured;
    if (captured != null) {
      // Captured: route to the pressed surface regardless of occluders.
      // When the ray leaves the surface entirely, hold the last UV so the
      // interaction stays stable at the edge.
      final node = captured.isAttached ? captured.node : null;
      if (node == null) {
        cancel();
        return;
      }
      final hit = raycastNode(
        node,
        ray,
        includeInvisible: true,
        layerMask: 0xFFFFFFFF,
      );
      if (hit?.uv != null) {
        _lastUv = Offset(hit!.uv!.x, hit.uv!.y);
      }
      final pressUv = _pressUv;
      if (pressUv != null) {
        _pressTravel = (_lastUv - pressUv).distance;
      }
      captured.controller.pointerMove(_lastUv, pointer: pointerId);
      _hit = hit;
      return;
    }

    final hit = _hit = _cast();
    WidgetComponent? hovered;
    if (hit != null && (hit.node.layers & interactionMask) != 0) {
      hovered = hit.node.getComponent<WidgetComponent>();
      if (hit.uv != null) {
        _lastUv = Offset(hit.uv!.x, hit.uv!.y);
      }
    }
    if (!identical(hovered, _hovered)) {
      _hovered = hovered;
      (hoverChanged as _HoverNotifier).fire();
    }
    if (internalHovers) {
      internalHeard = _router.hover(_nodeEvent(0), moved: internalMoves);
    }
  }

  /// Presses at the current pointer location. Forwards a pointer-down when
  /// the pointer is over a widget surface, and otherwise tells the nodes
  /// under it. [buttons] is the buttons held, as in
  /// [ScenePointerEvent.buttons].
  void press({int buttons = 1}) {
    if (isPressed) return;
    if (_hovered == null) {
      internalPressNodes(buttons);
    } else {
      internalPressWidget();
    }
  }

  int _buttons = 0;

  /// Presses the nodes under the pointer. Returns whether one holds the
  /// press.
  @internal
  bool internalPressNodes(int buttons) {
    if (isPressed || _ray == null) return false;
    _buttons = buttons;
    return internalHeard = _router.press(_nodeEvent(buttons));
  }

  /// Presses the widget surface under the pointer.
  @internal
  void internalPressWidget() {
    final target = _hovered;
    if (isPressed || target == null) return;
    _captured = target;
    _pressUv = _lastUv;
    _pressTravel = 0.0;
    target.controller.pointerDown(_lastUv, pointer: pointerId);
  }

  /// Releases the current press at the pointer's location.
  void release() => internalRelease()?.call();

  /// Releases, and returns the tap the release makes for the caller to send
  /// once it knows the press was no drag.
  @internal
  VoidCallback? internalRelease() {
    if (_router.isPressed) {
      _hitIsStale = true;
      return _router.release(_nodeEvent(0), hovers: internalHovers);
    }
    final captured = _captured;
    if (captured == null) return null;
    _captured = null;
    _pressUv = null;
    captured.controller.pointerUp(_lastUv, pointer: pointerId);
    return null;
  }

  /// Cancels the current press without completing it.
  void cancel() {
    _router.cancel();
    final captured = _captured;
    if (captured == null) return;
    _captured = null;
    _pressUv = null;
    captured.controller.pointerCancel(pointer: pointerId);
  }

  /// Scrolls at the pointer's location by [scrollDelta] logical pixels,
  /// driving scrollables in the hovered widget surface.
  void scroll(Offset scrollDelta) {
    final target = hoveredWidget;
    if (target == null) return;
    target.controller.pointerScroll(_lastUv, scrollDelta);
  }
}

class _HoverNotifier extends ChangeNotifier {
  void fire() => notifyListeners();
}
