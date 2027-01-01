import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

/// One moment of a run, as the angles of the runner's joints. The figure that
/// runs and the body that falls both read it, so a fall starts mid-stride.
class Stride {
  const Stride(this.beat, {this.tuck = 0, this.running = true});

  /// Grows by half a turn each step.
  final double beat;

  /// 0 on the ground and 1 with the legs drawn up in a jump.
  final double tuck;
  final bool running;

  double get gait => running ? 1 - tuck : 0;
  double get pitch => running ? -0.2 - 0.3 * tuck : 0;
  double get spread => 0.25 + 0.7 * tuck;

  double hip(int side) =>
      math.sin(beat + side * math.pi) * 0.95 * gait +
      (side == 0 ? 1.35 : 0.5) * tuck;

  // The knee folds while its leg comes forward.
  double knee(int side) {
    final fold = 0.25 + 1.25 * math.max(0, math.cos(beat + side * math.pi));
    return fold * gait + (side == 0 ? 1.7 : 1.2) * tuck;
  }

  double arm(int side) =>
      -math.sin(beat + side * math.pi) * 1.05 * gait + 0.7 * tuck;

  /// Where every point of a [Ragdoll] is, for a runner standing at zero and
  /// heading down -Z.
  List<Vector3> joints() {
    Vector3 swing(double angle, double y, double z) => Vector3(
      0,
      y * math.cos(angle) - z * math.sin(angle),
      y * math.sin(angle) + z * math.cos(angle),
    );
    final points = List.filled(Ragdoll.count, Vector3.zero());
    for (var side = 0; side < 2; side++) {
      final out = side == 0 ? -1.0 : 1.0;
      Vector3 reach(double y, double z) {
        final arm = swing(this.arm(side), y, z);
        final wide = -arm.y * math.sin(spread) * out;
        return Vector3(wide, arm.y * math.cos(spread), arm.z);
      }

      final hip = Vector3(out * 0.11, 0.48, 0);
      final knee = hip + swing(this.hip(side), -0.21, 0);
      final shoulder = Vector3(out * 0.24, 0.92, 0);
      points[Ragdoll.hip + side] = hip;
      points[Ragdoll.knee + side] = knee;
      points[Ragdoll.foot + side] =
          knee + swing(this.hip(side) - this.knee(side), -0.21, 0);
      points[Ragdoll.shoulder + side] = shoulder;
      points[Ragdoll.elbow + side] = shoulder + reach(-0.18, 0);
      points[Ragdoll.hand + side] = shoulder + reach(-0.25, -0.2);
      points[Ragdoll.hem + side] = Vector3(out * 0.31, 0.46, 0);
      points[Ragdoll.hem + 2 + side] = Vector3(0, 0.46, out * 0.31);
    }
    points[Ragdoll.neck] = Vector3(0, 1.07, 0);
    points[Ragdoll.head] = Vector3(0, 1.26, 0);
    // The whole body leans about its middle.
    const middle = 0.65;
    return [
      for (final at in points)
        swing(pitch, at.y - middle, at.z) + Vector3(at.x, middle, 0),
    ];
  }
}

/// A rock a body can hit, with rounded edges.
typedef Boulder = ({
  double x,
  double z,
  double halfWidth,
  double halfDepth,
  double height,
});

/// The first touch of the ground after a while in the air.
typedef Thud = ({Vector3 at, double speed});

/// A falling body, made of points that rods hold together.
///
/// Every step moves the points freely, then puts back whatever that broke, a
/// rod's length, a knee bent the wrong way, a hand in the ground. The speed of
/// a point is however far it really got. Correcting places in place of adding
/// up forces keeps this stable, and the same start always falls the same way.
class Ragdoll {
  Ragdoll(List<Vector3> joints, this._velocity, {this.rocks = const []})
    : _at = [for (final joint in joints) joint.clone()],
      _from = [for (final joint in joints) joint.clone()],
      _last = [for (final joint in joints) joint.clone()] {
    for (final (a, b) in bones) {
      final length = joints[a].distanceTo(joints[b]);
      rods.add((a: a, b: b, least: length, most: length));
    }
  }

