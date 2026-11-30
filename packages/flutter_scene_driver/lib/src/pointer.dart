import 'dart:async';

import 'package:flutter/gestures.dart';

import 'frames.dart';

/// Synthesizes mouse and trackpad input and dispatches it where the engine's
/// pointer packets land, so hit testing, hover, gesture arenas, and drag
/// thresholds see what a person's hand would produce.
///
/// Positions are logical pixels in the target view. The injector owns its own
/// device ids, so it never disturbs the state of the real mouse.
class PointerInjector {
  /// Creates an injector using [mouseDevice] and [trackpadDevice] as its
  /// device ids.
  PointerInjector({
    this.mouseDevice = 0x5d00,
    this.trackpadDevice = 0x5d01,
    this.timing = const DriverTiming(),
  });

  /// How the injector waits between events.
  final DriverTiming timing;

  /// The device id of the synthesized mouse.
  final int mouseDevice;

  /// The device id of the synthesized trackpad.
  final int trackpadDevice;

  // Engine pointer ids count up from zero; start well clear of them.
  int _nextPointer = 1 << 24;
  int? _activePointer;
  int _buttons = 0;

  int? _viewId;
  Offset _position = Offset.zero;

  final Stopwatch _clock = Stopwatch()..start();

  /// The view the synthesized mouse is currently in, or null before first
  /// use.
  int? get viewId => _viewId;

  /// The synthesized mouse's last position, in logical pixels.
  Offset get position => _position;

  Duration get _now => _clock.elapsed;

  void _dispatch(PointerEvent event) =>
      GestureBinding.instance.handlePointerEvent(event);

