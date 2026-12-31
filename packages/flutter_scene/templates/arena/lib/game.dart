import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

enum Phase { title, playing, over }

enum GameEvent { began, banished, grew, flameLost, lightDied }

/// The three ways the lantern grows, in the order they repeat.
enum Growth { fasterBolts, moreBolts, widerLight }

/// Anything that moves on the clearing floor. It keeps its last step so the
/// scene can draw between two steps on a screen faster than the simulation.
class Mover {
  Mover([double x = 0, double y = 0])
    : position = Vector2(x, y),
      _previous = Vector2(x, y);

  final Vector2 position;
  final Vector2 _previous;
  final Vector2 velocity = Vector2.zero();
  double age = 0;

  double xAt(double blend) => _previous.x + (position.x - _previous.x) * blend;
  double yAt(double blend) => _previous.y + (position.y - _previous.y) * blend;

  void _move(double dt) {
    _previous.setFrom(position);
    position.addScaled(velocity, dt);
    age += dt;
  }
}

class Shade extends Mover {
  Shade(super.x, super.y, {this.big = false, this.health = 1, this.speed = 0});

  static const double fadeTime = 0.32;

  final bool big;
  final double speed;
  int health;

  /// Bolts already on their way, so the lantern does not waste shots.
  int _incoming = 0;

  /// Counts down from [fadeTime] once banished. A fading shade is harmless.
  double fade = fadeTime;
  bool fading = false;

  /// Eases from 1 to 0 after a bolt lands.
  double hurt = 0;

  double get radius => big ? 0.72 : 0.4;
}

class Bolt extends Mover {
  Bolt(super.x, super.y, this._target);

  final Shade _target;
}

/// The whole game with no drawing in it. Positions are on the floor, x to the
/// right and y toward the viewer.
class Game {
  Game({this.seed}) {
    // The title shows a few shades pacing just outside the light.
    for (var i = 0; i < 11; i++) {
      final distance = 6 + (i * 0.61) % 1 * 1.8;
      final angle = i * 0.57 + (i * 0.37) % 1 * 0.3;
      shades.add(
        Shade(math.cos(angle) * distance, math.sin(angle) * distance)
          ..age = i * 1.7,
      );
    }
  }

  static const double arenaRadius = 9.4;
  static const double spawnRadius = 12.6;
  static const int gateCount = 14;
  static const int maxShades = 80;
  static const int maxBolts = 32;
  static const int maxEmbers = 100;
  static const int maxFlames = 3;
  static const int embersPerGrowth = 5;
  static const double emberLifetime = 30;
  static const double waveLength = 20;
  static const double keeperSpeed = 4.3;
  static const double _stepTime = 1 / 60;

  /// How long the light takes to die before the run can be started again.
  static const double dyingTime = 1.5;

  /// A fixed seed makes every run identical for the same inputs.
  final int? seed;

  /// Told about each moment worth showing, with where it happened.
  void Function(GameEvent event, Vector2 at)? onEvent;

  /// Where the keeper is asked to walk, at most one unit long.
  final Vector2 move = Vector2.zero();

  Mover keeper = Mover();
  final List<Shade> shades = [];
  final List<Bolt> bolts = [];
  final List<Mover> embers = [];

  Phase phase = Phase.title;
  int score = 0;
  int best = 0;
  int flames = maxFlames;
  int embersHeld = 0;
  int growths = 0;
  double time = 0;

  /// Seconds since the light died.
  double overTime = 0;

  /// Seconds of safety left after losing a flame.
  double safeTime = 0;

  math.Random _random = math.Random(0);
  double _pending = 0;
  double _untilSpawn = 0;
  double _untilBolt = 0;
  int _spawned = 0;

  // Reused by the steering loops, which run for every pair of shades.
  final Vector2 _steer = Vector2.zero();
  final Vector2 _away = Vector2.zero();

  int get wave => 1 + time ~/ waveLength;

  /// How far between the last step and the next the clock is, from 0 to 1.
  double get blend => _pending / _stepTime;

  bool get canRestart => phase == Phase.over && overTime >= dyingTime;

  Growth get lastGrowth => Growth.values[(growths - 1) % 3];

  int _growthsOf(Growth kind) => (growths + 2 - kind.index) ~/ 3;

  int get boltsPerShot => 1 + _growthsOf(Growth.moreBolts);

  /// Seconds between shots. More bolts at once take longer to gather, so each
  /// growth is a gentle step and the night always outgrows the lantern.
  double get boltInterval {
    final quick = math.pow(0.86, _growthsOf(Growth.fasterBolts));
    return (0.24 + 0.26 * quick) * (1 + 0.45 * (boltsPerShot - 1));
  }

