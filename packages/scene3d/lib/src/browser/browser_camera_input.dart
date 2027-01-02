import 'dart:js_interop';

import 'package:scene3d/src/browser/browser_scene_view.dart';
import 'package:scene3d/src/browser/pointer_position.dart';
import 'package:scene3d/src/camera_controllers/camera_controller.dart';
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/input/key_usage.dart';
import 'package:scene3d/src/view/wheel_zoom.dart';
import 'package:vector_math/vector_math.dart' show Vector2;
import 'package:web/web.dart' as web;

/// Sends a [BrowserSceneView] canvas's pointer, wheel and key input to the
/// [CameraController] on the scene's primary camera node.
///
/// A drag turns the camera, a secondary drag or two fingers pan it, the
/// wheel or a pinch zooms, and keys reach a controller that moves on them
/// while the canvas has focus. Nothing happens while the view draws from a
/// camera of its own or the camera node carries no controller, so this can
/// stay attached as the scene changes. Call [dispose] with the view.
/// {@category Picking and input}
final class BrowserCameraInput {
  /// Starts sending [view]'s input to the scene's camera controller.
  BrowserCameraInput(
    this.view, {
    this.wheelZoom = WheelZoom.always,
    this.touchAction = 'none',
  }) {
    view.addFrameHook(_sync);
    final canvas = view.canvas;
    _listen<web.PointerEvent>(canvas, 'pointerdown', _onPointerDown);
    _listen<web.PointerEvent>(canvas, 'pointermove', _onPointerMove);
    _listen<web.PointerEvent>(canvas, 'pointerup', _onPointerEnd);
    _listen<web.PointerEvent>(canvas, 'pointercancel', _onPointerEnd);
    _listen<web.WheelEvent>(canvas, 'wheel', _onWheel, passive: false);
    if (touchAction != 'none') {
      _listen<web.TouchEvent>(canvas, 'touchstart', _onTouchStart);
      _listen<web.TouchEvent>(
        canvas,
        'touchmove',
        _onTouchMove,
        passive: false,
      );
    }
    _listen<web.KeyboardEvent>(canvas, 'keydown', (e) => _onKey(e, true));
    _listen<web.KeyboardEvent>(canvas, 'keyup', (e) => _onKey(e, false));
    _listen<web.Event>(canvas, 'blur', (_) => _controller?.releaseInput());
    _listen<web.Event>(canvas, 'contextmenu', (event) {
      // A secondary drag pans, so the menu would only get in the way.
      if (_controller != null) event.preventDefault();
    });
  }

  /// The view whose canvas is listened to.
  final BrowserSceneView view;

  /// When the wheel zooms. A trackpad pinch arrives as a wheel event with
  /// Control held, so [WheelZoom.withModifier] still zooms on one.
  WheelZoom wheelZoom;

  /// The canvas's CSS `touch-action` while a controller takes its input.
  ///
  /// `none` gives the controller every touch. `pan-y` leaves a vertical drag
  /// to the page, which then scrolls under a view it holds.
  final String touchAction;

  /// Called when [controller] changes. While there is one the canvas takes
  /// touches and focus ([touchAction] and a `tabindex`), which a framework
  /// that writes the canvas's attributes itself has to keep.
  void Function()? onControllerChanged;

  /// Whether input reaches the controller. Turning it off releases any
  /// held keys.
  bool get enabled => _enabled;
  bool _enabled = true;
  set enabled(bool value) {
    if (_enabled == value) return;
    _enabled = value;
    if (!value) _setController(null);
    view.requestFrame();
  }

  final List<(String, JSFunction)> _listeners = [];
  final Map<int, Vector2> _pointers = {};
  CameraController? _controller;
  int _pressedButton = 0;

  /// The controller input is reaching, or null.
  CameraController? get controller => _controller;

  /// Stops listening and releases any held keys.
  void dispose() {
    view.removeFrameHook(_sync);
    for (final (type, listener) in _listeners) {
      view.canvas.removeEventListener(type, listener);
    }
    _listeners.clear();
    _setController(null);
  }

  void _listen<E extends web.Event>(
    web.EventTarget target,
    String type,
    void Function(E event) handler, {
    bool passive = true,
  }) {
    final listener = ((web.Event event) => handler(event as E)).toJS;
    target.addEventListener(
      type,
      listener,
      web.AddEventListenerOptions(passive: passive),
    );
    _listeners.add((type, listener));
  }

  // Once a frame, since the scene's camera can change under the view.
  void _sync() {
    _setController(_enabled ? _find() : null);
    _controller?.viewportSize = view.viewSize;
  }

