/// Motion read as numbers: what one animated channel does over a span,
/// worked out from its value at each frame.
library;

import 'dart:math' as math;

/// How much weight a [MotionFinding] carries.
enum MotionSeverity {
  /// Worth knowing, often intended.
  info,

  /// Usually reads as a mistake on screen.
  warning,
}

/// One thing a [MotionSummary] noticed.
class MotionFinding {
  /// Creates a finding.
  const MotionFinding({
    required this.code,
    required this.severity,
    required this.frames,
    required this.message,
    this.amount,
  });

  /// A stable name for the kind of finding, such as `motion.velocityJump`.
  final String code;

  /// How much weight it carries.
  final MotionSeverity severity;

  /// The frames it covers, first and last, on the channel's grid.
  final List<int> frames;

  /// What happened, in a sentence.
  final String message;

  /// The size of it in the channel's units, or units a second for a speed.
  final double? amount;

  /// The finding as JSON.
  Map<String, Object?> toJson() => {
    'code': code,
    'severity': severity.name,
    'frames': frames,
    if (amount != null) 'amount': _round(amount!),
    'message': message,
  };
}

/// What one channel does between two frames.
class MotionSummary {
  /// Creates a summary from its parts.
  const MotionSummary({
    required this.firstFrame,
    required this.lastFrame,
    required this.startValue,
    required this.endValue,
    required this.minValue,
    required this.minFrame,
    required this.maxValue,
    required this.maxFrame,
    required this.travel,
    required this.peakSpeed,
    required this.peakSpeedFrame,
    required this.startSpeed,
    required this.endSpeed,
    required this.turns,
    required this.findings,
  });

  /// The first frame sampled.
  final int firstFrame;

  /// The last frame sampled.
  final int lastFrame;

  /// The value at [firstFrame].
  final double startValue;

  /// The value at [lastFrame].
  final double endValue;

  /// The smallest value, and the frame it is reached on.
  final double minValue;

  /// The frame of [minValue].
  final int minFrame;

  /// The largest value, and the frame it is reached on.
  final double maxValue;

  /// The frame of [maxValue].
  final int maxFrame;

  /// The distance covered, back and forth counted both ways.
  final double travel;

  /// The fastest the value changes, in units a second.
  final double peakSpeed;

  /// The frame the fastest change starts on.
  final int peakSpeedFrame;

  /// The speed leaving [firstFrame], in units a second. Above zero the
  /// motion starts already moving.
  final double startSpeed;

  /// The speed arriving at [lastFrame], in units a second. Above zero the
  /// motion stops dead.
  final double endSpeed;

  /// The frames the value changes direction on.
  final List<int> turns;

  /// What stood out.
  final List<MotionFinding> findings;

  /// The summary as JSON.
  Map<String, Object?> toJson() => {
    'frames': [firstFrame, lastFrame],
    'start': _round(startValue),
    'end': _round(endValue),
    'min': {'value': _round(minValue), 'frame': minFrame},
    'max': {'value': _round(maxValue), 'frame': maxFrame},
    'travel': _round(travel),
    'peakSpeed': {'value': _round(peakSpeed), 'frame': peakSpeedFrame},
    'startSpeed': _round(startSpeed),
    'endSpeed': _round(endSpeed),
    'turns': turns,
    'findings': [for (final finding in findings) finding.toJson()],
  };
}