  // Points in pairs are the left one and then the right one. The hem of the
  // cloak has four, at its left, right, front and back.
  static const int hip = 0, knee = 2, foot = 4;
  static const int shoulder = 6, elbow = 8, hand = 10;
  static const int neck = 12, head = 13, hem = 14, count = 18;

  static const double _gravity = 25;

  /// The pairs of points a rod holds at one length.
  static const bones = [
    // The torso, crossed so that it keeps its shape.
    ...[(hip, hip + 1), (shoulder, shoulder + 1), (neck, head)],
    ...[(hip, shoulder), (hip + 1, shoulder + 1)],
    ...[(hip, shoulder + 1), (hip + 1, shoulder)],
    ...[(neck, shoulder), (neck, shoulder + 1), (neck, hip), (neck, hip + 1)],
    ...[(hip, knee), (hip + 1, knee + 1), (knee, foot), (knee + 1, foot + 1)],
    ...[(shoulder, elbow), (shoulder + 1, elbow + 1)],
    ...[(elbow, hand), (elbow + 1, hand + 1)],
  ];

  // How near and how far two points may be, which keeps limbs out of the body
  // and joints from folding flat.
  static final _limits = <Rod>[
    for (var i = 0; i < 2; i++) ...[
      (a: head, b: hip + i, least: 0.7, most: 9),
      (a: head, b: shoulder + i, least: 0.32, most: 9),
      (a: foot + i, b: hip + i, least: 0.17, most: 9),
      (a: foot + i, b: neck, least: 0.5, most: 9),
      (a: knee + i, b: hip + 1 - i, least: 0.17, most: 9),
      (a: knee + i, b: shoulder + i, least: 0.33, most: 9),
      (a: knee + i, b: neck, least: 0.46, most: 9),
      (a: hand + i, b: shoulder + i, least: 0.2, most: 9),
      (a: hand + i, b: shoulder + 1 - i, least: 0.2, most: 9),
      (a: hand + i, b: hip + i, least: 0.22, most: 9),
      (a: hand + i, b: hip + 1 - i, least: 0.2, most: 9),
      (a: hand + i, b: neck, least: 0.24, most: 9),
      (a: hand + i, b: head, least: 0.27, most: 9),
      (a: elbow + i, b: head, least: 0.29, most: 9),
      (a: elbow + i, b: neck, least: 0.26, most: 9),
      (a: elbow + i, b: hip + i, least: 0.26, most: 9),
    ],
    (a: knee, b: knee + 1, least: 0.14, most: 0.44),
    (a: foot, b: foot + 1, least: 0.13, most: 0.7),
    // The hem hangs from the neck and wraps around the hips.
    for (var i = 0; i < 4; i++) ...[
      (a: hem + i, b: neck, least: 0.5, most: 0.7),
      (a: hem + i, b: hip, least: 0.13, most: 0.46),
      (a: hem + i, b: hip + 1, least: 0.13, most: 0.46),
    ],
    (a: hem, b: hip + 1, least: 0.3, most: 9),
    (a: hem + 1, b: hip, least: 0.3, most: 9),
    (a: hem, b: hem + 1, least: 0.5, most: 0.66),
    (a: hem + 2, b: hem + 3, least: 0.36, most: 0.64),
    for (var i = 0; i < 2; i++) ...[
      (a: hem + i, b: hem + 2, least: 0.28, most: 0.46),
      (a: hem + i, b: hem + 3, least: 0.28, most: 0.46),
    ],
  ];

  /// How thick the body is around each point.
  static const List<double> girth = [
    ...[0.14, 0.14, 0.065, 0.065, 0.065, 0.065], // hips, knees, feet
    ...[0.13, 0.13, 0.06, 0.06, 0.055, 0.055], // shoulders, elbows, hands
    ...[0.12, 0.2, 0.03, 0.03, 0.03, 0.03], // neck, head, hem
  ];

  /// How easily each point is moved. The trunk is heavy and drags the rest.
  static const List<double> _ease = [
    ...[0.8, 0.8, 1.6, 1.6, 2.6, 2.6],
    ...[0.9, 0.9, 2.4, 2.4, 3.6, 3.6],
    ...[0.9, 1.1, 9, 9, 9, 9],
  ];

