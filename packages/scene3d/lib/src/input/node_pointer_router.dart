import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/node.dart';

/// Carries one pointer's events to the [Node.pointerCallbacks] under it.
///
/// A host casts the rays and says what the pointer did. The router works out
/// which nodes hear of it. It is shared by every front end, so a scene
/// behaves the same in each.
class NodePointerRouter {
  /// Makes a router. [fallbackTapOf] gives the tap handler of a node that
  /// has no `onTap` of its own.
  NodePointerRouter({this.fallbackTapOf});

  final ScenePointerCallback? Function(Node node)? fallbackTapOf;

  // The nodes told they are hovered, innermost first.
  List<Node> _hovered = const [];
  // From the pressed surface up to the root, while a press is held.
  List<Node>? _pressed;
  bool _claimed = false;
  bool _primary = false;

  /// The cursor of the innermost hovered node that has one.
  Object? get cursor => _cursor;
  Object? _cursor;

  /// Whether a press is held by a node.
  bool get isPressed => _pressed != null;

  /// Whether a held press was taken with [ScenePointerEvent.claim].
  bool get isClaimed => _claimed;

  /// Whether anything hears the pointer move during the held press, so a
  /// host can skip the ray when nothing does.
  bool get wantsMoves =>
      _pressed?.any((n) => n.pointerCallbacks?.onPointerMove != null) ?? false;

  /// Whether a tap would reach something if the held press ended in place.
  bool get canTap =>
      _primary &&
      !_claimed &&
      (_pressed?.any((n) => tapHandlerOf(n) != null) ?? false);

  /// What a tap on [node] calls, its own `onTap` first.
  ScenePointerCallback? tapHandlerOf(Node node) =>
      node.pointerCallbacks?.onTap ?? fallbackTapOf?.call(node);

  /// Moves the pointer with nothing pressed. Returns whether a node heard.
  ///
  /// Not [moved], it only settles which nodes are hovered.
  bool hover(ScenePointerEvent event, {bool moved = true}) {
    final chain = _chainOf(event.hit?.node);
    final changed = _setHovered(chain);
    if (!moved) return changed;
    return _bubble(chain, event, (c) => c.onPointerMove) || changed;
  }

  /// Takes the pointer off the view. Returns whether a node heard.
  bool exit() => _setHovered(const []);

  /// Presses at [event]. Returns whether a node holds the press, which then
  /// gets [move] until [release] or [cancel].
  bool press(ScenePointerEvent event) {
    final chain = _chainOf(event.hit?.node);
    if (!chain.any(_handlesPress)) return false;
    _pressed = chain;
    _primary = event.buttons & 1 != 0;
    _claimed = false;
    _bubble(chain, event, (c) => c.onPointerDown);
    _claimed = event.isClaimed;
    return true;
  }

  bool _handlesPress(Node node) {
    final callbacks = node.pointerCallbacks;
    return callbacks?.onPointerDown != null ||
        callbacks?.onPointerMove != null ||
        callbacks?.onPointerUp != null ||
        callbacks?.onPointerCancel != null ||
        tapHandlerOf(node) != null;
  }

  /// Moves a held press.
  void move(ScenePointerEvent event) {
    final pressed = _pressed;
    if (pressed != null) _bubble(pressed, event, (c) => c.onPointerMove);
  }

  /// Ends a held press at [event]. Returns the tap it makes if the host finds
  /// it was not a drag, or null when it can make none.
  ///
  /// With [hovers], the nodes now under the pointer become the hovered ones.
  void Function()? release(ScenePointerEvent event, {required bool hovers}) {
    final pressed = _pressed;
    if (pressed == null) return null;
    final canTap = this.canTap;
    _pressed = null;
    _claimed = false;
    final under = _chainOf(event.hit?.node);
    _bubble(pressed, event, (c) => c.onPointerUp);
    if (hovers) _setHovered(under);
    if (!canTap) return null;
    // A tap belongs to the nearest node that holds both ends of the press.
    final start = pressed.indexWhere(under.contains);
    if (start < 0) return null;
    final chain = pressed.sublist(start);
    return () => tap(
      chain,
      ScenePointerEvent(
        position: event.position,
        ray: event.ray,
        hit: event.hit,
        pointer: event.pointer,
        buttons: event.buttons,
      ),
    );
  }

  /// Drops a held press with no release.
  void cancel() {
    final pressed = _pressed;
    if (pressed == null) return;
    _pressed = null;
    _claimed = false;
    for (final node in pressed) {
      if (node.internalRenderScene == null) continue;
      node.pointerCallbacks?.onPointerCancel?.call();
    }
  }

  /// Sends a tap along [chain], innermost first. Returns whether a node heard.
  bool tap(List<Node> chain, ScenePointerEvent event) {
    var heard = false;
    for (final node in chain) {
      if (node.internalRenderScene == null) continue;
      final handler = tapHandlerOf(node);
      if (handler == null) continue;
      heard = true;
      handler(event);
      if (event.isPropagationStopped) break;
    }
    return heard;
  }

  /// Sends a tap to [node] as if it had been tapped, for a host's keyboard or
  /// assistive technology.
  bool activate(Node node, ScenePointerEvent event) =>
      tap(_chainOf(node), event);

  /// Whether a tap on [node] would reach it or a node above it.
  bool isTappable(Node node) {
    for (Node? n = node; n != null; n = n.parent) {
      if (tapHandlerOf(n) != null) return true;
    }
    return false;
  }

  bool _bubble(
    List<Node> chain,
    ScenePointerEvent event,
    ScenePointerCallback? Function(ScenePointerCallbacks callbacks) pick,
  ) {
    var heard = false;
    for (final node in chain) {
      // A callback can take nodes out of the scene, and a node that has left
      // has no one to tell.
      if (node.internalRenderScene == null) continue;
      final callbacks = node.pointerCallbacks;
      if (callbacks == null) continue;
      final callback = pick(callbacks);
      if (callback == null) continue;
      heard = true;
      callback(event);
      if (event.isPropagationStopped) break;
    }
    return heard;
  }

  bool _setHovered(List<Node> chain) {
    Object? cursor;
    final next = <Node>[];
    for (final node in chain) {
      final callbacks = node.pointerCallbacks;
      if (callbacks == null) continue;
      cursor ??= callbacks.cursor;
      if (callbacks.onHover != null) next.add(node);
    }
    final cursorChanged = cursor != _cursor;
    _cursor = cursor;
    final last = _hovered;
    _hovered = next;
    var heard = false;
    for (final node in last) {
      if (next.contains(node) || node.internalRenderScene == null) continue;
      heard = true;
      node.pointerCallbacks?.onHover?.call(false);
    }
    // Entered from the outside in, as they were left from the inside out.
    for (final node in next.reversed) {
      if (last.contains(node) || node.internalRenderScene == null) continue;
      heard = true;
      node.pointerCallbacks?.onHover?.call(true);
    }
    return heard || cursorChanged;
  }

  static List<Node> _chainOf(Node? node) => [
    for (Node? n = node; n != null; n = n.parent) n,
  ];
}