/// Summarizes [values], one for each frame from [firstFrame] on.
///
/// [keyFrames] are the frames that hold keys, which lets the summary tell a
/// curve that swings past the keys either side of it. [loops] checks that
/// the last frame meets the first. [seamGap] replaces the gap between the
/// last and first value where the plain difference is not the distance, as
/// for a rotation. [holdFrames] is the shortest still run reported.
MotionSummary summarizeMotion(
  List<double> values, {
  required double framesPerSecond,
  int firstFrame = 0,
  List<int> keyFrames = const [],
  bool loops = false,
  double? seamGap,
  int holdFrames = 3,
}) {
  if (values.isEmpty) {
    throw ArgumentError.value(values, 'values', 'needs at least one frame');
  }
  final n = values.length;
  var minIndex = 0;
  var maxIndex = 0;
  for (var i = 1; i < n; i++) {
    if (values[i] < values[minIndex]) minIndex = i;
    if (values[i] > values[maxIndex]) maxIndex = i;
  }
  final range = values[maxIndex] - values[minIndex];
  // Below this a change is rounding, not motion.
  final still = 1e-6 * math.max(1.0, range);

  // The signed speed over the step from frame i to i + 1.
  final speeds = <double>[
    for (var i = 0; i + 1 < n; i++)
      (values[i + 1] - values[i]) * framesPerSecond,
  ];
  final stillSpeed = still * framesPerSecond;
  var travel = 0.0;
  var peak = 0;
  for (var i = 0; i < speeds.length; i++) {
    travel += speeds[i].abs() / framesPerSecond;
    // The first frame to reach the peak, not a later one a rounding error
    // edges ahead.
    if (speeds[i].abs() > speeds[peak].abs() + stillSpeed) peak = i;
  }
  final peakSpeed = speeds.isEmpty ? 0.0 : speeds[peak].abs();

  final turns = <int>[];
  var lastSign = 0;
  for (var i = 0; i < speeds.length; i++) {
    if (speeds[i].abs() <= stillSpeed) continue;
    final sign = speeds[i] > 0 ? 1 : -1;
    if (lastSign != 0 && sign != lastSign) turns.add(firstFrame + i);
    lastSign = sign;
  }

  final findings = <MotionFinding>[];

  // Still runs, leaving out a channel that never moves.
  if (peakSpeed > stillSpeed) {
    var run = 0;
    for (var i = 0; i <= speeds.length; i++) {
      if (i < speeds.length && speeds[i].abs() <= stillSpeed) {
        run++;
        continue;
      }
      if (run >= holdFrames) {
        findings.add(
          MotionFinding(
            code: 'motion.hold',
            severity: MotionSeverity.info,
            frames: [firstFrame + i - run, firstFrame + i],
            amount: run.toDouble(),
            message: 'Holds still for $run frames.',
          ),
        );
      }
      run = 0;
    }
  }

  // A speed that changes by a large share of the peak between two frames
  // is a corner, as two linear segments make.
  for (var i = 1; i < speeds.length; i++) {
    final jump = (speeds[i] - speeds[i - 1]).abs();
    if (jump <= stillSpeed || jump < peakSpeed * 0.5) continue;
    findings.add(
      MotionFinding(
        code: 'motion.velocityJump',
        severity: MotionSeverity.warning,
        frames: [firstFrame + i, firstFrame + i],
        amount: jump,
        message:
            'Speed changes by ${_text(jump)} a second in one frame, from '
            '${_text(speeds[i - 1])} to ${_text(speeds[i])}.',
      ),
    );
  }

  // Between two keys the value should stay between them unless it was
  // drawn to swing past.
  final keys = [
    for (final frame in keyFrames)
      if (frame >= firstFrame && frame < firstFrame + n) frame - firstFrame,
  ]..sort();
  for (var k = 0; k + 1 < keys.length; k++) {
    final a = keys[k];
    final b = keys[k + 1];
    final low = math.min(values[a], values[b]);
    final high = math.max(values[a], values[b]);
    var worst = 0.0;
    var worstIndex = a;
    for (var i = a + 1; i < b; i++) {
      final past = math.max(low - values[i], values[i] - high);
      if (past > worst) {
        worst = past;
        worstIndex = i;
      }
    }
    if (worst <= still * 10) continue;
    findings.add(
      MotionFinding(
        code: 'motion.overshoot',
        severity: MotionSeverity.info,
        frames: [firstFrame + a, firstFrame + b],
        amount: worst,
        message:
            'Swings ${_text(worst)} past its keys, furthest on frame '
            '${firstFrame + worstIndex}.',
      ),
    );
  }

  if (loops && n > 1) {
    final gap = seamGap ?? (values.last - values.first).abs();
    if (gap > still * 10) {
      findings.add(
        MotionFinding(
          code: 'motion.loopSeam.value',
          severity: MotionSeverity.warning,
          frames: [firstFrame + n - 1, firstFrame],
          amount: gap,
          message: 'The loop jumps by ${_text(gap)} where it wraps.',
        ),
      );
    }
    final speedGap = (speeds.last - speeds.first).abs();
    if (speedGap > stillSpeed && speedGap >= peakSpeed * 0.25) {
      findings.add(
        MotionFinding(
          code: 'motion.loopSeam.velocity',
          severity: MotionSeverity.warning,
          frames: [firstFrame + n - 1, firstFrame],
          amount: speedGap,
          message:
              'The loop arrives at ${_text(speeds.last)} a second and '
              'leaves at ${_text(speeds.first)}.',
        ),
      );
    }
  }

  return MotionSummary(
    firstFrame: firstFrame,
    lastFrame: firstFrame + n - 1,
    startValue: values.first,
    endValue: values.last,
    minValue: values[minIndex],
    minFrame: firstFrame + minIndex,
    maxValue: values[maxIndex],
    maxFrame: firstFrame + maxIndex,
    travel: travel,
    peakSpeed: peakSpeed,
    peakSpeedFrame: firstFrame + peak,
    startSpeed: speeds.isEmpty ? 0.0 : speeds.first.abs(),
    endSpeed: speeds.isEmpty ? 0.0 : speeds.last.abs(),
    turns: turns,
    findings: findings,
  );
}

// Six significant digits, enough to read and short enough to send.
double _round(double value) {
  if (value == 0 || !value.isFinite) return value;
  return double.parse(value.toStringAsPrecision(6));
}

String _text(double value) {
  final rounded = double.parse(value.toStringAsPrecision(4));
  return rounded == rounded.roundToDouble()
      ? rounded.toStringAsFixed(0)
      : rounded.toString();
}