  final List<Boulder> rocks;

  /// What holds the body together. Each keeps its length.
  final List<Rod> rods = [];

  /// Every landing so far, for dust and sound.
  final List<Thud> thuds = [];

  /// Seconds since the fall began.
  double age = 0;
  bool resting = false;

  final List<Vector3> _at, _from, _last, _velocity;
  double _airborne = 1;

  // How many points of the trunk lie on something.
  int _touching = 0;

  /// Where the points are now.
  List<Vector3> get points => _at;

  /// Where the points were, [t] of the way through the latest step.
  List<Vector3> between(double t) => [
    for (var i = 0; i < count; i++) _last[i] + (_at[i] - _last[i]) * t,
  ];

  /// The middle of the trunk.
  Vector3 get middle =>
      (_at[hip] + _at[hip + 1] + _at[shoulder] + _at[shoulder + 1]) / 4;

  void step(double dt) {
    for (var i = 0; i < count; i++) {
      _last[i].setFrom(_at[i]);
    }
    if (resting) return;
    age += dt;
    _airborne += dt;
    // Several short steps hold the rods far stiffer than one long one.
    const parts = 6;
    for (var i = 0; i < parts; i++) {
      _move(dt / parts);
    }
    var fastest = 0.0;
    for (var i = 0; i < count; i++) {
      fastest = math.max(fastest, _at[i].distanceTo(_last[i]) / dt);
    }
    resting = age > 1 && fastest < 0.06;
  }

  void _move(double dt) {
    for (var i = 0; i < count; i++) {
      _velocity[i].y -= _gravity * dt;
      _from[i].setFrom(_at[i]);
      _at[i].addScaled(_velocity[i], dt);
    }
    final energy = _energy;
    _touching = 0;
    _limits.forEach(_hold);
    _bendLimbs();
    // The rods come last and twice, since a stretched limb shows the most.
    rods
      ..forEach(_hold)
      ..forEach(_hold);
    for (var i = 0; i < count; i++) {
      final landing = -_velocity[i].y;
      for (final rock in rocks) {
        _leaveRock(i, rock, dt);
      }
      if (_leave(i, _up, girth[i] - _at[i].y, 0.7 / _ease[i], dt) &&
          landing > 2) {
        if (_airborne > 0.12) thuds.add((at: _at[i].clone(), speed: landing));
        _airborne = 0;
      }
    }
    for (var i = 0; i < count; i++) {
      _velocity[i]
        ..setFrom(_at[i] - _from[i])
        ..scale(1 / dt);
    }
    // Holding a body together takes energy out of it and never puts any in.
    final gain = _energy / math.max(energy, 1e-9);
    if (gain > 1) {
      for (final speed in _velocity) {
        speed.scale(1 / math.sqrt(gain));
      }
    }
    _loosen(dt);
  }

  double get _energy {
    var sum = 0.0;
    for (var i = 0; i < count; i++) {
      sum += _velocity[i].length2 / _ease[i];
    }
    return sum;
  }

  static final Vector3 _up = Vector3(0, 1, 0);

  void _hold(Rod rod) {
    final Rod(:a, :b, :least, :most) = rod;
    final along = _at[b] - _at[a];
    final length = along.length;
    if (length >= least && length <= most || length < 1e-6) return;
    final wanted = length < least ? least : most;
    _part(a, b, along, (wanted - length) / length);
  }

  // Moves two points apart along a line, the lighter one further.
  void _part(int a, int b, Vector3 along, double amount) {
    final share = amount / (_ease[a] + _ease[b]);
    _at[a].addScaled(along, -share * _ease[a]);
    _at[b].addScaled(along, share * _ease[b]);
  }

  void _bendLimbs() {
    final across = (_at[hip + 1] - _at[hip])..normalize();
    final waist = (_at[hip] + _at[hip + 1]) / 2;
    final front = (_at[neck] - waist).cross(across)..normalize();
    _bendLeg(0, across, front);
    _bendLeg(1, across, front);
    // Each side of the hem stays on its own side of the body, so the cloak
    // turns with it and never inside out.
    for (final (point, way, least) in [
      (hem, -across, 0.2),
      (hem + 1, across, 0.2),
      (hem + 2, front, 0.09),
      (hem + 3, -front, 0.09),
    ]) {
      final short = least - (_at[point] - waist).dot(way);
      if (short <= 0) continue;
      _at[point].addScaled(way, short);
      _from[point].addScaled(way, short);
    }
  }

