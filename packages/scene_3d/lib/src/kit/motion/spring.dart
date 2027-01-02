import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

abstract class _SpringBase {
  _SpringBase(this.stiffness, this.damping)
    : assert(stiffness > 0),
      assert(damping >= 0);

  _SpringBase.withResponse(double response, double dampingRatio)
    : assert(response > 0),
      assert(dampingRatio >= 0),
      stiffness = _stiffnessFor(response),
      damping = _dampingFor(response, dampingRatio);

  /// Pull toward the target, per second squared.
  double stiffness;

  /// Resistance to motion, per second.
  double damping;

  /// The period in seconds the spring would swing at with no damping, which
  /// reads as roughly how long it takes to arrive.
  double get response => 2 * math.pi / math.sqrt(stiffness);

  /// How quickly swinging dies out. Below 1 overshoots, 1 arrives as fast as
  /// possible without overshooting, and above 1 is sluggish.
  double get dampingRatio => damping / (2 * math.sqrt(stiffness));

  /// Sets [stiffness] and [damping] from a response in seconds and a damping
  /// ratio. Safe while the spring is moving.
  void tune({required double response, double dampingRatio = 1}) {
    assert(response > 0);
    assert(dampingRatio >= 0);
    stiffness = _stiffnessFor(response);
    damping = _dampingFor(response, dampingRatio);
  }

  static double _stiffnessFor(double response) {
    final rate = 2 * math.pi / response;
    return rate * rate;
  }

  static double _dampingFor(double response, double dampingRatio) =>
      4 * math.pi * dampingRatio / response;

  // The motion is linear, so one step maps the offset x from the target and
  // the velocity v to (_xx * x + _xv * v, _vx * x + _vv * v).
  double _xx = 1, _xv = 0, _vx = 0, _vv = 1;
  double _solvedStiffness = 0, _solvedDamping = 0, _solvedStep = 0;

  // The closed-form solution over [dt], kept while nothing changes.
  void _solve(double dt) {
    if (dt == _solvedStep &&
        stiffness == _solvedStiffness &&
        damping == _solvedDamping) {
      return;
    }
    _solvedStep = dt;
    _solvedStiffness = stiffness;
    _solvedDamping = damping;

    final half = damping / 2;
    final discriminant = half * half - stiffness;
    final double even, odd;
    if (discriminant.abs() <= 1e-9 * stiffness) {
      even = math.exp(-half * dt);
      odd = even * dt;
    } else if (discriminant < 0) {
      final rate = math.sqrt(-discriminant);
      final decay = math.exp(-half * dt);
      even = decay * math.cos(rate * dt);
      odd = decay * math.sin(rate * dt) / rate;
    } else {
      final rate = math.sqrt(discriminant);
      final slow = math.exp(-stiffness / (half + rate) * dt);
      final fast = math.exp(-(half + rate) * dt);
      even = (slow + fast) / 2;
      odd = (slow - fast) / (2 * rate);
    }
    _xx = even + half * odd;
    _xv = odd;
    _vx = -stiffness * odd;
    _vv = even - half * odd;
  }
}

/// A value on a damped spring, for motion that reacts.
///
/// Move [target] at any time and the value follows, keeping its velocity. The
/// motion is solved exactly, so it is stable at any delta and the same at any
/// frame rate.
///
/// ```dart
/// final squash = Spring.withResponse(response: 0.3, dampingRatio: 0.4, value: 1);
/// squash.impulse(-6); // on landing
/// final y = squash.update(deltaSeconds);
/// node.scale = Vector3(2 - y, y, 2 - y);
/// ```
/// {@category Gameplay kit}
final class Spring extends _SpringBase {
  /// A spring at rest at [value], heading for [target] when given.
  Spring({
    required double stiffness,
    required double damping,
    this.value = 0,
    double? target,
  }) : target = target ?? value,
       super(stiffness, damping);