  /// How far the lantern reaches, which is also how far it can aim. A lost
  /// flame draws it in.
  double get lightReach {
    final wider = 1 - math.pow(0.82, _growthsOf(Growth.widerLight));
    return (5 + 4 * wider) * (0.7 + 0.3 * flames / maxFlames);
  }

  void start() {
    _random = math.Random(seed ?? DateTime.now().microsecondsSinceEpoch);
    phase = Phase.playing;
    score = embersHeld = growths = _spawned = 0;
    time = overTime = safeTime = _pending = 0;
    _untilSpawn = 0.6;
    _untilBolt = 0.4;
    flames = maxFlames;
    keeper = Mover();
    move.setZero();
    bolts.clear();
    embers.clear();
    // Whatever was left on the floor dissolves as the lantern flares up.
    for (final shade in shades) {
      shade.fading = true;
    }
    onEvent?.call(GameEvent.began, keeper.position);
  }

  /// Runs as many fixed steps as [seconds] covers. A long stall is dropped
  /// instead of being caught up in one leap.
  void advance(double seconds) {
    _pending += math.min(seconds, 0.1);
    while (_pending >= _stepTime) {
      _pending -= _stepTime;
      step(_stepTime);
    }
  }

  void step(double dt) {
    switch (phase) {
      case Phase.title:
        for (final shade in shades) {
          shade.velocity
            ..setValues(-shade.position.y, shade.position.x)
            ..scale(0.04);
          shade._move(dt);
        }
      case Phase.playing:
        time += dt;
        safeTime = math.max(0, safeTime - dt);
        _walk(dt);
        _spawn(dt);
        _chase(dt);
        _shoot(dt);
        _fly(dt);
        _gather(dt);
        _touch();
      case Phase.over:
        overTime += dt;
        // The night closes in slowly over the last of the light.
        _chase(dt * 0.4);
    }
    for (var i = shades.length - 1; i >= 0; i--) {
      if (shades[i].fading) shades[i].fade -= dt;
      if (shades[i].fade <= 0) shades.removeAt(i);
    }
  }

  void _walk(double dt) {
    if (move.length2 > 1) move.normalize();
    final ease = 1 - math.exp(-14 * dt);
    keeper.velocity
      ..scale(1 - ease)
      ..addScaled(move, keeperSpeed * ease);
    keeper._move(dt);
    final distance = keeper.position.length;
    if (distance > arenaRadius) keeper.position.scale(arenaRadius / distance);
  }

  void _spawn(double dt) {
    _untilSpawn -= dt;
    if (_untilSpawn > 0) return;

    // Shades come in packs. Each wave brings bigger ones, closer together,
    // and ends with a short lull.
    final pack = 2 + wave ~/ 2;
    final lull = time % waveLength > waveLength - 3 ? 2.0 : 1.0;
    _untilSpawn = math.max(0.06, 0.9 * math.pow(0.77, wave - 1)) * pack * lull;

    // A pack comes in between two standing stones, never through one, and
    // never right on top of the keeper.
    var angle = (_random.nextInt(gateCount) + 0.5) * math.pi * 2 / gateCount;
    final toward = Vector2(math.cos(angle), math.sin(angle));
    if (toward.dot(keeper.position) > 4.5) angle += math.pi;

    final speed = math.min(3.9, 1.9 + 0.22 * (wave - 1));
    for (var i = 0; i < pack && shades.length < maxShades; i++) {
      _spawned++;
      final big = wave >= 3 && _spawned % math.max(6, 14 - wave) == 0;
      final distance = spawnRadius + i * 0.9;
      shades.add(
        Shade(
          math.cos(angle) * distance,
          math.sin(angle) * distance,
          big: big,
          health: big ? 2 + wave : 1,
          speed: speed * (big ? 0.62 : 0.88 + _random.nextDouble() * 0.24),
        ),
      );
    }
  }

  void _chase(double dt) {
    final ease = 1 - math.exp(-4.5 * dt);
    for (final shade in shades) {
      if (shade.fading) continue;

      // Outside the stones a shade heads for the middle, which brings it
      // through its gap before it turns on the keeper.
      final outside = shade.position.length > arenaRadius + 0.5;
      _steer.setZero();
      if (!outside) _steer.setFrom(keeper.position);
      _steer.sub(shade.position);
      final distance = math.max(0.001, _steer.length);
      _steer.scale(1 / distance);
      // Once the light is dead they gather in a ring and only watch.
      if (phase == Phase.over) _steer.scale((distance - 4.6).clamp(-1.0, 1.0));

      for (final other in shades) {
        if (other.fading || identical(other, shade)) continue;
        final room = (shade.radius + other.radius) * 1.35;
        _away
          ..setFrom(shade.position)
          ..sub(other.position);
        final gap = _away.length;
        if (gap >= room || gap == 0) continue;
        _steer.addScaled(_away, 1.5 * (1 - gap / room) / gap);
      }
      shade.velocity
        ..scale(1 - ease)
        ..addScaled(_steer, shade.speed * ease);
      shade.hurt = math.max(0, shade.hurt - dt * 5);
      shade._move(dt);
    }
  }