  // A shin only folds backward, and a thigh swings back less than forward.
  void _bendLeg(int side, Vector3 across, Vector3 front) {
    final thigh = _at[knee + side] - _at[hip + side];
    final behind = -thigh.dot(front) - 0.1;
    if (behind > 0) _part(hip + side, knee + side, front, behind * 0.3);

    final back = thigh.cross(across)..normalize();
    final shin = _at[foot + side] - _at[knee + side];
    final wrong = 0.02 - shin.dot(back);
    if (wrong > 0) _part(knee + side, foot + side, back, wrong * 0.5);
    // Nor does it swing out to the side.
    _part(knee + side, foot + side, across, -shin.dot(across) * 0.1);
  }

  void _leaveRock(int i, Boulder rock, double dt) {
    final wide = rock.halfWidth + girth[i], deep = rock.halfDepth + girth[i];
    final high = rock.height + girth[i];
    final x = (_at[i].x - rock.x) / wide;
    final y = _at[i].y / high;
    final z = (_at[i].z - rock.z) / deep;
    double cube(double v) => v * v * v;
    final inside = 1 - x * cube(x) - y * y - z * cube(z);
    if (inside <= 0) return;
    final out = Vector3(4 * cube(x) / wide, 2 * y / high, 4 * cube(z) / deep);
    final slope = out.length;
    if (slope < 1e-3) return;
    _leave(i, out / slope, math.min(inside / slope, 0.02), 0.2, dt);
  }

  // Pushes a point [depth] out of what it is in. Rubbing holds it back along
  // the surface, the more the harder it was pressed in.
  bool _leave(int i, Vector3 out, double depth, double grip, double dt) {
    if (depth <= 0) return false;
    if (_ease[i] < 1.5) _touching++;
    final at = _at[i], from = _from[i];
    final entering = (at - from).dot(out);
    at.addScaled(out, depth);
    final slide = at - from;
    slide.addScaled(out, -slide.dot(out));
    final rub = math.min(1.0, grip * depth / math.max(slide.length, 1e-9));
    at.addScaled(slide, -rub);
    // A little of the speed comes back, and digging out adds none.
    final speed = -entering / dt;
    final bounce = speed > 1.5 ? math.min(speed * 0.5, 9) * dt : 0.0;
    final leaving = math.max(entering, bounce);
    from.addScaled(out, (at - from).dot(out) - leaving);
    return true;
  }

  // Joints rub too, so a limb follows the body it hangs from. After a second
  // a trunk that lies on something soon lies still.
  void _loosen(double dt) {
    final rub = 1 - math.exp(-6 * dt);
    for (final Rod(:a, :b) in rods) {
      final apart =
          (_velocity[b] - _velocity[a]) * (rub / (_ease[a] + _ease[b]));
      _velocity[a].addScaled(apart, _ease[a]);
      _velocity[b].addScaled(apart, -_ease[b]);
    }
    // Nothing holds up a trunk that came down sitting, so it slumps over.
    final waist = (_at[hip] + _at[hip + 1]) / 2, lean = _at[neck] - waist;
    if (age > 0.3 && waist.y < 0.35 && lean.y > 0.25) {
      lean.y = 0;
      final push = 14 * dt / math.max(lean.length, 0.01);
      for (final point in const [neck, head, shoulder, shoulder + 1]) {
        _velocity[point].addScaled(lean, push);
      }
    }
    final held =
        math.min(1, math.max(0, _touching - 1) / 2) * math.max(0, age - 0.9);
    final still = math.exp(-dt * (0.3 + 30 * held * held));
    for (final speed in _velocity) {
      speed.scale(still);
    }
  }
}

/// Holds points [a] and [b] between [least] and [most] apart.
typedef Rod = ({int a, int b, double least, double most});
