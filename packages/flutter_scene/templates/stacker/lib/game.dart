import 'dart:math';

import 'package:vector_math/vector_math.dart';

/// Where the game is in its loop.
enum Phase { title, playing, over }

/// One stone, axis aligned, with its center on the ground plane at [x], [z].
class Slab {
  const Slab({
    required this.x,
    required this.z,
    required this.width,
    required this.depth,
    required this.bottom,
    required this.height,
  });

  final double x, z;
  final double width, depth;
  final double bottom, height;

  double get top => bottom + height;
  double get middle => bottom + height / 2;
}

/// A piece of stone that has left the cairn and is on its way down.
class Shard {
  Shard({
    required this.shape,
    required this.index,
    required this.position,
    required this.velocity,
    required this.axis,
    required this.spin,
  });

  final Slab shape;

  /// The place in the cairn this stone was meant for, which decides its color.
  final int index;
  final Vector3 position;
  final Vector3 velocity;
  final Vector3 axis;
  final double spin;

  double angle = 0;
  double age = 0;

  /// Seconds since it met the water, or null while it is still in the air.
  double? sunk;
}

/// The rules of the game, with no knowledge of how any of it is drawn.
///
/// Time only moves in fixed steps, so the same [seed] and the same drops on the
/// same steps always build the same cairn.
class Game {
  Game({this.seed = 7}) {
    _reset();
  }

  static const double fixedStep = 1 / 120;

  /// The footprint every run starts from, and the most a streak can regrow.
  static const double fullSize = 2.6;

  /// How far off center still counts as perfect.
  static const double tolerance = 0.12;

  /// How far above the cairn the sliding slab floats.
  static const double hover = 0.3;

  /// Perfect drops in a row before the slab starts to grow back.
  static const int growthStreak = 3;
  static const double growth = 0.14;

  /// Anything thinner would be a sliver nobody could land on.
  static const double _thinnest = 0.1;
  static const int maxShards = 8;
  static const double _gravity = 15;

  /// A beat before a tap restarts, so a late drop does not skip the ending.
  static const double _restartDelay = 0.45;

  final int seed;
  int _runs = 0;
  late Random _random;

  Phase phase = Phase.title;
  int score = 0;
  int best = 0;

  /// Whether the run that just ended set a new [best].
  bool isNewBest = false;

  /// Perfect drops in a row.
  int streak = 0;

  /// Whether the last slab to land was perfect.
  bool lastPerfect = false;

  /// The cairn from the bottom up. The first three stones are there from the
  /// start and do not count toward the score.
  final List<Slab> slabs = [];
  final List<Shard> shards = [];

  /// The slab waiting to be dropped, or null when there is no run.
  Slab? get sliding => phase == Phase.playing ? _sliding : null;
  late Slab _sliding;

  /// Whether the current slab slides along X, otherwise along Z.
  bool slidesAlongX = true;
  double _side = 1;
  double _height = 0.5;
  double _swing = 0;
  double _phaseTime = 0;
  double _accumulator = 0;

  Slab get top => slabs.last;

  /// The size of the sliding slab along its direction of travel.
  double get _extent => slidesAlongX ? top.width : top.depth;

  /// The center of the top slab along the same direction.
  double get _below => slidesAlongX ? top.x : top.z;

  /// Rises from 0 toward 1 with height, and never quite gets there.
  double get difficulty => 1 - exp(-score / 24);

  /// How fast the slab crosses the middle, in units per second.
  double get speed => 2.7 + 3.6 * difficulty;

  /// How far the slab travels to each side. The clearance past the cairn
  /// shrinks with height, which trades waiting time for rhythm.
  double get reach => _extent + 0.95 - 0.55 * difficulty;

  /// Signed distance of the sliding slab from the stone below it.
  double get offset => -reach * cos(_swing) * _side;

  /// Signed speed of the sliding slab along its axis.
  double get velocity => speed * sin(_swing) * _side;

  /// Slows the world for a moment when a run ends.
  double get timeScale {
    if (phase != Phase.over) return 1;
    final t = (_phaseTime / 1.1).clamp(0.0, 1.0);
    return 0.22 + 0.78 * t * t;
  }

  /// The one thing a player can do. Drops the slab during a run, and begins a
  /// run from anywhere else.
  void press() {
    switch (phase) {
      case Phase.title:
        start();
      case Phase.playing:
        drop();
      case Phase.over:
        if (_phaseTime >= _restartDelay) start();
    }
  }

  void start() {
    _reset();
    _enter(Phase.playing);
    _nextSlab();
  }

  /// Lets go of the sliding slab.
  void drop() {
    if (phase != Phase.playing) return;
    final distance = offset;
    if (distance.abs() <= tolerance) {
      _landPerfect();
      return;
    }
    final overlap = _extent - distance.abs();
    if (overlap < _thinnest) {
      _miss();
      return;
    }
    _landSliced(distance, overlap);
  }

