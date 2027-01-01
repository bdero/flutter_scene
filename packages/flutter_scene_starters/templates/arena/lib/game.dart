import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

enum Phase { title, playing, over }

enum GameEvent {
  began,
  waveBegan,
  threw,
  banished,
  collected,
  grew,
  flameLost,
  lightDied,
}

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
  Shade(
    super.x,
    super.y, {
    this.big = false,
    this.health = 1,
    this.speed = 0,
    this.order = 0,
  });

  static const double fadeTime = 0.42;

  /// How long a shade falters at the edge of the light, and how long the rush
  /// that follows lasts.
  static const double falterTime = 0.45;
  static const double rushTime = 0.9;

  final bool big;
  final double speed;
  int health;

  /// Its place in the run, which keeps a crowd out of step.
  final int order;

  /// Seconds since it first met the light, or null before that.
  double? sinceLit;

  /// Bolts already on their way, so the lantern does not waste shots.
  int _incoming = 0;

  /// Counts down from [fadeTime] once banished. A fading shade is harmless.
  double fade = fadeTime;
  bool fading = false;

  /// Eases from 1 to 0 after a bolt lands.
  double hurt = 0;

  double get radius => big ? 0.72 : 0.4;

  /// How fast it moves right now. It surges and slackens like something
  /// alive, falters where the light begins, then commits.
  double get pace {
    final lit = sinceLit;
    if (lit != null && lit < falterTime) return speed * 0.12;
    final surge = 1 + 0.24 * math.sin(age * 4.2 + order * 1.7);
    if (lit == null) return speed * surge;
    final rush = math.max(0, 1 - (lit - falterTime) / rushTime);
    return speed * (surge + 0.55 * rush);
  }
}

/// What a banished shade leaves. Once the keeper is near it is caught, draws
/// back for a breath and then flies to the lantern, and nothing lets it go.
class Ember extends Mover {
  Ember(super.x, super.y);

  /// Seconds since it was caught, or null before that.
  double? sinceCaught;

  /// How long it draws back first. Those caught together leave one after
  /// another, so they land as a run and not as one.
  double wait = 0;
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
        Shade(math.cos(angle) * distance, math.sin(angle) * distance, order: i)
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

  /// How long after an ember the next still counts as the same run of them.
  static const double chainTime = 1.1;
  static const double waveLength = 20;
  static const double keeperSpeed = 4.3;
  static const double _stepTime = 1 / 60;

  /// How long the light takes to die before the run can be started again.
  static const double dyingTime = 1.5;

  /// A fixed seed makes every run identical for the same inputs.
  int? seed;

  /// Told about each moment worth showing, with where it happened.
  void Function(GameEvent event, Vector2 at)? onEvent;

  /// Where the keeper is asked to walk, at most one unit long.
  final Vector2 move = Vector2.zero();

  Mover keeper = Mover();
  final List<Shade> shades = [];
  final List<Bolt> bolts = [];
  final List<Ember> embers = [];

  Phase phase = Phase.title;
  int score = 0;
  int best = 0;
  bool isNewBest = false;
  int flames = maxFlames;
  int embersHeld = 0;

  /// How many embers have been taken in quick succession, 0 once the run of
  /// them is over. It has the new count when [GameEvent.collected] is told.
  int chain = 0;
  double _sinceTaken = 0;

  /// The shade that went out last, for whoever hears [GameEvent.banished].
  Shade? lastBanished;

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
  int _announced = 0;

  // Reused by the steering loops, which run for every pair of shades.
  final Vector2 _steer = Vector2.zero();
  final Vector2 _away = Vector2.zero();

  int get wave => 1 + time ~/ waveLength;

  /// How far between the last step and the next the clock is, from 0 to 1.
  double get blend => _pending / _stepTime;

  bool get canRestart => phase == Phase.over && overTime >= dyingTime;

  /// What the last growth brought, for whoever hears [GameEvent.grew].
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

  void start({int? seed}) {
    this.seed = seed ?? this.seed;
    _random = math.Random(this.seed ?? DateTime.now().microsecondsSinceEpoch);
    phase = Phase.playing;
    score = embersHeld = chain = growths = _spawned = _announced = 0;
    isNewBest = false;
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

  /// Moves a run on to the start of [wave] with the lantern grown [growths]
  /// times, for tools and tests that need a late moment at once.
  void skipTo({required int wave, required int growths}) {
    time = (wave - 1) * waveLength;
    this.growths = growths;
    _announced = wave - 1;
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
        if (wave > _announced) {
          _announced = wave;
          onEvent?.call(GameEvent.waveBegan, keeper.position);
        }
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
          order: _spawned,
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
      final lit = shade.sinceLit;
      if (lit != null) shade.sinceLit = lit + dt;
      if (lit == null && distance < lightReach + 0.7) shade.sinceLit = 0;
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
        ..addScaled(_steer, shade.pace * ease);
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
      if (target == null) break;
      target._incoming++;
      bolts.add(Bolt(keeper.position.x, keeper.position.y, target));
      _untilBolt = boltInterval;
    }
    if (_untilBolt > 0) onEvent?.call(GameEvent.threw, keeper.position);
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
      // It hops out sideways and settles before the keeper can draw it in.
      final angle = _random.nextDouble() * math.pi * 2;
      final ember = Ember(shade.position.x, shade.position.y);
      ember.velocity
        ..setValues(math.cos(angle), math.sin(angle))
        ..scale(3.4);
      embers.add(ember);
    }
    lastBanished = shade;
    onEvent?.call(GameEvent.banished, shade.position);
  }

  void _gather(double dt) {
    _sinceTaken += dt;
    if (_sinceTaken > chainTime) chain = 0;
    for (var i = embers.length - 1; i >= 0; i--) {
      final ember = embers[i];
      _steer
        ..setFrom(keeper.position)
        ..sub(ember.position);
      final distance = _steer.length;
      if (distance < 0.45) {
        embers.removeAt(i);
        _collect(ember);
        continue;
      }
      final caught = ember.sinceCaught;
      if (caught == null) {
        if (ember.age > emberLifetime) {
          embers.removeAt(i);
          continue;
        }
        ember.velocity.scale(math.exp(-5 * dt));
        if (distance < 2.1 && ember.age > 0.35) {
          final before = embers.where((other) => other.sinceCaught != null);
          ember
            ..wait = 0.13 + math.min(0.3, 0.06 * before.length)
            ..sinceCaught = 0;
        }
      } else {
        ember.sinceCaught = caught + dt;
        final flown = caught - ember.wait;
        // Back a little, then in ever faster, along a path that starts aslant.
        final pace = flown < 0 ? -1.5 : math.min(20.0, 3 + 38 * flown);
        final slant = flown < 0 ? 0 : 0.8 * math.max(0, 1 - flown / 0.2);
        _away.setValues(-_steer.y, _steer.x);
        _steer
          ..addScaled(_away, slant.toDouble())
          ..scale(pace / math.max(0.001, _steer.length));
        final ease = 1 - math.exp(-22 * dt);
        ember.velocity
          ..scale(1 - ease)
          ..addScaled(_steer, ease);
      }
      ember._move(dt);
    }
  }

  void _collect(Ember ember) {
    chain++;
    _sinceTaken = 0;
    onEvent?.call(GameEvent.collected, ember.position);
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
    chain = 0;
    phase = Phase.over;
    keeper = Mover(keeper.position.x, keeper.position.y);
    move.setZero();
    isNewBest = score > best;
    best = math.max(best, score);
    onEvent?.call(GameEvent.lightDied, keeper.position);
  }
}
