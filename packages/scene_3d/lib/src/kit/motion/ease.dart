import 'dart:math' as math;

import 'package:scene_3d/src/kit/motion/motion_math.dart';

/// Maps a move's progress, 0 to 1, to how far along it should look.
/// {@category Gameplay kit}
typedef EaseCurve = double Function(double t);

/// Easing curves, passed around as functions.
///
/// Input outside 0 to 1 is clamped. Every curve is exactly 0 at 0 and 1 at 1,
/// except [mirrored], which returns to where it began. An `in` curve starts
/// slowly, an `out` curve ends slowly, and an `inOut` curve does both.
///
/// ```dart
/// final height = 3 * Ease.outCubic(age / 0.4);
/// final settle = Ease.chain(Ease.inQuad, Ease.outBounce, at: 0.3);
/// ```
/// {@category Gameplay kit}
abstract final class Ease {
  /// Constant speed.
  static double linear(double t) => saturate(t);

  /// The cubic S curve, flat at both ends.
  static double smooth(double t) => smoothstep(0, 1, t);

  /// Accelerates with the square of [t].
  static double inQuad(double t) {
    final x = saturate(t);
    return x * x;
  }

  /// Decelerates with the square of the time left.
  static double outQuad(double t) => 1 - inQuad(1 - t);

  /// [inQuad], then [outQuad].
  static double inOutQuad(double t) => _inOut(inQuad, t);

  /// Accelerates with the cube of [t].
  static double inCubic(double t) {
    final x = saturate(t);
    return x * x * x;
  }

  /// Decelerates with the cube of the time left.
  static double outCubic(double t) => 1 - inCubic(1 - t);

  /// [inCubic], then [outCubic].
  static double inOutCubic(double t) => _inOut(inCubic, t);

  /// Accelerates with the fourth power of [t].
  static double inQuart(double t) => inQuad(inQuad(t));

  /// Decelerates with the fourth power of the time left.
  static double outQuart(double t) => 1 - inQuart(1 - t);

  /// [inQuart], then [outQuart].
  static double inOutQuart(double t) => _inOut(inQuart, t);

  /// Accelerates with the fifth power of [t].
  static double inQuint(double t) {
    final x = saturate(t);
    return x * x * x * x * x;
  }

  /// Decelerates with the fifth power of the time left.
  static double outQuint(double t) => 1 - inQuint(1 - t);

  /// [inQuint], then [outQuint].
  static double inOutQuint(double t) => _inOut(inQuint, t);

  /// Barely moves, then leaves all at once.
  static double inExpo(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    // Offset and scaled so the curve meets both ends without a step.
    return (math.pow(2, 10 * t) - 1) / 1023;
  }

  /// Arrives almost at once, then creeps to a stop.
  static double outExpo(double t) => 1 - inExpo(1 - t);

  /// [inExpo], then [outExpo].
  static double inOutExpo(double t) => _inOut(inExpo, t);

  /// The gentlest acceleration, a quarter of a sine wave.
  static double inSine(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    return 1 - math.cos(t * math.pi / 2);
  }

  /// The gentlest deceleration, a quarter of a sine wave.
  static double outSine(double t) => 1 - inSine(1 - t);

  /// [inSine], then [outSine].
  static double inOutSine(double t) => _inOut(inSine, t);

  /// Accelerates along a quarter circle, ending at full tilt.
  static double inCirc(double t) {
    final x = saturate(t);
    return 1 - math.sqrt(1 - x * x);
  }

  /// Decelerates along a quarter circle, starting at full tilt.
  static double outCirc(double t) => 1 - inCirc(1 - t);

  /// [inCirc], then [outCirc].
  static double inOutCirc(double t) => _inOut(inCirc, t);

  /// Winds up a tenth of the way backwards before leaving.
  static double inBack(double t) => _inBack(_tenth, t);

  /// Overshoots by a tenth and settles back.
  static double outBack(double t) => 1 - _inBack(_tenth, 1 - t);

  /// Winds up and overshoots by a tenth.
  static double inOutBack(double t) => _inOutBack(_fifth, t);

  /// [inBack] winding up by [overshoot], a fraction of the whole move.
  static EaseCurve inBackBy(double overshoot) {
    final pull = _pullFor(overshoot);
    return (t) => _inBack(pull, t);
  }

  /// [outBack] passing the end by [overshoot], a fraction of the whole move.
  ///
  /// ```dart
  /// final pop = Ease.outBackBy(0.25); // peaks at 1.25
  /// ```
  static EaseCurve outBackBy(double overshoot) {
    final pull = _pullFor(overshoot);
    return (t) => 1 - _inBack(pull, 1 - t);
  }

  /// [inOutBack] passing both ends by [overshoot], a fraction of the whole
  /// move.
  static EaseCurve inOutBackBy(double overshoot) {
    // Each half covers half the move, so it needs twice the overshoot.
    final pull = _pullFor(overshoot * 2);
    return (t) => _inOutBack(pull, t);
  }

  /// Springs past the end and rings down onto it.
  static double outElastic(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    // The envelope reaches exactly 0 at the end.
    final envelope = (math.pow(2, 10 * (1 - t)) - 1) / 1023;
    return 1 - envelope * math.cos(t * math.pi * 20 / 3);
  }