  /// Moves time forward by a frame of any length.
  void advance(double seconds) {
    // A long pause, such as a hidden tab, should not play out all at once.
    _accumulator += min(seconds, 0.1);
    while (_accumulator >= fixedStep) {
      _accumulator -= fixedStep;
      step(fixedStep);
    }
  }

  void step(double dt) {
    _phaseTime += dt;
    if (phase == Phase.playing) {
      // The swing is a sine, so the slab eases at the ends of its travel. Its
      // peak speed is reach times rate, which makes the rate speed over reach.
      _swing += speed / reach * dt;
      _sliding = _slabAt(_below + offset, _extent, top.top + hover);
    }
    _stepShards(dt * timeScale);
  }

  void _reset() {
    // Every run differs, yet the whole session replays from one seed.
    _random = Random(seed + _runs++);
    score = 0;
    streak = 0;
    lastPerfect = false;
    isNewBest = false;
    slidesAlongX = true;
    shards.clear();
    slabs.clear();
    for (final (size, bottom, height) in const [
      (3.1, 0.32, 0.6),
      (2.84, 0.92, 0.5),
      (fullSize, 1.42, 0.56),
    ]) {
      // The wider the stone, the further it sits off center.
      final x = (size - fullSize) * 0.16;
      slabs.add(
        Slab(
          x: x,
          z: -x,
          width: size,
          depth: size,
          bottom: bottom,
          height: height,
        ),
      );
    }
    _height = top.height;
    _sliding = top;
  }

  void _enter(Phase next) {
    phase = next;
    _phaseTime = 0;
  }

  void _nextSlab() {
    _swing = 0;
    _side = _random.nextBool() ? 1 : -1;
    // Uneven courses are what make it read as stacked stone.
    _height = 0.46 + 0.16 * _random.nextDouble();
    _sliding = _slabAt(_below + offset, _extent, top.top + hover);
  }

  /// A slab like the top one, but for its place and size along the slide.
  Slab _slabAt(double center, double extent, double bottom) => Slab(
    x: slidesAlongX ? center : top.x,
    z: slidesAlongX ? top.z : center,
    width: slidesAlongX ? extent : top.width,
    depth: slidesAlongX ? top.depth : extent,
    bottom: bottom,
    height: _height,
  );

  void _landPerfect() {
    streak++;
    final extra = streak >= growthStreak ? growth : 0.0;
    _place(_below, min(fullSize, _extent + extra), perfect: true);
  }

  void _landSliced(double distance, double overlap) {
    streak = 0;
    final side = distance.sign;
    final cut = distance.abs();
    // The offcut starts where the cairn below stops holding it up.
    _shed(_below + side * (_extent + cut) / 2, cut, side);
    _place(_below + distance / 2, overlap, perfect: false);
  }

  void _miss() {
    _shed(_below + offset, _extent, offset.sign);
    isNewBest = score > best;
    best = max(best, score);
    streak = 0;
    _enter(Phase.over);
  }

  void _place(double center, double extent, {required bool perfect}) {
    slabs.add(_slabAt(center, extent, top.top));
    lastPerfect = perfect;
    score++;
    slidesAlongX = !slidesAlongX;
    _nextSlab();
  }

  void _shed(double center, double extent, double side) {
    if (shards.length == maxShards) shards.removeAt(0);
    final shape = _slabAt(center, extent, _sliding.bottom);
    // Keeps some of the slide, and always enough to clear the base stone.
    final push = side * max(2.4, 1.7 + 0.45 * velocity * side);
    shards.add(
      Shard(
        shape: shape,
        index: slabs.length,
        position: Vector3(shape.x, shape.middle, shape.z),
        velocity: slidesAlongX ? Vector3(push, 0, 0) : Vector3(0, 0, push),
        // Tips over the edge it was cut from.
        axis: slidesAlongX ? Vector3(0, 0, -side) : Vector3(side, 0, 0),
        spin: 1.5 + 0.9 * _random.nextDouble(),
      ),
    );
  }

  void _stepShards(double dt) {
    for (final shard in shards) {
      shard.age += dt;
      final sunk = shard.sunk;
      if (sunk != null) {
        shard.sunk = sunk + dt;
        shard.velocity.scale(exp(-7 * dt));
      } else {
        shard.velocity.y -= _gravity * dt;
        if (shard.position.y <= 0) {
          shard.sunk = 0;
          shard.velocity.scale(0.25);
        }
      }
      shard.position.addScaled(shard.velocity, dt);
      shard.angle += shard.spin * dt * (sunk == null ? 1 : 0.3);
    }
    shards.removeWhere((shard) => shard.age > 4 || (shard.sunk ?? 0) > 0.7);
  }
}
