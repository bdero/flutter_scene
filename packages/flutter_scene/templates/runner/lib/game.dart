import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

enum Phase { title, playing, over }

/// What stands in the way. Only [low] can be jumped, and a [slab] fills two
/// lanes.
enum ObstacleKind {
  low(halfWidth: 0.8, clearance: 0.55),
  pillar(halfWidth: 0.7),
  slab(halfWidth: 2);

  const ObstacleKind({
    required this.halfWidth,
    this.clearance = double.infinity,
  });

  final double halfWidth;

  /// The height the runner's feet must clear.
  final double clearance;
}

/// A rock centered at [x] across the track and [at] meters along it.
typedef Obstacle = ({ObstacleKind kind, double x, double at});

class Shard {
  Shard(this.position);

  /// x across the track, y above the ground, z along the track.
  final Vector3 position;

  /// The run's time when the runner took it.
  double takenAt = double.infinity;

  /// Its place among the shards taken in the run, from 1.
  int order = 0;
  bool missed = false;

  bool get taken => takenAt.isFinite;
}

/// The whole game with no rendering in it.
///
/// Distances are in meters and grow along the track. The widget calls
/// [advance] once a frame and draws whatever state it finds here.
class SundownRun {
  SundownRun({this.seed = 1}) {
    _reset();
  }

  static const double timeStep = 1 / 120;
  static const double laneWidth = 2.3;
  static const double startSpeed = 9;
  static const double topSpeed = 22;

  /// Seconds of running until the speed stops rising.
  static const double rampSeconds = 120;
  static const int shardBonus = 10;

  static const double _gravity = 25;
  static const double _jumpSpeed = 7.8;

  /// The crouch before a jump leaves the ground.
  static const double windupSeconds = 0.05;

  /// Decides the whole track, so a seed and the same inputs replay a run.
  int seed;

  Phase phase = Phase.title;
  double time = 0;
  double distance = 0;
  double speed = startSpeed;

  /// The lane the runner heads for, -1 to 1, and its eased place across.
  int lane = 0;
  double x = 0;
  double sideSpeed = 0;

  double height = 0;
  double climb = 0;
  int shards = 0;

  /// Shards taken in a row. Letting one go by ends it.
  int streak = 0;
  int longestStreak = 0;

  int bestScore = 0;
  double bestDistance = 0;
  bool newBest = false;

  /// How far the crash has thrown the runner back. It is kept apart from
  /// [distance] so the final score holds still.
  double knockback = 0;

  final List<Obstacle> obstacles = [];
  final List<Shard> track = [];

  late math.Random _random;
  double _accumulator = 0;
  double _nextRow = 0;
  double _jumpWish = 0;
  double _windup = 0;

  bool get grounded => height <= 0;

  /// 0 to 1 through the crouch before a jump.
  double get windup => _windup > 0 ? 1 - _windup / windupSeconds : 0;
  int get score => distance.floor() + shards * shardBonus;

  /// 0 at the start of a run and 1 at [topSpeed].
  double get difficulty =>
      ((speed - startSpeed) / (topSpeed - startSpeed)).clamp(0.0, 1.0);

  /// The distance to draw. It fills in the part of a step that has not been
  /// simulated yet, so motion stays smooth at any refresh rate.
  double get viewDistance => distance + speed * _accumulator - knockback;

  /// Begins a run from any phase. Without a [seed], the title starts on the
  /// track it is showing and a retry gets a fresh one. [from] skips ahead to a
  /// distance, at the speed a runner has by then.
  void start({int? seed, double from = 0}) {
    this.seed = seed ?? (phase == Phase.title ? this.seed : this.seed + 1);
    _reset(from);
    phase = Phase.playing;
  }

  /// Puts the title back up over a track of its own.
  void rest() {
    if (phase != Phase.title) seed++;
    _reset();
    phase = Phase.title;
  }

  void left() => _changeLane(-1);

  void right() => _changeLane(1);

  void _changeLane(int by) {
    if (phase == Phase.playing) lane = (lane + by).clamp(-1, 1);
  }

  /// Remembers the wish for a moment, which forgives a jump asked for just
  /// before landing.
  void jump() {
    if (phase == Phase.playing) _jumpWish = 0.14;
  }

  /// Runs as many fixed steps as [deltaSeconds] holds.
  void advance(double deltaSeconds) {
    if (phase == Phase.title) return;
    _accumulator += math.min(deltaSeconds, 0.1);
    while (_accumulator >= timeStep) {
      _accumulator -= timeStep;
      step(timeStep);
    }
  }

  void step(double dt) {
    if (phase == Phase.title) return;
    time += dt;
    _moveSideways(dt);
    _moveUp(dt);
    if (phase == Phase.over) {
      knockback += (2.4 - knockback) * (1 - math.exp(-4 * dt));
      return;
    }
    speed = speedAt(time);
    distance += speed * dt;
    _collect();
    if (obstacles.any(_hits)) return _crash();
    _recycle();
    _layTrack();
  }

  /// Fast gains early and gentler ones later, reaching [topSpeed] at
  /// [rampSeconds].
  static double speedAt(double seconds) {
    final left = 1 - (seconds / rampSeconds).clamp(0.0, 1.0);
    return topSpeed - (topSpeed - startSpeed) * left * left;
  }