  /// A spring that takes about [response] seconds to arrive, overshooting
  /// when [dampingRatio] is below 1.
  Spring.withResponse({
    required double response,
    double dampingRatio = 1,
    this.value = 0,
    double? target,
  }) : target = target ?? value,
       super.withResponse(response, dampingRatio);

  /// The current value.
  double value;

  /// The current speed, per second.
  double velocity = 0;

  /// Where the value is heading.
  double target;

  /// Advances by [dt] seconds and returns the new [value].
  double update(double dt) {
    if (dt <= 0) return value;
    _solve(dt);
    final offset = value - target;
    value = target + (_xx * offset + _xv * velocity);
    velocity = _vx * offset + _vv * velocity;
    return value;
  }

  /// Adds [velocity] at once, for a kick the spring then absorbs.
  ///
  /// From rest the value peaks near `0.16 * response * velocity` away with no
  /// damping, and near `0.06 * response * velocity` at a damping ratio of 1.
  void impulse(double velocity) => this.velocity += velocity;

  /// Rests at [value] with no motion.
  void snap(double value) {
    this.value = target = value;
    velocity = 0;
  }

  /// Whether the distance left and the speed are both within [epsilon].
  bool isSettled({double epsilon = 1e-3}) =>
      (value - target).abs() <= epsilon && velocity.abs() <= epsilon;
}

/// A [Spring] in two dimensions.
///
/// [value], [velocity] and [target] are the spring's own vectors. Write into
/// them freely, and copy [value] to keep it past the next [update].
/// {@category Gameplay kit}
final class Spring2 extends _SpringBase {
  /// A spring at rest at [value], heading for [target] when given.
  Spring2({
    required double stiffness,
    required double damping,
    Vector2? value,
    Vector2? target,
  }) : value = value?.clone() ?? Vector2.zero(),
       target = (target ?? value)?.clone() ?? Vector2.zero(),
       super(stiffness, damping);

  /// A spring that takes about [response] seconds to arrive, overshooting
  /// when [dampingRatio] is below 1.
  Spring2.withResponse({
    required double response,
    double dampingRatio = 1,
    Vector2? value,
    Vector2? target,
  }) : value = value?.clone() ?? Vector2.zero(),
       target = (target ?? value)?.clone() ?? Vector2.zero(),
       super.withResponse(response, dampingRatio);

  /// The current value.
  final Vector2 value;

  /// The current velocity, per second.
  final Vector2 velocity = Vector2.zero();

  /// Where the value is heading.
  final Vector2 target;

  /// Advances by [dt] seconds and returns [value].
  Vector2 update(double dt) {
    if (dt <= 0) return value;
    _solve(dt);
    final x = value.x - target.x, y = value.y - target.y;
    final vx = velocity.x, vy = velocity.y;
    value.setValues(
      target.x + (_xx * x + _xv * vx),
      target.y + (_xx * y + _xv * vy),
    );
    velocity.setValues(_vx * x + _vv * vx, _vx * y + _vv * vy);
    return value;
  }

  /// Adds [velocity] at once, for a kick the spring then absorbs.
  void impulse(Vector2 velocity) => this.velocity.add(velocity);

  /// Rests at [value] with no motion.
  void snap(Vector2 value) {
    this.value.setFrom(value);
    target.setFrom(value);
    velocity.setZero();
  }

  /// Whether the distance left and the speed are both within [epsilon].
  bool isSettled({double epsilon = 1e-3}) =>
      value.distanceToSquared(target) <= epsilon * epsilon &&
      velocity.length2 <= epsilon * epsilon;
}

/// A [Spring] in three dimensions.
///
/// [value], [velocity] and [target] are the spring's own vectors. Write into
/// them freely, and copy [value] to keep it past the next [update].
///
/// ```dart
/// final focus = Spring3.withResponse(response: 0.6);
/// focus.target.setFrom(player.position);
/// cameraRig.position = focus.update(deltaSeconds);
/// ```
/// {@category Gameplay kit}
final class Spring3 extends _SpringBase {
  /// A spring at rest at [value], heading for [target] when given.
  Spring3({
    required double stiffness,
    required double damping,
    Vector3? value,
    Vector3? target,
  }) : value = value?.clone() ?? Vector3.zero(),
       target = (target ?? value)?.clone() ?? Vector3.zero(),
       super(stiffness, damping);

