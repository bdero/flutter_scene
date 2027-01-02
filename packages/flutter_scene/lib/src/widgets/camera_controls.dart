import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart' show HardwareKeyboard;
import 'package:flutter/widgets.dart';
import 'package:scene3d/src/camera_controllers/camera_controller.dart';
import 'package:scene_core/src/base/geometry.dart' show Size2D;
import 'package:vector_math/vector_math.dart' show Vector2;

import 'package:flutter_scene/src/flutter/camera_controller_keys.dart';

/// When the mouse wheel zooms a view under [CameraControls].
/// {@category Widgets}
enum WheelZoom {
  /// Every wheel notch zooms, and nothing behind the view scrolls.
  always,

  /// The wheel zooms only while Control or Command is held. Without the key
  /// the wheel is left to an enclosing scrollable, so the page keeps
  /// scrolling under the pointer.
  withModifier,

  /// The wheel never zooms.
  never,
}

/// Feeds pointer, scroll, and keyboard input to a [CameraController].
///
/// Wrap the widget showing the scene (typically a `SceneView`). Drag rotates
/// or looks, a two-finger gesture pinches to dolly and moves to pan, the scroll
/// wheel dollies, and while focused the keyboard drives movement. The
/// controller must be attached to a scene node (with a `CameraComponent`) so it
/// can drive that node; this widget only forwards input to it.
///
/// A wheel event that zooms is claimed from the enclosing scrollables, so one
/// notch never both zooms the view and scrolls the page. Inside a scrolling
/// page, set [yieldToScrollable] so a drag along the page's axis scrolls it,
/// and [wheelZoom] to [WheelZoom.withModifier] so the wheel does too.
///
/// This is one input adapter, not the only way to drive a controller: the
/// controller's own intent methods (`orbitBy`, `dollyBy`, `look`, ...) can be
/// called from any source, so an application with its own input handling can
/// skip this widget.
/// {@category Widgets}
class CameraControls extends StatefulWidget {
  /// Wraps [child], routing its input to [controller].
  const CameraControls({
    super.key,
    required this.controller,
    this.enabled = true,
    this.autofocus = true,
    this.focusNode,
    this.wheelZoom = WheelZoom.always,
    this.yieldToScrollable = false,
    required this.child,
  });

  /// The controller to drive. Attach the same instance to a scene node.
  final CameraController controller;

  /// Whether input is forwarded. When false the child still shows but input is
  /// ignored (and held keys are released).
  final bool enabled;

  /// Whether to take keyboard focus on mount so keys work without a click.
  final bool autofocus;

  /// The focus node keys arrive through, or null for one the widget owns.
  final FocusNode? focusNode;

  /// When the mouse wheel zooms. Defaults to [WheelZoom.always].
  final WheelZoom wheelZoom;

  /// Whether a drag along the axis of the nearest enclosing [Scrollable] is
  /// left to it.
  ///
  /// The first movement past the touch slop decides. Along the scroll axis
  /// the whole gesture goes to the scrollable, and anything else goes to the
  /// controller until release. A second finger always goes to the controller.
  /// A scrollable that cannot scroll, or that ignores the pointer's device
  /// kind (a mouse, by default), is not yielded to, and with no enclosing
  /// scrollable every drag goes to the controller. Defaults to false, where
  /// the drag competes with the scrollable on distance alone.
  final bool yieldToScrollable;

  /// The widget showing the scene.
  final Widget child;

  @override
  State<CameraControls> createState() => _CameraControlsState();
}

class _CameraControlsState extends State<CameraControls> {
  double _lastScale = 1.0;
  int _pointers = 0;

  CameraController get _controller => widget.controller;

  void _onScaleStart(ScaleStartDetails details) => _lastScale = 1.0;

  static Vector2 _vector(Offset offset) => Vector2(offset.dx, offset.dy);

  void _onScaleUpdate(ScaleUpdateDetails details) {
    if (!widget.enabled) return;
    if (details.pointerCount <= 1) {
      _controller.handleDragUpdate(_vector(details.focalPointDelta));
      return;
    }
    final scaleFactor = _lastScale == 0.0 ? 1.0 : details.scale / _lastScale;
    _lastScale = details.scale;
    _controller.handleScaleUpdate(
      scaleFactor,
      _vector(details.focalPointDelta),
    );
  }

