// The web runner cannot read a file outside test/, and the simulation is
// plain Dart, so the VM covers it.
@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// The template is copied into apps, so no package holds it.
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/arena/lib/shell.dart';

const double _step = 1 / 60;

/// Runs [game] until [done] or [seconds] of play, steering with [steer].
void _run(
  Game game, {
  double seconds = 600,
  bool Function()? done,
  void Function()? steer,
}) {
  for (var i = 0; i < seconds * 60; i++) {
    if (done?.call() ?? false) return;
    steer?.call();
    game.step(_step);
  }
}

void _runToOver(Game game) => _run(game, done: () => game.phase == Phase.over);

/// Walks a circle around the middle of the clearing.
void _circle(Game game) {
  final at = game.keeper.position;
  final angle = math.atan2(at.y, at.x) + 0.75;
  game.move
    ..setValues(math.cos(angle) * 4.8, math.sin(angle) * 4.8)
    ..sub(at)
    ..normalize();
}

List<Object> _snapshot(Game game) => [
  game.phase,
  game.score,
  game.time,
  game.flames,
  game.growths,
  game.keeper.position.x,
  game.keeper.position.y,
  for (final shade in game.shades) ...[shade.position.x, shade.position.y],
  for (final ember in game.embers) ...[ember.position.x, ember.position.y],
];

/// Storage held in memory, which can be told to fail.
class _FakeStore implements Store {
  _FakeStore([Map<String, Object?>? saved]) : saved = saved ?? {};

  final Map<String, Object?> saved;
  bool broken = false;

  @override
  Future<Map<String, Object?>> read() async =>
      broken ? throw StateError('no storage') : {...saved};

  @override
  Future<void> write(String key, Object value) async =>
      broken ? throw StateError('no storage') : saved[key] = value;
}