  /// Drops onto the end and bounces three times.
  static double outBounce(double t) {
    if (t <= 0) return 0;
    if (t >= 1) return 1;
    const gravity = 7.5625;
    if (t < 1 / 2.75) return gravity * t * t;
    final (middle, floor) = switch (t) {
      < 2 / 2.75 => (1.5 / 2.75, 0.75),
      < 2.5 / 2.75 => (2.25 / 2.75, 0.9375),
      _ => (2.625 / 2.75, 0.984375),
    };
    final x = t - middle;
    return gravity * x * x + floor;
  }

  /// The cubic Bezier curve from (0, 0) to (1, 1) with handles at ([x1], [y1])
  /// and ([x2], [y2]). Both x values must be from 0 to 1.
  ///
  /// ```dart
  /// final snappy = Ease.cubicBezier(0.2, 0.9, 0.1, 1);
  /// ```
  static EaseCurve cubicBezier(double x1, double y1, double x2, double y2) {
    if (!(x1 >= 0 && x1 <= 1 && x2 >= 0 && x2 <= 1)) {
      throw ArgumentError('Handle x values must be from 0 to 1.');
    }
    return (t) {
      if (t <= 0) return 0;
      if (t >= 1) return 1;
      return _bezier(y1, y2, _solveBezier(x1, x2, t));
    };
  }

  /// Jumps through [count] even steps, reaching 1 only at the end.
  static EaseCurve steps(int count) {
    if (count < 1) throw ArgumentError.value(count, 'count', 'must be over 0');
    return (t) {
      if (t <= 0) return 0;
      if (t >= 1) return 1;
      // The nudge keeps a boundary such as 0.29 * 100 on its own step.
      return math.min(1, (t * count + 1e-9).floorToDouble() / count);
    };
  }

  /// [curve] played backwards, which turns an `out` curve into its `in`.
  static EaseCurve reversed(EaseCurve curve) =>
      (t) => 1 - curve(1 - saturate(t));

  /// [curve] out and back again, 0 at both ends and at its peak halfway.
  static EaseCurve mirrored(EaseCurve curve) =>
      (t) => curve(pingPong(saturate(t) * 2));

  /// [first] until [at], then [second], meeting at [value].
  static EaseCurve chain(
    EaseCurve first,
    EaseCurve second, {
    double at = 0.5,
    double value = 0.5,
  }) {
    if (!(at > 0 && at < 1)) {
      throw ArgumentError.value(at, 'at', 'must be between 0 and 1');
    }
    return (t) {
      if (t < at) return value * first(t / at);
      final weight = second((t - at) / (1 - at));
      return value * (1 - weight) + weight;
    };
  }

  static double _inOut(EaseCurve curve, double t) =>
      t < 0.5 ? curve(t * 2) / 2 : 1 - curve(2 - t * 2) / 2;

  // The pulls that overshoot by 0.1 and 0.2.
  static const double _tenth = 1.7015401988668;
  static const double _fifth = 2.5923889015163;

  static double _inBack(double pull, double t) {
    final x = saturate(t);
    if (x == 1) return 1;
    return x * x * ((pull + 1) * x - pull);
  }

  static double _inOutBack(double pull, double t) =>
      t < 0.5 ? _inBack(pull, t * 2) / 2 : 1 - _inBack(pull, 2 - t * 2) / 2;

  // Solves 4p^3 / 27(p + 1)^2, the depth of the dip in _inBack, for p.
  static double _pullFor(double overshoot) {
    if (!(overshoot >= 0 && overshoot.isFinite)) {
      throw ArgumentError.value(overshoot, 'overshoot', 'must not be negative');
    }
    if (overshoot == 0) return 0;
    // Above the root, where the function is convex, Newton cannot overshoot.
    var pull = 27 * overshoot / 4 + 3;
    for (var i = 0; i < 32; i++) {
      final next = pull + 1;
      final error = 4 * pull * pull * pull - 27 * overshoot * next * next;
      final step = error / (12 * pull * pull - 54 * overshoot * next);
      pull -= step;
      if (step.abs() < 1e-14 * pull) break;
    }
    return pull;
  }

  static double _bezier(double a, double b, double s) {
    final u = 1 - s;
    return 3 * u * u * s * a + 3 * u * s * s * b + s * s * s;
  }

  // Newton's method inside a shrinking bracket, which holds up where the
  // curve's slope vanishes.
  static double _solveBezier(double x1, double x2, double x) {
    var low = 0.0, high = 1.0;
    var s = x;
    for (var i = 0; i < 64; i++) {
      final error = _bezier(x1, x2, s) - x;
      if (error.abs() < 1e-14) break;
      if (error > 0) {
        high = s;
      } else {
        low = s;
      }
      final u = 1 - s;
      final slope =
          3 * u * u * x1 + 6 * u * s * (x2 - x1) + 3 * s * s * (1 - x2);
      final next = s - error / slope;
      s = next > low && next < high ? next : (low + high) / 2;
    }
    return s;
  }
}