  /// A spring that takes about [response] seconds to arrive, overshooting
  /// when [dampingRatio] is below 1.
  Spring3.withResponse({
    required double response,
    double dampingRatio = 1,
    Vector3? value,
    Vector3? target,
  }) : value = value?.clone() ?? Vector3.zero(),
       target = (target ?? value)?.clone() ?? Vector3.zero(),
       super.withResponse(response, dampingRatio);

  /// The current value.
  final Vector3 value;

  /// The current velocity, per second.
  final Vector3 velocity = Vector3.zero();

  /// Where the value is heading.
  final Vector3 target;

  /// Advances by [dt] seconds and returns [value].
  Vector3 update(double dt) {
    if (dt <= 0) return value;
    _solve(dt);
    final x = value.x - target.x;
    final y = value.y - target.y;
    final z = value.z - target.z;
    final vx = velocity.x, vy = velocity.y, vz = velocity.z;
    value.setValues(
      target.x + (_xx * x + _xv * vx),
      target.y + (_xx * y + _xv * vy),
      target.z + (_xx * z + _xv * vz),
    );
    velocity.setValues(
      _vx * x + _vv * vx,
      _vx * y + _vv * vy,
      _vx * z + _vv * vz,
    );
    return value;
  }

  /// Adds [velocity] at once, for a kick the spring then absorbs.
  void impulse(Vector3 velocity) => this.velocity.add(velocity);

  /// Rests at [value] with no motion.
  void snap(Vector3 value) {
    this.value.setFrom(value);
    target.setFrom(value);
    velocity.setZero();
  }

  /// Whether the distance left and the speed are both within [epsilon].
  bool isSettled({double epsilon = 1e-3}) =>
      value.distanceToSquared(target) <= epsilon * epsilon &&
      velocity.length2 <= epsilon * epsilon;
}

/// A [Spring] for a rotation, which turns the short way to its target.
///
/// The spring acts on the rotation left to the target, as an axis scaled by an
/// angle. [value] and [target] are the spring's own unit quaternions. Write
/// into them freely, and copy [value] to keep it past the next [update].
///
/// ```dart
/// final tilt = SpringRotation.withResponse(response: 0.4, dampingRatio: 0.5);
/// tilt.impulse(Vector3(0, 0, 4)); // knocked sideways
/// node.rotation = tilt.update(deltaSeconds);
/// ```
/// {@category Gameplay kit}
final class SpringRotation extends _SpringBase {
  /// A spring at rest at [value], heading for [target] when given.
  SpringRotation({
    required double stiffness,
    required double damping,
    Quaternion? value,
    Quaternion? target,
  }) : value = value?.clone() ?? Quaternion.identity(),
       target = (target ?? value)?.clone() ?? Quaternion.identity(),
       super(stiffness, damping);

  /// A spring that takes about [response] seconds to arrive, overshooting
  /// when [dampingRatio] is below 1.
  SpringRotation.withResponse({
    required double response,
    double dampingRatio = 1,
    Quaternion? value,
    Quaternion? target,
  }) : value = value?.clone() ?? Quaternion.identity(),
       target = (target ?? value)?.clone() ?? Quaternion.identity(),
       super.withResponse(response, dampingRatio);

  /// The current rotation.
  final Quaternion value;

  /// The current angular velocity in radians per second, about the axes
  /// [value] rotates into.
  final Vector3 velocity = Vector3.zero();

  /// Where the rotation is heading.
  final Quaternion target;

  // The rotation left, as a rotation vector, and its rate of change.
  final Vector3 _offset = Vector3.zero();
  final Vector3 _rate = Vector3.zero();