  void _shoot(double dt) {
    _untilBolt -= dt;
    if (_untilBolt > 0) return;
    // Stay ready while nothing is in reach, so the first shade to step into
    // the light is answered at once.
    _untilBolt = 0;
    for (var i = 0; i < boltsPerShot && bolts.length < maxBolts; i++) {
      final target = _nearestShade();
      if (target == null) return;
      target._incoming++;
      bolts.add(Bolt(keeper.position.x, keeper.position.y, target));
      _untilBolt = boltInterval;
    }
  }

  Shade? _nearestShade() {
    Shade? nearest;
    var nearestDistance = lightReach * lightReach;
    for (final shade in shades) {
      if (shade.fading || shade._incoming >= shade.health) continue;
      final distance = shade.position.distanceToSquared(keeper.position);
      if (distance >= nearestDistance) continue;
      nearest = shade;
      nearestDistance = distance;
    }
    return nearest;
  }

  void _fly(double dt) {
    for (var i = bolts.length - 1; i >= 0; i--) {
      final bolt = bolts[i];
      final target = bolt._target;
      bolt.velocity
        ..setFrom(target.position)
        ..sub(bolt.position);
      final distance = bolt.velocity.length;
      if (distance > target.radius) {
        bolt.velocity.scale(15 / distance);
        bolt._move(dt);
        continue;
      }
      bolts.removeAt(i);
      _strike(target);
    }
  }

  void _strike(Shade shade) {
    shade._incoming--;
    shade.health--;
    shade.hurt = 1;
    if (shade.health > 0) return;
    shade.fading = true;
    score++;
    for (var i = 0; i < (shade.big ? 3 : 1); i++) {
      if (embers.length >= maxEmbers) embers.removeAt(0);
      embers.add(Mover(shade.position.x + i * 0.4, shade.position.y));
    }
    onEvent?.call(GameEvent.banished, shade.position);
  }

  void _gather(double dt) {
    for (var i = embers.length - 1; i >= 0; i--) {
      final ember = embers[i];
      _steer
        ..setFrom(keeper.position)
        ..sub(ember.position);
      final distance = _steer.length;
      if (distance < 0.45) _collect();
      if (distance < 0.45 || ember.age > emberLifetime) {
        embers.removeAt(i);
        continue;
      }
      // Embers drift in when the keeper is close and settle again otherwise.
      const pull = 2.1;
      ember.velocity.scale(math.exp(-5 * dt));
      if (distance < pull) {
        final force = 14 + 40 * (1 - distance / pull);
        ember.velocity.addScaled(_steer, force * dt / distance);
      }
      ember._move(dt);
    }
  }

  void _collect() {
    if (++embersHeld < embersPerGrowth) return;
    embersHeld = 0;
    growths++;
    onEvent?.call(GameEvent.grew, keeper.position);
  }

  void _touch() {
    if (safeTime > 0) return;
    for (final shade in shades) {
      final reach = shade.radius + 0.3;
      final distance = shade.position.distanceToSquared(keeper.position);
      if (!shade.fading && distance < reach * reach) return _loseFlame();
    }
  }

  void _loseFlame() {
    flames--;
    safeTime = 1;
    // A pulse of light throws the nearby shades back.
    for (final shade in shades) {
      _away
        ..setFrom(shade.position)
        ..sub(keeper.position);
      final distance = _away.length;
      if (distance > 6.5 || distance == 0) continue;
      final push = (shade.big ? 14 : 24) * (1 - distance / 8);
      shade.velocity
        ..setFrom(_away)
        ..scale(push / distance);
    }
    if (flames > 0) return onEvent?.call(GameEvent.flameLost, keeper.position);

    // Bolts in the air go out with the lantern, so the score is final.
    bolts.clear();
    phase = Phase.over;
    keeper = Mover(keeper.position.x, keeper.position.y);
    move.setZero();
    best = math.max(best, score);
    onEvent?.call(GameEvent.lightDied, keeper.position);
  }
}
