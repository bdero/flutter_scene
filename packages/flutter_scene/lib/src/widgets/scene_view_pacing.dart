import 'dart:async';
import 'dart:math' as math;

/// How early a paced frame can render relative to its target deadline.
Duration pacedFrameSlack(Duration targetPeriod) => targetPeriod ~/ 4;

/// How long a rate-limited `SceneView` stops its ticker after a frame.
///
/// [remaining] is the time from this frame's vsync to the next deadline
/// (defaulting to [targetPeriod]). [frameWork] is the time already spent
/// processing this tick. Wake after a skipped refresh, with time for a late
/// timer to still catch a refresh that can render.
///
/// The wake leaves a margin of `1.25 * vsync` (at least 6 ms) before the
/// refresh that renders, and null is returned when that would not skip a
/// refresh. [midpointWake] sleeps then too, waking halfway between the one
/// skipped refresh and the next, which leaves a late timer half a refresh.
Duration? computePacedTickerSleep({
  required Duration targetPeriod,
  required Duration? measuredVsyncInterval,
  required bool sawSkippedVsync,
  Duration? remaining,
  Duration frameWork = Duration.zero,
  bool midpointWake = false,
}) {
  if (measuredVsyncInterval == null) return null;
  final vsyncUs = measuredVsyncInterval.inMicroseconds;
  final periodUs = targetPeriod.inMicroseconds;
  if (vsyncUs < 1000 || vsyncUs > 25000) return null;
  // Low-rate pacing (25 fps or less) sleeps once vsync is measured; higher
  // rates wait for a skipped vsync to confirm the mismatch.
  if (!sawSkippedVsync && periodUs < 40000) return null;
  final eligibleUs =
      ((remaining ?? targetPeriod) - pacedFrameSlack(targetPeriod))
          .inMicroseconds;
  if (eligibleUs <= vsyncUs) return null;
  // Round up to the first estimated refresh that passes the same threshold
  // as the ticker. Leave the usual late-timer margin when there is room.
  final nextVsync = (eligibleUs + vsyncUs - 1) ~/ vsyncUs;
  final marginUs = math.max((vsyncUs * 1.25).round(), _kMinWakeMarginUs);
  var wakeUs = nextVsync * vsyncUs - marginUs;
  if (midpointWake) {
    // If only one refresh is skipped, use the midpoint between it and the
    // refresh that renders. This is the common 30 fps on 60 Hz case.
    wakeUs = math.max(vsyncUs + vsyncUs ~/ 2, wakeUs);
  } else if (wakeUs <= vsyncUs) {
    // The ticker would be awake again for the very next refresh.
    return null;
  }
  final sleepUs = wakeUs - frameWork.inMicroseconds;
  return sleepUs < 2000 ? null : Duration(microseconds: sleepUs);
}

const int _kMinWakeMarginUs = 6000;

/// Vsync cadence and timer sleep state for a rate-limited `SceneView`.
// TODO(paced-sleep): track the vsync interval as a recent minimum rather
// than an average, so a dropped frame cannot inflate it, and re-probe on
// visibility and device pixel ratio changes.
final class PacedTickerSleep {
  // Re-probe the cadence periodically in case the window moves to a display
  // with another refresh rate.
  static const int _kReprobeIntervalFrames = 120;

  Timer? wakeTimer;
  Duration? sleepStartTimeStamp;
  Duration? lastVsyncElapsed;
  Duration? vsyncInterval;
  bool sawSkippedVsync = false;
  bool skippedSinceLastFrame = false;
  bool sleptBeforeFrame = false;
  int sleptSinceReprobe = 0;

  bool get isSleeping => wakeTimer != null;

  void cancelTimer() {
    wakeTimer?.cancel();
    wakeTimer = null;
  }

  void reset() {
    cancelTimer();
    sleepStartTimeStamp = null;
    lastVsyncElapsed = null;
    sawSkippedVsync = false;
    skippedSinceLastFrame = false;
    sleptBeforeFrame = false;
    sleptSinceReprobe = 0;
  }

  void recordVsync(Duration elapsed) {
    final prevElapsed = lastVsyncElapsed;
    lastVsyncElapsed = elapsed;
    if (prevElapsed == null) return;
    final deltaUs = (elapsed - prevElapsed).inMicroseconds;
    if (deltaUs < 1000 || deltaUs > 25000) return;
    final prev = vsyncInterval;
    vsyncInterval = prev == null
        ? Duration(microseconds: deltaUs)
        : Duration(microseconds: (prev.inMicroseconds * 3 + deltaUs) ~/ 4);
  }

  void noteSkip() {
    sawSkippedVsync = true;
    skippedSinceLastFrame = true;
  }

  void noteFrameStarted() {
    if (!sleptBeforeFrame && !skippedSinceLastFrame) {
      sawSkippedVsync = false;
    }
    sleptBeforeFrame = false;
    skippedSinceLastFrame = false;
  }

  bool consumeReprobeDue() {
    if (sleptSinceReprobe < _kReprobeIntervalFrames) return false;
    sleptSinceReprobe = 0;
    return true;
  }
}
