import 'dart:js_interop';

import 'package:scene3d/src/browser/browser_scene_view.dart';
import 'package:scene3d/src/browser/pointer_position.dart';
import 'package:scene3d/src/input/node_pointer_router.dart';
import 'package:scene3d/src/input/pointer_callbacks.dart';
import 'package:scene3d/src/node.dart';
import 'package:vector_math/vector_math.dart' show Vector2;
import 'package:web/web.dart' as web;

/// Sends a [BrowserSceneView] canvas's pointer to the
/// [Node.pointerCallbacks] of what it touches, and shows their cursor.
///
/// It casts no ray while the scene holds no callbacks, so it can stay
/// attached as the scene changes. Call [dispose] with the view.
/// {@category Picking and input}
final class BrowserNodePointer {
  /// Starts sending [view]'s pointer to the scene's nodes.
  BrowserNodePointer(this.view) {
    _listen('pointerdown', _onDown);
    _listen('pointermove', _onMove);
    _listen('pointerup', _onUp);
    _listen('pointercancel', _onCancel);
    _listen('pointerleave', (event) {
      if (_presses.isEmpty && _hover.exit()) _heard();
    });
    // A page can scroll with a touch on the canvas, which would take a claimed
    // drag away. The press is heard of first, and only the touch can stop it.
    final onTouch = ((web.Event event) {
      if (event.cancelable && _presses.values.any((press) => press.claimed)) {
        event.preventDefault();
      }
    }).toJS;
    for (final type in const ['touchstart', 'touchmove']) {
      view.canvas.addEventListener(
        type,
        onTouch,
        web.AddEventListenerOptions(capture: true, passive: false),
      );
      _listeners.add((type, onTouch));
    }
  }

  /// The view whose canvas is listened to.
  final BrowserSceneView view;

  // A press that moved farther than this many pixels is a drag. A finger is
  // never as still as a mouse.
  static const double _mouseSlop = 5;
  static const double _touchSlop = 10;

  final List<(String, JSFunction)> _listeners = [];
  final NodePointerRouter _hover = NodePointerRouter();
  final Map<int, _Press> _presses = {};
  String? _shownCursor;

  /// Stops listening and drops any held press.
  void dispose() {
    for (final (type, listener) in _listeners) {
      view.canvas.removeEventListener(
        type,
        listener,
        web.EventListenerOptions(capture: true),
      );
    }
    _listeners.clear();
    for (final press in _presses.values) {
      press.router.cancel();
    }
    _presses.clear();
    if (_shownCursor != null) view.canvas.style.cursor = '';
  }

  void _listen(String type, void Function(web.PointerEvent event) handler) {
    final listener = ((web.Event event) {
      handler(event as web.PointerEvent);
    }).toJS;
    // Ahead of the camera's listeners, so a claimed press never reaches them.
    view.canvas.addEventListener(
      type,
      listener,
      web.AddEventListenerOptions(capture: true),
    );
    _listeners.add((type, listener));
  }

  // An on-demand view draws what the callbacks changed.
  void _heard() {
    _showCursor();
    view.requestFrame();
  }

  // Compared with the element, since a framework that writes the canvas's
  // attributes drops what was set by hand.
  void _showCursor() {
    final cursor = _hover.cursor?.toString();
    if (cursor == null && _shownCursor == null) return;
    _shownCursor = cursor;
    final style = view.canvas.style;
    if (style.cursor != (cursor ?? '')) style.cursor = cursor ?? '';
  }

  ScenePointerEvent _eventFor(web.PointerEvent event, Vector2 position) {
    final ray = view.activeCamera.screenPointToRay(position, view.viewSize);
    return ScenePointerEvent(
      position: position,
      ray: ray,
      hit: view.scene.raycast(ray),
      pointer: event.pointerId,
      buttons: event.buttons,
    );
  }

  void _onDown(web.PointerEvent event) {
    if (view.scene.renderScene.pointerNodeCount == 0) return;
    // A second finger makes a gesture of the first one's press.
    for (final press in _presses.values) {
      press.moved = true;
    }
    final position = pointerPosition(view.canvas, event);
    final touch = event.pointerType == 'touch';
    final router = touch ? NodePointerRouter() : _hover;
    final down = _eventFor(event, position);
    if (!router.press(down)) return;
    final gesture = _presses.isNotEmpty;
    _presses[event.pointerId] = _Press(
      router,
      position,
      touch: touch,
      claimed: down.isClaimed,
    )..moved = gesture;
    view.canvas.setPointerCapture(event.pointerId);
    if (down.isClaimed) event.stopImmediatePropagation();
    _heard();
  }

  void _onMove(web.PointerEvent event) {
    final press = _presses[event.pointerId];
    if (press == null) {
      if (event.pointerType == 'touch' || event.buttons != 0) return;
      // Still looked at once the last callback has gone, to leave the nodes.
      if (view.scene.renderScene.hoverNodeCount == 0 && _shownCursor == null) {
        return;
      }
      final position = pointerPosition(view.canvas, event);
      final heard = _hover.hover(_eventFor(event, position));
      heard ? _heard() : _showCursor();
      return;
    }
    final position = pointerPosition(view.canvas, event);
    if (position.distanceTo(press.start) > press.slop) press.moved = true;
    if (!press.router.wantsMoves) return;
    press.router.move(_eventFor(event, position));
    _heard();
  }

  void _onUp(web.PointerEvent event) {
    final press = _presses.remove(event.pointerId);
    if (press == null) return;
    final position = pointerPosition(view.canvas, event);
    final tap = press.router.release(
      _eventFor(event, position),
      hovers: !press.touch,
    );
    if (!press.moved) tap?.call();
    _heard();
  }

  void _onCancel(web.PointerEvent event) {
    final press = _presses.remove(event.pointerId);
    if (press == null) return;
    press.router.cancel();
    _heard();
  }
}

class _Press {
  _Press(this.router, this.start, {required this.touch, required this.claimed});

  final NodePointerRouter router;
  final Vector2 start;
  final bool touch;
  final bool claimed;
  bool moved = false;

  double get slop =>
      touch ? BrowserNodePointer._touchSlop : BrowserNodePointer._mouseSlop;
}
