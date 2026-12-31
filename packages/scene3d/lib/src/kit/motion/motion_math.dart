import 'dart:math' as math;

/// Clamps [value] to 0 to 1.
/// {@category Gameplay kit}
double saturate(double value) {
  if (value <= 0) return 0;
  return value >= 1 ? 1 : value;
}

/// Moves [value] from the range [inMin] to [inMax] onto [outMin] to [outMax].
///
/// Values outside the input range extrapolate unless [clamp] is true. Either
/// range may run backwards.
///
/// ```dart
/// final heat = remap(speed, 8, 20, 0, 1, clamp: true);
/// ```
/// {@category Gameplay kit}
double remap(
  double value,
  double inMin,
  double inMax,
  double outMin,
  double outMax, {
  bool clamp = false,
}) {
  final double t;
  if (inMin == inMax) {
    t = value < inMin ? 0 : 1;
  } else {
    t = (value - inMin) / (inMax - inMin);
  }
  final weight = clamp ? saturate(t) : t;
  return outMin * (1 - weight) + outMax * weight;
}

/// Rises from 0 at [edge0] to 1 at [edge1], flat at both ends and clamped
/// outside them.
/// {@category Gameplay kit}
double smoothstep(double edge0, double edge1, double value) {
  final t = remap(value, edge0, edge1, 0, 1, clamp: true);
  return t * t * (3 - 2 * t);
}

/// Bounces a growing [t] between 0 and [length] at constant speed.
/// {@category Gameplay kit}
double pingPong(double t, [double length = 1]) {
  if (length <= 0) return 0;
  final phase = t % (2 * length);
  return phase <= length ? phase : 2 * length - phase;
}

/// Moves [current] toward [target], covering half the remaining distance every
/// [halfLife] seconds at any frame rate.
///
/// The same motion as a lerp by `smoothingWeight(dt, rate: ln2 / halfLife)`.
/// Use a `Spring` when the value should also keep its velocity.
///
/// ```dart
/// zoom = damp(zoom, targetZoom, 0.2, deltaSeconds);
/// ```
/// {@category Gameplay kit}
double damp(double current, double target, double halfLife, double dt) =>
    target + (current - target) * _remaining(halfLife, dt);

/// [damp] for an angle in radians, turning the short way around.
///
/// The result stays continuous with [current] rather than wrapping.
/// {@category Gameplay kit}
double dampAngle(double current, double target, double halfLife, double dt) {
  final turn = target - current;
  final shortest = math.atan2(math.sin(turn), math.cos(turn));
  return current + shortest * (1 - _remaining(halfLife, dt));
}

double _remaining(double halfLife, double dt) {
  if (dt <= 0) return 1;
  return halfLife <= 0 ? 0 : math.exp(-math.ln2 * dt / halfLife);
}