  CameraController? _find() {
    if (view.camera != null || view.cameraBuilder != null) return null;
    final primary = view.scene.camera;
    if (primary is! NodeCamera) return null;
    return primary.node.getComponent<CameraController>();
  }

  void _setController(CameraController? controller) {
    if (identical(controller, _controller)) return;
    _controller?.releaseInput();
    if (_pointers.isNotEmpty) _controller?.handleInteractionEnd();
    _pointers.clear();
    final hadOne = _controller != null;
    _controller = controller;
    onControllerChanged?.call();
    if ((controller != null) == hadOne) return;
    final canvas = view.canvas;
    if (controller != null) {
      // Without this the browser scrolls the page with the touches.
      canvas.style.touchAction = touchAction;
      // Only a focusable element gets key events.
      if (!canvas.hasAttribute('tabindex')) canvas.tabIndex = 0;
    } else {
      canvas.style.touchAction = '';
    }
  }

  Vector2 _positionOf(web.MouseEvent event) =>
      pointerPosition(view.canvas, event);

  void _onPointerDown(web.PointerEvent event) {
    final controller = _controller;
    if (controller == null) return;
    if (_pointers.isEmpty) {
      _pressedButton = event.button;
      controller.handleInteractionStart();
    }
    _pointers[event.pointerId] = _positionOf(event);
    view.canvas.setPointerCapture(event.pointerId);
    view.canvas.focus(web.FocusOptions(preventScroll: true));
  }

  void _onPointerMove(web.PointerEvent event) {
    final last = _pointers[event.pointerId];
    final controller = _controller;
    if (last == null || controller == null) return;
    final position = _positionOf(event);
    final delta = position - last;
    if (_pointers.length == 1) {
      if (_pressedButton == 2) {
        controller.handleSecondaryDragUpdate(delta);
      } else {
        controller.handleDragUpdate(delta);
      }
    } else {
      // The pinch is measured against the other finger, which stays put
      // for this event, and the centroid moves half as far as this one.
      final other = _pointers.entries
          .firstWhere((p) => p.key != event.pointerId)
          .value;
      final before = last.distanceTo(other);
      final scale = before == 0 ? 1.0 : position.distanceTo(other) / before;
      controller.handleScaleUpdate(scale, delta * 0.5);
    }
    _pointers[event.pointerId] = position;
    view.requestFrame();
  }

  void _onPointerEnd(web.PointerEvent event) {
    if (_pointers.remove(event.pointerId) == null) return;
    if (_pointers.isEmpty) _controller?.handleInteractionEnd();
  }

  // Where a one-finger touch began, while the first movement has yet to say
  // whether the page or the scene takes the gesture.
  (double, double)? _undecidedTouch;
  bool _holdsTouch = false;

  void _onTouchStart(web.TouchEvent event) {
    final touch = event.touches.item(0);
    _holdsTouch = event.touches.length > 1;
    _undecidedTouch = _holdsTouch || touch == null
        ? null
        : (touch.clientX.toDouble(), touch.clientY.toDouble());
  }

  // Safari goes back to scrolling in the middle of a gesture `touch-action`
  // gave to the page's script, unless the events are claimed.
  void _onTouchMove(web.TouchEvent event) {
    if (_controller == null) return;
    final start = _undecidedTouch;
    final touch = event.touches.item(0);
    if (start != null && touch != null) {
      final dx = (touch.clientX - start.$1).abs();
      final dy = (touch.clientY - start.$2).abs();
      if (dx == 0 && dy == 0) return;
      _undecidedTouch = null;
      _holdsTouch = switch (touchAction) {
        'pan-y' => dx >= dy,
        'pan-x' => dy >= dx,
        _ => false,
      };
    }
    if (_holdsTouch && event.cancelable) event.preventDefault();
  }

  void _onWheel(web.WheelEvent event) {
    final controller = _controller;
    if (controller == null) return;
    final zooms = switch (wheelZoom) {
      WheelZoom.always => true,
      WheelZoom.withModifier => event.ctrlKey || event.metaKey,
      WheelZoom.never => false,
    };
    if (!zooms) return;
    // The page must not scroll while the wheel zooms the scene.
    event.preventDefault();
    final pixels = event.deltaMode == web.WheelEvent.DOM_DELTA_LINE
        ? event.deltaY * 40
        : event.deltaY;
    controller.handleScroll(pixels);
    view.requestFrame();
  }

  void _onKey(web.KeyboardEvent event, bool isDown) {
    final controller = _controller;
    if (controller == null) return;
    final usage = KeyUsage.fromCode(event.code);
    if (usage == null) return;
    if (controller.handleKeyEvent(usage, isDown: isDown)) {
      event.preventDefault();
      view.requestFrame();
    }
  }
}