  void _onPointerAdded(PointerEvent event) {
    _pointers++;
    if (_pointers == 1 && widget.enabled) _controller.handleInteractionStart();
  }

  void _onPointerRemoved(PointerEvent event) {
    if (_pointers == 0) return;
    _pointers--;
    if (_pointers == 0) _controller.handleInteractionEnd();
  }

  bool get _wheelZooms => switch (widget.wheelZoom) {
    WheelZoom.always => true,
    WheelZoom.never => false,
    WheelZoom.withModifier =>
      HardwareKeyboard.instance.isControlPressed ||
          HardwareKeyboard.instance.isMetaPressed,
  };

  // TODO(camera): Zoom on a trackpad two-finger scroll under
  // [WheelZoom.always]. Desktop platforms report it as a pan gesture, not a
  // wheel event, so it reaches the scale recognizer as a pan. Read the pan of
  // a gesture with no scale change as scroll here.
  void _onPointerSignal(PointerSignalEvent event) {
    if (!widget.enabled) return;
    if (event is PointerScaleEvent) {
      if (widget.wheelZoom == WheelZoom.never) return;
      GestureBinding.instance.pointerSignalResolver.register(
        event,
        (event) => _controller.handleScaleUpdate(
          (event as PointerScaleEvent).scale,
          Vector2.zero(),
        ),
      );
      return;
    }
    if (event is! PointerScrollEvent || !_wheelZooms) return;
    // The resolver hands the event to one claimant, the innermost, so the
    // scrollables around this view do not scroll on a notch that zooms.
    GestureBinding.instance.pointerSignalResolver.register(
      event,
      (event) => _controller.handleScroll(
        (event as PointerScrollEvent).scrollDelta.dy,
      ),
    );
  }

  KeyEventResult _onKeyEvent(FocusNode node, KeyEvent event) {
    if (!widget.enabled) return KeyEventResult.ignored;
    return _controller.handleKeyEvent(event)
        ? KeyEventResult.handled
        : KeyEventResult.ignored;
  }

  void _onFocusChange(bool hasFocus) {
    if (!hasFocus) _controller.releaseInput();
  }

  // The axis a drag from a [kind] pointer leaves to the enclosing scrollable,
  // or null when no scrollable would take it.
  Axis? _yieldAxis(PointerDeviceKind kind) {
    final scrollable = context.findAncestorStateOfType<ScrollableState>();
    if (scrollable == null) return null;
    final position = scrollable.position;
    if (!position.hasContentDimensions ||
        !position.physics.shouldAcceptUserOffset(position)) {
      return null;
    }
    final behavior =
        scrollable.widget.scrollBehavior ??
        ScrollConfiguration.of(scrollable.context);
    if (!behavior.dragDevices.contains(kind)) return null;
    return axisDirectionToAxis(scrollable.axisDirection);
  }

  @override
  void didUpdateWidget(CameraControls oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.controller, oldWidget.controller) || _pointers == 0) {
      return;
    }
    oldWidget.controller.handleInteractionEnd();
    if (widget.enabled) widget.controller.handleInteractionStart();
  }

  @override
  void dispose() {
    if (_pointers > 0) _controller.handleInteractionEnd();
    // Pointers still down keep reporting to the removed listener.
    _pointers = 0;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Focus(
      autofocus: widget.autofocus,
      focusNode: widget.focusNode,
      onKeyEvent: _onKeyEvent,
      onFocusChange: _onFocusChange,
      child: Listener(
        behavior: HitTestBehavior.translucent,
        onPointerSignal: _onPointerSignal,
        onPointerDown: _onPointerAdded,
        onPointerUp: _onPointerRemoved,
        onPointerCancel: _onPointerRemoved,
        onPointerPanZoomStart: _onPointerAdded,
        onPointerPanZoomEnd: _onPointerRemoved,
        child: LayoutBuilder(
          builder: (context, constraints) {
            if (constraints.biggest.isFinite) {
              _controller.viewportSize = Size2D(
                constraints.biggest.width,
                constraints.biggest.height,
              );
            }
            return RawGestureDetector(
              behavior: HitTestBehavior.translucent,
              gestures: <Type, GestureRecognizerFactory>{
                if (widget.yieldToScrollable)
                  _YieldingScaleGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        _YieldingScaleGestureRecognizer
                      >(
                        () => _YieldingScaleGestureRecognizer(),
                        (recognizer) => recognizer
                          ..yieldAxisFor = _yieldAxis
                          ..onStart = _onScaleStart
                          ..onUpdate = _onScaleUpdate,
                      )
                else
                  ScaleGestureRecognizer:
                      GestureRecognizerFactoryWithHandlers<
                        ScaleGestureRecognizer
                      >(
                        () => ScaleGestureRecognizer(),
                        (recognizer) => recognizer
                          ..onStart = _onScaleStart
                          ..onUpdate = _onScaleUpdate,
                      ),
              },
              // TODO(camera): right-button drag pan (handleSecondaryDragUpdate)
              // once it can coexist with the scale recognizer without an arena
              // conflict.
              child: widget.child,
            );
          },
        ),
      ),
    );
  }
}

