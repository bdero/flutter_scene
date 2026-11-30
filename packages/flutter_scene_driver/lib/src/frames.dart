import 'dart:async';

import 'package:flutter/scheduler.dart';

/// Forces one frame and waits for it, or for [timeout].
///
/// Forced, since a hidden app disables frames and a plain scheduleFrame
/// would never land. Returns whether the frame arrived.
Future<bool> pumpFrame({Duration timeout = const Duration(seconds: 2)}) async {
  final binding = SchedulerBinding.instance;
  binding.scheduleForcedFrame();
  try {
    await binding.endOfFrame.timeout(timeout);
    return true;
  } on TimeoutException {
    return false;
  }
}

/// How the driver waits, so tests can drive the same code on a fake clock.
class DriverTiming {
  /// Waits on wall time and forces real frames.
  const DriverTiming({this.delay = _wallDelay, this.frame = _forcedFrame});

  /// Waits [Duration] between input events.
  final Future<void> Function(Duration) delay;

  /// Produces one frame.
  final Future<void> Function() frame;
}

Future<void> _wallDelay(Duration duration) => Future<void>.delayed(duration);

Future<void> _forcedFrame() async {
  await pumpFrame();
}

/// The result of [settle].
class SettleResult {
  /// Creates a settle result.
  const SettleResult({
    required this.idle,
    required this.frames,
    required this.elapsed,
  });

  /// Whether the app went quiet before the timeout.
  final bool idle;

  /// Frames forced while waiting.
  final int frames;

  /// Time spent waiting.
  final Duration elapsed;

  /// A JSON-shaped summary.
  Map<String, Object?> toJson() => {
    'idle': idle,
    'frames': frames,
    'elapsedMs': elapsed.inMilliseconds,
  };
}

/// Forces frames until no animation is running and no frame is pending, or
/// [timeout] passes.
///
/// Frames are forced at roughly [interval], standing in for vsync, so
/// ticker-driven animations advance on wall time even while the window is
/// hidden. An app with a perpetual animation never settles; the result says
/// so rather than throwing.
Future<SettleResult> settle({
  Duration timeout = const Duration(seconds: 3),
  Duration interval = const Duration(milliseconds: 16),
  int quietFrames = 2,
}) async {
  final binding = SchedulerBinding.instance;
  final clock = Stopwatch()..start();
  var frames = 0;
  var quiet = 0;
  while (clock.elapsed < timeout) {
    if (await pumpFrame(timeout: timeout - clock.elapsed)) frames++;
    final busy =
        binding.transientCallbackCount > 0 || binding.hasScheduledFrame;
    quiet = busy ? 0 : quiet + 1;
    if (quiet >= quietFrames) {
      return SettleResult(idle: true, frames: frames, elapsed: clock.elapsed);
    }
    await Future<void>.delayed(interval);
  }
  return SettleResult(idle: false, frames: frames, elapsed: clock.elapsed);
}