void main() {
  test('the title waits, a run plays, the light dies and relights', () {
    final events = <GameEvent>[];
    final game = Game(seed: 1)..onEvent = (event, _) => events.add(event);
    expect(game.phase, Phase.title);
    expect(game.shades, isNotEmpty);

    _run(game, seconds: 5);
    expect(game.phase, Phase.title);
    expect(game.time, 0);

    game.start();
    expect(game.phase, Phase.playing);
    expect(events, [GameEvent.began]);
    game.step(_step);
    expect(events.last, GameEvent.waveBegan);
    _runToOver(game);
    expect(game.phase, Phase.over);
    expect(events.last, GameEvent.lightDied);

    final score = game.score;
    expect(game.canRestart, isFalse);
    _run(game, seconds: Game.dyingTime + 0.1);
    expect(game.score, score);
    expect(game.best, score);
    expect(game.canRestart, isTrue);

    game.start();
    expect(game.phase, Phase.playing);
    expect(game.score, 0);
    expect(game.flames, Game.maxFlames);
    expect(game.time, 0);
    expect(game.growths, 0);
    expect(game.embers, isEmpty);
  });

  test('banishing a shade scores one and leaves an ember', () {
    final game = Game(seed: 2)..start();
    _run(game, done: () => game.score == 1);
    expect(game.score, 1);
    expect(game.embers, hasLength(1));
    expect(game.time, greaterThan(1));
  });

  test('the best score survives a worse run', () {
    final game = Game(seed: 3)..start();
    _run(
      game,
      done: () => game.phase == Phase.over,
      steer: () => _circle(game),
    );
    final first = game.score;
    expect(first, greaterThan(0));
    expect(game.best, first);
    expect(game.isNewBest, isTrue);

    // The same seed and no steering at all banishes a different number.
    game.start();
    _runToOver(game);
    expect(game.best, math.max(first, game.score));
    expect(game.isNewBest, game.score > first);
  });

  test('each touch costs a flame and buys a second of safety', () {
    final game = Game(seed: 4)..start();
    final losses = <double>[];
    var flames = game.flames;
    _run(
      game,
      done: () {
        if (game.flames < flames) losses.add(game.time);
        flames = game.flames;
        return game.phase == Phase.over;
      },
    );
    expect(losses, hasLength(Game.maxFlames));
    expect(losses[1] - losses[0], greaterThanOrEqualTo(0.99));
    expect(losses[2] - losses[1], greaterThanOrEqualTo(0.99));
  });

  test('losing a flame draws the light in', () {
    final game = Game(seed: 4)..start();
    final full = game.lightReach;
    _run(game, done: () => game.flames == 2);
    expect(game.growths, 0);
    expect(game.lightReach, lessThan(full));
  });

  test('five embers grow the lantern in a repeating order', () {
    final game = Game(seed: 5)..start();
    final interval = game.boltInterval;
    final reach = game.lightReach;
    final order = <Growth>[];

    void collectFive() {
      final before = game.growths;
      for (var i = 0; i < Game.embersPerGrowth; i++) {
        final at = game.keeper.position;
        game.embers.add(Ember(at.x, at.y));
      }
      game.step(_step);
      expect(game.growths, before + 1);
      order.add(game.lastGrowth);
    }

    collectFive();
    expect(game.boltInterval, lessThan(interval));
    expect(game.boltsPerShot, 1);
    collectFive();
    expect(game.boltsPerShot, 2);
    expect(game.lightReach, reach);
    collectFive();
    expect(game.lightReach, greaterThan(reach));
    collectFive();
    expect(order, [...Growth.values, Growth.values.first]);
  });

  group('embers', () {
    /// A run with no shades in it and [count] embers near the keeper.
    Game scatter(int count, {double away = 1.5}) {
      final game = Game(seed: 5)..start();
      for (var i = 0; i < count; i++) {
        final angle = i * math.pi * 2 / count;
        game.embers.add(
          Ember(math.cos(angle) * away, math.sin(angle) * away)..age = 1,
        );
      }
      return game;
    }

    test('taken in quick succession count up, and a pause ends the run', () {
      final game = scatter(4);
      final counts = <int>[];
      final times = <double>[];
      game.onEvent = (event, _) {
        if (event != GameEvent.collected) return;
        counts.add(game.chain);
        times.add(game.time);
      };
      _run(game, seconds: 1);
      expect(counts, [1, 2, 3, 4]);
      // They land one after another, never as one.
      for (var i = 1; i < times.length; i++) {
        expect(times[i], greaterThan(times[i - 1]));
      }
      expect(game.chain, 4);
      _run(game, seconds: Game.chainTime);
      expect(game.chain, 0);

      game.embers.add(Ember(0, 0));
      game.step(_step);
      expect(counts.last, 1);
    });

    test('draw back first, then reach a keeper who walks away', () {
      final game = scatter(1);
      game.step(_step);
      final ember = game.embers.single;
      expect(ember.sinceCaught, isNotNull);
      _run(game, seconds: 0.08);
      expect(ember.position.length, greaterThan(1.5));
      _run(
        game,
        seconds: 1,
        steer: () => game.move.setValues(-1, 0),
        done: () => game.embers.isEmpty,
      );
      expect(game.embers, isEmpty);
      expect(game.embersHeld, 1);
    });

    test('out of reach are left to burn out', () {
      final game = scatter(1, away: 4);
      _run(game, seconds: 1);
      expect(game.embers.single.sinceCaught, isNull);
      game.embers.single.age = Game.emberLifetime;
      _run(game, seconds: 0.1);
      expect(game.embers, isEmpty);
      expect(game.embersHeld, 0);
    });
  });

  test('later waves bring more, faster and larger shades', () {
    final game = Game(seed: 6)..start();
    final seen = <Shade>{};
    final arrivals = <int, List<Shade>>{};
    final largeHealth = <int>[];
    _run(
      game,
      seconds: Game.waveLength * 5,
      steer: () {
        // Safety for the whole run keeps every wave comparable.
        game.safeTime = 1;
        for (final shade in game.shades) {
          if (shade.fading || !seen.add(shade)) continue;
          arrivals.putIfAbsent(game.wave, () => []).add(shade);
          if (shade.big) largeHealth.add(shade.health);
        }
      },
    );
    double pace(int wave) {
      final small = arrivals[wave]!.where((shade) => !shade.big);
      return small.map((shade) => shade.speed).reduce((a, b) => a + b) /
          small.length;
    }

    expect(arrivals[5]!.length, greaterThan(arrivals[1]!.length * 1.5));
    expect(pace(5), greaterThan(pace(1) * 1.2));
    expect(arrivals[1]!.any((shade) => shade.big), isFalse);
    final large = arrivals[5]!.firstWhere((shade) => shade.big);
    expect(largeHealth, everyElement(greaterThan(2)));
    expect(large.speed, lessThan(pace(5)));
  });

  test('the crowd stays within its cap and the keeper within the stones', () {
    final game = Game(seed: 7)..start();
    var most = 0;
    _run(
      game,
      seconds: 240,
      steer: () {
        game.safeTime = 1;
        game.move.setValues(1, 0.4);
        most = math.max(most, game.shades.length);
      },
    );
    expect(most, lessThanOrEqualTo(Game.maxShades));
    expect(game.bolts.length, lessThanOrEqualTo(Game.maxBolts));
    expect(game.embers.length, lessThanOrEqualTo(Game.maxEmbers));
    expect(
      game.keeper.position.length,
      lessThanOrEqualTo(Game.arenaRadius + 1e-3),
    );
  });

  test('the keeper follows the movement vector and stops with it', () {
    final game = Game(seed: 8)..start();
    game.move.setFrom(Vector2(3, 0));
    _run(game, seconds: 1);
    expect(game.keeper.position.x, greaterThan(3));
    expect(game.keeper.position.x, lessThan(Game.keeperSpeed + 0.01));
    expect(game.keeper.position.y, 0);
    game.move.setZero();
    _run(game, seconds: 0.5);
    expect(game.keeper.velocity.length, lessThan(0.05));
  });

  test('the same seed and inputs replay to the same state', () {
    Game play(int seed) {
      final game = Game(seed: seed)..start();
      _run(game, seconds: 45, steer: () => _circle(game));
      return game;
    }

    expect(_snapshot(play(9)), _snapshot(play(9)));
    expect(_snapshot(play(9)), isNot(_snapshot(play(10))));
  });

  test('advance runs fixed steps and drops a long stall', () {
    final whole = Game(seed: 11)..start();
    final split = Game(seed: 11)..start();
    whole.advance(4.5 * _step);
    split
      ..advance(2.25 * _step)
      ..advance(2.25 * _step);
    expect(split.time, closeTo(whole.time, 1e-9));
    expect(split.time, closeTo(4 * _step, 1e-9));

    whole.advance(30);
    expect(whole.time, lessThan(0.2));
  });

  test('a run is the same at any frame rate, so quality never changes it', () {
    // Low quality on a weak device and high on a strong one differ only in
    // how the same seconds are cut into frames.
    Game play(int framesPerSecond) {
      final game = Game(seed: 12)..start();
      final frame = 60 ~/ framesPerSecond;
      for (var step = 0; step < 60 * 40; step += frame) {
        // Input changes every tenth of a second in both.
        if (step % 6 == 0) _circle(game);
        // A hair over, so rounding never leaves a step for the next frame.
        game.advance(frame * _step + 1e-9);
      }
      return game;
    }

    final low = play(20);
    expect(low.score, greaterThan(10));
    expect(_snapshot(low), _snapshot(play(60)));
    expect(_snapshot(low), _snapshot(play(30)));
  });

  test('shades falter where the light begins and then rush', () {
    final game = Game(seed: 13)..start();
    _run(game, done: () => game.shades.any((shade) => shade.sinceLit == 0));
    final shade = game.shades.firstWhere((shade) => shade.sinceLit == 0);
    expect(shade.pace, lessThan(shade.speed * 0.2));
    shade.sinceLit = Shade.falterTime + 0.01;
    expect(shade.pace, greaterThan(shade.speed * 1.2));
  });

  test('skipping on lands in the asked wave with the lantern grown', () {
    final game = Game()
      ..start(seed: 7)
      ..skipTo(wave: 5, growths: 6)
      ..step(_step);
    expect(game.wave, 5);
    expect(game.boltsPerShot, 3);
  });

  group('settings', () {
    test('are written as they change and read back', () async {
      final store = _FakeStore();
      Settings(store)
        ..quality = RenderQualityTier.low
        ..frameRate = 30
        ..haptics = false
        ..hintSeen = true
        ..best = 41;
      await pumpEventQueue();

      final later = Settings(store);
      expect(later.quality, isNull);
      await later.load();
      expect(later.quality, RenderQualityTier.low);
      expect(later.frameRate, 30);
      expect(later.haptics, isFalse);
      expect(later.hintSeen, isTrue);
      expect(later.best, 41);

      later
        ..quality = null
        ..frameRate = null;
      await pumpEventQueue();
      final reset = Settings(store);
      await reset.load();
      expect(reset.quality, isNull);
      expect(reset.frameRate, isNull);
    });

    test('keep the best score, whichever arrives last', () async {
      final store = _FakeStore({'best': 20});
      final settings = Settings(store)..best = 35;
      await settings.load();
      expect(settings.best, 35);
      settings.best = 10;
      expect(settings.best, 35);
      await pumpEventQueue();
      expect(store.saved['best'], 35);
    });

    test('ignore saved values that make no sense', () async {
      final settings = Settings(
        _FakeStore({'quality': 'ultra', 'frameRate': 'fast', 'best': true}),
      );
      await settings.load();
      expect(settings.quality, isNull);
      expect(settings.frameRate, isNull);
      expect(settings.best, 0);
    });

    test('work without storage', () async {
      final settings = Settings(_FakeStore()..broken = true);
      await settings.load();
      settings.haptics = false;
      await pumpEventQueue();
      expect(settings.haptics, isFalse);
    });
  });
}
