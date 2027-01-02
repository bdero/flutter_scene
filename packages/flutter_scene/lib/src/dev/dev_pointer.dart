import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:scene_3d/src/dev/dev_error.dart';

/// Synthesizes pointer input and hands it to the framework where the
/// engine's own pointer packets arrive, so hit testing, gesture arenas and
/// drag thresholds see what a hand produces.
///
/// A mouse on desktop and web, a finger elsewhere. Positions are logical
/// pixels in the Flutter view. The device id is its own, so the real mouse
/// keeps its state.
final class DevPointerInjector {
  /// Creates an injector that waits with [delay] and renders with [frame].
  DevPointerInjector({required this.delay, required this.frame});

  /// Waits between events.
  final Future<void> Function(Duration) delay;

  /// Renders one frame.
  final Future<void> Function() frame;

  static const int _device = 0x5d10;

  // Engine pointer ids count up from zero, so start well clear of them.
  int _nextPointer = 1 << 24;
  int? _activePointer;
  int _buttons = 0;
  int? _viewId;
  Offset _position = Offset.zero;
  final Stopwatch _clock = Stopwatch()..start();

  /// The device kind this platform's primary pointer has.
  static PointerDeviceKind get kind {
    if (kIsWeb) return PointerDeviceKind.mouse;
    return switch (defaultTargetPlatform) {
      TargetPlatform.macOS ||
      TargetPlatform.windows ||
      TargetPlatform.linux => PointerDeviceKind.mouse,
      _ => PointerDeviceKind.touch,
    };
  }

  static bool get _isMouse => kind == PointerDeviceKind.mouse;

  Duration get _now => _clock.elapsed;

  void _dispatch(PointerEvent event) =>
      GestureBinding.instance.handlePointerEvent(event);

  /// The button mask for [button], one of `primary`, `secondary` and
  /// `middle`.
  static int buttonsFor(String button) {
    if (button == 'primary') return kPrimaryButton;
    if (!_isMouse) {
      throw SceneDevException(
        SceneDevException.unsupported,
        'A touch pointer has no $button button.',
      );
    }
    return button == 'secondary' ? kSecondaryMouseButton : kMiddleMouseButton;
  }

  void _add(int viewId, Offset position) {
    if (_viewId == viewId) return;
    _remove();
    _viewId = viewId;
    _position = position;
    _dispatch(
      PointerAddedEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: kind,
        device: _device,
        position: position,
      ),
    );
  }

  void _remove() {
    final viewId = _viewId;
    if (viewId == null) return;
    _viewId = null;
    _dispatch(
      PointerRemovedEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: kind,
        device: _device,
        position: _position,
      ),
    );
  }

  void _moveTo(Offset to) {
    final delta = to - _position;
    _position = to;
    final pointer = _activePointer;
    if (pointer != null) {
      _dispatch(
        PointerMoveEvent(
          viewId: _viewId!,
          timeStamp: _now,
          pointer: pointer,
          kind: kind,
          device: _device,
          position: to,
          delta: delta,
          buttons: _buttons,
        ),
      );
      return;
    }
    // A lifted finger is nowhere, so only a mouse hovers.
    if (!_isMouse) return;
    _dispatch(
      PointerHoverEvent(
        viewId: _viewId!,
        timeStamp: _now,
        kind: kind,
        device: _device,
        position: to,
        delta: delta,
      ),
    );
  }

  // Puts the pointer at [position] in [viewId], up. A finger is added there.
  // A mouse is added once and hovers over.
  Future<void> _place(int viewId, Offset position) async {
    if (!_isMouse) _remove();
    _add(viewId, position);
    _moveTo(position);
    if (_isMouse) await frame();
  }

  void _down(int buttons) {
    final pointer = _activePointer = _nextPointer++;
    _buttons = buttons;
    _dispatch(
      PointerDownEvent(
        viewId: _viewId!,
        timeStamp: _now,
        pointer: pointer,
        kind: kind,
        device: _device,
        position: _position,
        buttons: buttons,
      ),
    );
  }

  void _up() {
    final pointer = _activePointer;
    if (pointer == null) return;
    _activePointer = null;
    _buttons = 0;
    _dispatch(
      PointerUpEvent(
        viewId: _viewId!,
        timeStamp: _now,
        pointer: pointer,
        kind: kind,
        device: _device,
        position: _position,
      ),
    );
    if (!_isMouse) _remove();
  }

  /// Taps [count] times at [position], holding each press for [hold].
  Future<void> tap(
    int viewId,
    Offset position, {
    required int buttons,
    required int count,
    required Duration hold,
  }) async {
    for (var i = 0; i < (count < 1 ? 1 : count); i++) {
      if (i > 0) await delay(const Duration(milliseconds: 80));
      await _place(viewId, position);
      _down(buttons);
      try {
        await delay(hold);
      } finally {
        _up();
      }
    }
  }

  /// Presses at [from], moves to [to] in [steps] moves over [duration], and
  /// lifts.
  Future<void> drag(
    int viewId,
    Offset from,
    Offset to, {
    required int buttons,
    required int steps,
    required Duration duration,
  }) async {
    await _place(viewId, from);
    _down(buttons);
    try {
      await delay(const Duration(milliseconds: 30));
      final count = steps < 1 ? 1 : steps;
      for (var i = 1; i <= count; i++) {
        _moveTo(Offset.lerp(from, to, i / count)!);
        await delay(duration ~/ count);
        if (i % 4 == 0) await frame();
      }
    } finally {
      _up();
    }
  }

  /// Turns the wheel by [delta] logical pixels at [position].
  Future<void> scroll(int viewId, Offset position, Offset delta) async {
    if (_isMouse) await _place(viewId, position);
    // A wheel is a mouse's, whatever the platform's primary pointer is.
    _dispatch(
      PointerScrollEvent(
        viewId: viewId,
        timeStamp: _now,
        kind: PointerDeviceKind.mouse,
        device: _device,
        position: position,
        scrollDelta: delta,
      ),
    );
  }
}