/// A scale recognizer that settles its arena on the first movement past the
/// touch slop, in place of the wider pan slop.
///
/// A one-pointer drag along the axis [yieldAxisFor] returns is rejected,
/// which leaves it to the scrollable on that axis. Any other drag, a second
/// pointer, and a trackpad pinch are accepted at once, before a scrollable
/// across the drag can claim them.
class _YieldingScaleGestureRecognizer extends ScaleGestureRecognizer {
  /// The axis to leave to a scrollable for a gesture from the given device
  /// kind, or null to yield nothing. Read when a gesture's first pointer
  /// arrives.
  Axis? Function(PointerDeviceKind kind)? yieldAxisFor;

  // Where each tracked pointer went down. A trackpad gesture reports its pan
  // from zero.
  final Map<int, Offset> _origins = {};
  Axis? _yieldAxis;
  bool _decided = false;

  void _track(int pointer, Offset origin, PointerDeviceKind kind) {
    if (_origins.isEmpty) {
      _decided = false;
      _yieldAxis = yieldAxisFor?.call(kind);
    }
    _origins[pointer] = origin;
  }

  @override
  void addAllowedPointer(PointerDownEvent event) {
    _track(event.pointer, event.position, event.kind);
    super.addAllowedPointer(event);
  }

  @override
  void addAllowedPointerPanZoom(PointerPanZoomStartEvent event) {
    _track(event.pointer, Offset.zero, event.kind);
    super.addAllowedPointerPanZoom(event);
  }

  bool _isAlongYieldAxis(Offset offset) => switch (_yieldAxis) {
    null => false,
    Axis.vertical => offset.dy.abs() > offset.dx.abs(),
    Axis.horizontal => offset.dx.abs() > offset.dy.abs(),
  };

  // Whether [event] settles the gesture as this recognizer's (true), as the
  // scrollable's (false), or not yet (null).
  bool? _judge(PointerEvent event) {
    if (_origins.length > 1) return true;
    final slop = computeHitSlop(event.kind, gestureSettings);
    if (event is PointerMoveEvent) {
      final offset = event.position - _origins[event.pointer]!;
      if (offset.distance <= slop) return null;
      return !_isAlongYieldAxis(offset);
    }
    if (event is PointerPanZoomUpdateEvent) {
      if ((event.scale - 1.0).abs() > 0.05) return true;
      if (event.pan.distance <= slop) return null;
      return !_isAlongYieldAxis(event.pan);
    }
    return null;
  }

  @override
  void handleEvent(PointerEvent event) {
    if (!_decided && _origins.containsKey(event.pointer)) {
      final mine = _judge(event);
      if (mine == false) {
        _decided = true;
        resolve(GestureDisposition.rejected);
        return;
      }
      if (mine == true) {
        _decided = true;
        super.handleEvent(event);
        resolve(GestureDisposition.accepted);
        return;
      }
    }
    super.handleEvent(event);
  }

  @override
  void rejectGesture(int pointer) {
    _origins.remove(pointer);
    super.rejectGesture(pointer);
  }

  @override
  void didStopTrackingLastPointer(int pointer) {
    _origins.clear();
    super.didStopTrackingLastPointer(pointer);
  }
}