  /// Advances by [dt] seconds and returns [value].
  Quaternion update(double dt) {
    if (dt <= 0) return value;
    _solve(dt);
    _readOffset();
    // An angular velocity is not the rate of change of a rotation vector, and
    // the left Jacobian of the exponential map relates the two.
    final angle = _offset.length;
    final halfAngle = angle / 2;
    _applyJacobian(
      velocity,
      -0.5,
      angle < 1e-3
          ? 1 / 12
          : (1 - halfAngle / math.tan(halfAngle)) / (angle * angle),
      _rate,
    );

    final x = _offset.x, y = _offset.y, z = _offset.z;
    final vx = _rate.x, vy = _rate.y, vz = _rate.z;
    _offset.setValues(
      _xx * x + _xv * vx,
      _xx * y + _xv * vy,
      _xx * z + _xv * vz,
    );
    _rate.setValues(_vx * x + _vv * vx, _vx * y + _vv * vy, _vx * z + _vv * vz);

    final next = _offset.length;
    final small = next < 1e-3;
    _applyJacobian(
      _rate,
      small ? 0.5 : (1 - math.cos(next)) / (next * next),
      small ? 1 / 6 : (next - math.sin(next)) / (next * next * next),
      velocity,
    );
    _writeOffset(next);
    return value;
  }

  /// Adds [angularVelocity] in radians per second at once.
  void impulse(Vector3 angularVelocity) => velocity.add(angularVelocity);

  /// Rests at [value] with no motion.
  void snap(Quaternion value) {
    this.value.setFrom(value);
    target.setFrom(value);
    velocity.setZero();
  }

  /// Whether the angle left and the speed are both within [epsilon] radians.
  bool isSettled({double epsilon = 1e-3}) {
    _readOffset();
    return _offset.length2 <= epsilon * epsilon &&
        velocity.length2 <= epsilon * epsilon;
  }

  // Sets [out] to v + a * (offset x v) + b * (offset x (offset x v)).
  void _applyJacobian(Vector3 v, double a, double b, Vector3 out) {
    final x = _offset.x, y = _offset.y, z = _offset.z;
    final cx = y * v.z - z * v.y;
    final cy = z * v.x - x * v.z;
    final cz = x * v.y - y * v.x;
    out.setValues(
      v.x + a * cx + b * (y * cz - z * cy),
      v.y + a * cy + b * (z * cx - x * cz),
      v.z + a * cz + b * (x * cy - y * cx),
    );
  }

  // Sets _offset to the logarithm of value * target^-1.
  void _readOffset() {
    final q = value, t = target;
    var x = q.x * t.w - q.w * t.x - q.y * t.z + q.z * t.y;
    var y = q.y * t.w - q.w * t.y - q.z * t.x + q.x * t.z;
    var z = q.z * t.w - q.w * t.z - q.x * t.y + q.y * t.x;
    var w = q.w * t.w + q.x * t.x + q.y * t.y + q.z * t.z;
    // Both signs are the same rotation, and the positive one is shorter.
    if (w < 0) {
      x = -x;
      y = -y;
      z = -z;
      w = -w;
    }
    final sine = math.sqrt(x * x + y * y + z * z);
    final scale = sine < 1e-9 ? 2.0 : 2 * math.atan2(sine, w) / sine;
    _offset.setValues(x * scale, y * scale, z * scale);
  }

  // Sets value to the exponential of _offset, [angle] long, times target.
  void _writeOffset(double angle) {
    final scale = angle < 1e-9 ? 0.5 : math.sin(angle / 2) / angle;
    final x = _offset.x * scale;
    final y = _offset.y * scale;
    final z = _offset.z * scale;
    final w = math.cos(angle / 2);
    final t = target;
    value.setValues(
      w * t.x + x * t.w + y * t.z - z * t.y,
      w * t.y + y * t.w + z * t.x - x * t.z,
      w * t.z + z * t.w + x * t.y - y * t.x,
      w * t.w - x * t.x - y * t.y - z * t.z,
    );
    value.normalize();
  }
}