  void _reset([double from = 0]) {
    _random = math.Random(seed);
    time = distance = knockback = 0;
    x = sideSpeed = height = climb = 0;
    lane = shards = streak = longestStreak = 0;
    newBest = false;
    _accumulator = _jumpWish = _windup = 0;
    for (; distance < from; time += timeStep) {
      distance += speedAt(time) * timeStep;
    }
    speed = speedAt(time);
    obstacles.clear();
    track.clear();
    // The first shards sit in the middle lane and lead into the run.
    _addLine(0, distance + 15, 5);
    _nextRow = distance + 42;
    _layTrack();
  }

  // A stiff, critically damped spring, which starts and stops softly.
  void _moveSideways(double dt) {
    const stiffness = 20.0;
    final offset = x - lane * laneWidth;
    sideSpeed -= stiffness * (stiffness * offset + 2 * sideSpeed) * dt;
    x += sideSpeed * dt;
  }

  void _moveUp(double dt) {
    if (_jumpWish > 0 && grounded && _windup <= 0) {
      _jumpWish = 0;
      _windup = windupSeconds;
    }
    _jumpWish -= dt;
    if (_windup > 0) {
      _windup -= dt;
      if (_windup > 0) return;
      climb = _jumpSpeed;
    }
    if (grounded && climb <= 0) return;
    climb -= _gravity * dt;
    height += climb * dt;
    if (height <= 0) height = climb = 0;
  }

  void _collect() {
    for (final shard in track) {
      final at = shard.position;
      if (shard.taken || shard.missed) continue;
      if (at.z < distance - 0.7) {
        shard.missed = true;
        streak = 0;
      }
      if ((at.z - distance).abs() > 0.7) continue;
      if ((at.x - x).abs() > 0.85 || (at.y - height - 0.8).abs() > 1) continue;
      shard
        ..takenAt = time
        ..order = ++shards;
      longestStreak = math.max(longestStreak, ++streak);
    }
  }

  bool _hits(Obstacle rock) =>
      (rock.at - distance).abs() < 0.8 &&
      (rock.x - x).abs() < rock.kind.halfWidth + 0.22 &&
      height < rock.kind.clearance;

  void _crash() {
    phase = Phase.over;
    newBest = score > bestScore;
    bestScore = math.max(bestScore, score);
    bestDistance = math.max(bestDistance, distance);
    speed = _jumpWish = _windup = 0;
    climb = 4.6;
  }

  void _recycle() {
    final behind = distance - 12;
    if (obstacles.first.at >= behind) return;
    obstacles.removeWhere((rock) => rock.at < behind);
    track.removeWhere((shard) => shard.position.z < behind);
  }

  void _layTrack() {
    while (_nextRow < distance + 170) {
      // Rows are spaced by the speed the runner will have on arrival, so the
      // time to react shrinks slowly while the distance grows.
      final cruise = math.max(speed, startSpeed);
      final arrival = speedAt(time + (_nextRow - distance) / cruise);
      final hard = (arrival - startSpeed) / (topSpeed - startSpeed);
      final gap = arrival * (1.6 - 0.65 * hard + _random.nextDouble() * 0.35);
      final open = _addRow(_nextRow, arrival, hard);
      // The line runs out well before the next row asks for a decision.
      final count = math.min(6, (gap - arrival * 0.45 - 5) ~/ 2.1);
      if (count >= 3 && _random.nextDouble() < 0.55) {
        _addLine(open, _nextRow + arrival * 0.45, count);
      }
      _nextRow += gap;
    }
  }

  // Blocks up to two lanes and returns the open one, which is always clear or
  // can be jumped.
  int _addRow(double at, double arrival, double hard) {
    void add(ObstacleKind kind, double lane) =>
        obstacles.add((kind: kind, x: lane * laneWidth, at: at));

    final open = _random.nextInt(3) - 1;
    final roll = _random.nextDouble();
    if (roll > 0.6 && open != 0) {
      add(ObstacleKind.slab, -open / 2);
    } else {
      final others = [-1, 0, 1]..remove(open);
      if (_random.nextBool()) others.add(others.removeAt(0));
      for (final lane in others.take(roll < 0.4 - 0.25 * hard ? 1 : 2)) {
        final low = _random.nextDouble() < 0.4;
        add(low ? ObstacleKind.low : ObstacleKind.pillar, lane.toDouble());
      }
    }
    if (_random.nextDouble() > 0.2 + 0.35 * hard) return open;

    // The arc follows a jump that peaks right over the rock.
    add(ObstacleKind.low, open.toDouble());
    const peak = 0.9 + _jumpSpeed * _jumpSpeed / (2 * _gravity);
    for (var t = -0.23; t < 0.24; t += 0.115) {
      final y = peak - _gravity * t * t / 2;
      track.add(Shard(Vector3(open * laneWidth, y, at + t * arrival)));
    }
    return open;
  }

  void _addLine(int lane, double from, int count) {
    for (var i = 0; i < count; i++) {
      track.add(Shard(Vector3(lane * laneWidth, 0.8, from + i * 2.1)));
    }
  }
}