  // A mouse is added to a view before it moves there, and removed when it
  // leaves for another, as the engine reports a real one.
  void _enter(int viewId, Offset position) {
    if (_viewId == viewId) return;
    final previous = _viewId;
    if (previous != null) {
      _dispatch(
        PointerRemovedEvent(
          viewId: previous,
          timeStamp: _now,
          kind: PointerDeviceKind.mouse,
          device: mouseDevice,
          position: _position,
        ),
      );
    }
    _viewId = viewId;
    _position = position;
    _dispatch(
      PointerAddedEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: PointerDeviceKind.mouse,
        device: mouseDevice,
        position: position,
      ),
    );
  }

  void _moveTo(Offset to) {
    final delta = to - _position;
    _position = to;
    final pointer = _activePointer;
    if (pointer == null) {
      _dispatch(
        PointerHoverEvent(
          viewId: _viewId!,
          timeStamp: _now,
          kind: PointerDeviceKind.mouse,
          device: mouseDevice,
          position: to,
          delta: delta,
        ),
      );
    } else {
      _dispatch(
        PointerMoveEvent(
          viewId: _viewId!,
          timeStamp: _now,
          pointer: pointer,
          kind: PointerDeviceKind.mouse,
          device: mouseDevice,
          position: to,
          delta: delta,
          buttons: _buttons,
        ),
      );
    }
  }

  /// Moves the mouse to [to] in [viewId] over [steps] moves spread across
  /// [duration], carrying any held buttons (a drag) or none (a hover).
  Future<void> moveTo(
    int viewId,
    Offset to, {
    int steps = 1,
    Duration duration = Duration.zero,
  }) async {
    if (_viewId != viewId && _activePointer != null) {
      throw StateError('Cannot move a held button into another view');
    }
    _enter(viewId, _viewId == viewId ? _position : to);
    final from = _position;
    final count = steps < 1 ? 1 : steps;
    for (var i = 1; i <= count; i++) {
      _moveTo(Offset.lerp(from, to, i / count)!);
      if (duration > Duration.zero) {
        await timing.delay(duration ~/ count);
      }
    }
  }

  /// Presses [buttons] at the current position.
  void down(int buttons) {
    if (_activePointer != null) {
      throw StateError('A button is already held');
    }
    final viewId = _viewId;
    if (viewId == null) throw StateError('Move the pointer into a view first');
    final pointer = _activePointer = _nextPointer++;
    _buttons = buttons;
    _dispatch(
      PointerDownEvent(
        viewId: viewId,
        timeStamp: _now,
        pointer: pointer,
        kind: PointerDeviceKind.mouse,
        device: mouseDevice,
        position: _position,
        buttons: buttons,
      ),
    );
  }

  /// Releases the held buttons.
  void up() {
    final pointer = _activePointer;
    if (pointer == null) return;
    _activePointer = null;
    _buttons = 0;
    _dispatch(
      PointerUpEvent(
        viewId: _viewId!,
        timeStamp: _now,
        pointer: pointer,
        kind: PointerDeviceKind.mouse,
        device: mouseDevice,
        position: _position,
      ),
    );
  }

  /// Clicks [count] times at [position] in [viewId], holding each press for
  /// [hold] (long enough for a tap, short of a long press by default).
  Future<void> click(
    int viewId,
    Offset position, {
    int buttons = kPrimaryButton,
    int count = 1,
    Duration hold = const Duration(milliseconds: 60),
    Duration gap = const Duration(milliseconds: 80),
  }) async {
    await moveTo(viewId, position);
    await timing.frame();
    for (var i = 0; i < count; i++) {
      if (i > 0) await timing.delay(gap);
      down(buttons);
      await timing.delay(hold);
      up();
    }
    await timing.frame();
  }

  /// Presses at [from], moves to [to] over [steps] moves across [duration],
  /// and releases, as a hand drags.
  Future<void> drag(
    int viewId,
    Offset from,
    Offset to, {
    int buttons = kPrimaryButton,
    int steps = 20,
    Duration duration = const Duration(milliseconds: 300),
  }) async {
    await moveTo(viewId, from);
    await timing.frame();
    down(buttons);
    await timing.delay(const Duration(milliseconds: 30));
    final count = steps < 1 ? 1 : steps;
    final start = _position;
    for (var i = 1; i <= count; i++) {
      _moveTo(Offset.lerp(start, to, i / count)!);
      await timing.delay(duration ~/ count);
      if (i % 4 == 0) await timing.frame();
    }
    up();
    await timing.frame();
  }

  /// Sends one mouse wheel event of [delta] logical pixels at [position].
  Future<void> scroll(int viewId, Offset position, Offset delta) async {
    await moveTo(viewId, position);
    _dispatch(
      PointerScrollEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: PointerDeviceKind.mouse,
        device: mouseDevice,
        position: position,
        scrollDelta: delta,
      ),
    );
    await timing.frame();
  }

  /// Sends a trackpad gesture at [position] ending at [pan], [scale], and
  /// [rotation] (radians), spread over [steps] updates across [duration].
  Future<void> panZoom(
    int viewId,
    Offset position, {
    Offset pan = Offset.zero,
    double scale = 1.0,
    double rotation = 0.0,
    int steps = 12,
    Duration duration = const Duration(milliseconds: 250),
  }) async {
    await moveTo(viewId, position);
    final pointer = _nextPointer++;
    _dispatch(
      PointerPanZoomStartEvent(
        viewId: viewId,
        timeStamp: _now,
        pointer: pointer,
        device: trackpadDevice,
        position: position,
      ),
    );
    final count = steps < 1 ? 1 : steps;
    var previousPan = Offset.zero;
    for (var i = 1; i <= count; i++) {
      final t = i / count;
      final currentPan = pan * t;
      _dispatch(
        PointerPanZoomUpdateEvent(
          viewId: viewId,
          timeStamp: _now,
          pointer: pointer,
          device: trackpadDevice,
          position: position,
          pan: currentPan,
          panDelta: currentPan - previousPan,
          scale: 1.0 + (scale - 1.0) * t,
          rotation: rotation * t,
        ),
      );
      previousPan = currentPan;
      await timing.delay(duration ~/ count);
      if (i % 4 == 0) await timing.frame();
    }
    _dispatch(
      PointerPanZoomEndEvent(
        viewId: viewId,
        timeStamp: _now,
        pointer: pointer,
        device: trackpadDevice,
        position: position,
      ),
    );
    await timing.frame();
  }

  /// Whether a gesture is mid-flight (a button held).
  bool get isHolding => _activePointer != null;

  /// Clears pointer state the framework holds for the synthesized devices,
  /// for a driver being torn down.
  void dispose() {
    up();
    final viewId = _viewId;
    if (viewId == null) return;
    _dispatch(
      PointerRemovedEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: PointerDeviceKind.mouse,
        device: mouseDevice,
        position: _position,
      ),
    );
    _viewId = null;
  }
}
