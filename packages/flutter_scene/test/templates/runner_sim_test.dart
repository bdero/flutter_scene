// The web runner cannot read a file outside test/, and the simulation is
// plain Dart, so the VM covers it.
@TestOn('vm')
library;

import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:flutter_test/flutter_test.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/shell.dart';

const _frame = 1 / 60;

/// The lanes [obstacle] stands in.
Iterable<int> _lanesOf(Obstacle obstacle) => [-1, 0, 1].where(
  (lane) =>
      (lane * SundownRun.laneWidth - obstacle.x).abs() <
      obstacle.kind.halfWidth,
);

/// Steers around the next row of rocks the way a careful player would.
void _steer(SundownRun run) {
  Obstacle? next;
  for (final obstacle in run.obstacles) {
    if (obstacle.at < run.distance - 0.9) continue;
    if (next == null || obstacle.at < next.at) next = obstacle;
  }
  if (next == null) return;
  final gap = next.at - run.distance;
  if (gap > run.speed * 1.2) return;
  final tall = <int>{};
  final low = <int>{};
  for (final obstacle in run.obstacles) {
    if (obstacle.at != next.at) continue;
    (obstacle.kind == ObstacleKind.low ? low : tall).addAll(_lanesOf(obstacle));
  }
  int cost(int lane) =>
      (tall.contains(lane) ? 100 : 0) +
      (low.contains(lane) ? 10 : 0) +
      (lane - run.lane).abs();
  final goal = ([-1, 0, 1]..sort((a, b) => cost(a) - cost(b))).first;
  if (goal < run.lane) return run.left();
  if (goal > run.lane) return run.right();
  if (low.contains(run.lane) && gap > 0 && gap < run.speed * 0.27) run.jump();
}

/// Plays without steering until the run ends.
void _runIntoRock(SundownRun run) {
  for (var i = 0; i < 60 * 120 && run.phase == Phase.playing; i++) {
    run.advance(_frame);
  }
}

void main() {
  test('shows the track on the title without moving', () {
    final run = SundownRun(seed: 3);
    run.advance(1);
    expect(run.phase, Phase.title);
    expect(run.distance, 0);
    expect(run.obstacles, isNotEmpty);
    expect(run.track, isNotEmpty);
  });

  test('ignores input outside of play', () {
    final run = SundownRun()
      ..right()
      ..jump();
    expect(run.lane, 0);
    run.start();
    run.advance(_frame);
    expect(run.grounded, isTrue);
  });

  test('scores distance and a bonus for each shard', () {
    final run = SundownRun()..start();
    // The opening line of shards lies in the middle lane.
    while (run.distance < 30) {
      run.advance(_frame);
    }
    expect(run.shards, 5);
    expect(run.score, run.distance.floor() + 5 * SundownRun.shardBonus);
  });

  test('changes lanes smoothly and stays on the track', () {
    final run = SundownRun()..start();
    run
      ..right()
      ..right();
    expect(run.lane, 1);
    run.advance(_frame);
    expect(run.x, inExclusiveRange(0, SundownRun.laneWidth));
    for (var i = 0; i < 30; i++) {
      run.advance(_frame);
    }
    expect(run.x, closeTo(SundownRun.laneWidth, 0.05));
  });

  test('crouches for a moment before it leaves the ground', () {
    final run = SundownRun()..start();
    run
      ..jump()
      ..advance(0.03);
    expect(run.windup, inExclusiveRange(0, 1));
    expect(run.grounded, isTrue);
    run.advance(0.05);
    expect(run.grounded, isFalse);
  });

  test('a streak grows with each shard and ends at a miss', () {
    final run = SundownRun()..start();
    while (run.distance < 24.5) {
      run.advance(_frame);
    }
    expect(run.streak, 5);
    // Step out of the line of a shard that is still to come.
    final next = run.track.firstWhere((shard) => !shard.taken);
    while (run.phase == Phase.playing && run.distance < next.position.z + 2) {
      if ((run.lane * SundownRun.laneWidth - next.position.x).abs() < 1) {
        run.lane == 1 ? run.left() : run.right();
      }
      run.advance(_frame);
    }
    expect(run.streak, 0);
    expect(run.longestStreak, 5);
  });

  test('jumps high enough to clear a low rock and lands', () {
    final run = SundownRun()..start();
    run.jump();
    var peak = 0.0;
    for (var i = 0; i < 60; i++) {
      run.advance(_frame);
      if (run.height > peak) peak = run.height;
    }
    expect(peak, greaterThan(ObstacleKind.low.clearance));
    expect(run.grounded, isTrue);
  });

  test('ends at a rock and keeps the best score', () {
    final run = SundownRun(seed: 2)..start();
    _runIntoRock(run);
    expect(run.phase, Phase.over);
    expect(run.bestScore, run.score);
    expect(run.newBest, isTrue);
    expect(run.bestDistance, run.distance);

    final score = run.score;
    for (var i = 0; i < 90; i++) {
      run.advance(_frame);
    }
    expect(run.score, score);
  });

  test('restarts on a new track and remembers the best score', () {
    final run = SundownRun(seed: 2)..start();
    _runIntoRock(run);
    final best = run.bestScore;
    run.start();
    expect(run.phase, Phase.playing);
    expect(run.seed, 3);
    expect(run.score, 0);
    expect(run.speed, SundownRun.startSpeed);
    expect(run.bestScore, best);
  });

  test('speeds up over two minutes and then holds', () {
    expect(SundownRun.speedAt(0), SundownRun.startSpeed);
    var last = SundownRun.speedAt(0);
    for (var t = 10; t <= 120; t += 10) {
      final speed = SundownRun.speedAt(t.toDouble());
      expect(speed, greaterThan(last));
      last = speed;
    }
    expect(last, SundownRun.topSpeed);
    expect(SundownRun.speedAt(500), SundownRun.topSpeed);
  });

  test('every seed can be survived past top speed', () {
    for (var seed = 0; seed < 25; seed++) {
      final run = SundownRun(seed: seed)..start();
      while (run.phase == Phase.playing && run.time < 150) {
        _steer(run);
        run.advance(_frame);
      }
      expect(run.phase, Phase.playing, reason: 'seed $seed');
      expect(run.difficulty, 1);
    }
  });

  test('every row leaves a lane that is clear or can be jumped', () {
    for (var seed = 0; seed < 200; seed++) {
      final tall = <double, Set<int>>{};
      for (final obstacle in SundownRun(seed: seed).obstacles) {
        if (obstacle.kind == ObstacleKind.low) continue;
        (tall[obstacle.at] ??= {}).addAll(_lanesOf(obstacle));
      }
      for (final lanes in tall.values) {
        expect(lanes.length, lessThan(3), reason: 'seed $seed');
      }
    }
  });

  test('recycles the track instead of growing', () {
    final run = SundownRun(seed: 9)..start();
    var most = 0;
    while (run.phase == Phase.playing && run.time < 60) {
      _steer(run);
      run.advance(_frame);
      final count = run.obstacles.length + run.track.length;
      if (count > most) most = count;
    }
    expect(run.phase, Phase.playing);
    expect(most, lessThan(160));
  });

  test('the same seed and inputs replay to the same state', () {
    List<Object> play() {
      final run = SundownRun(seed: 77)..start();
      for (var i = 0; i < 60 * 40; i++) {
        _steer(run);
        run.advance(_frame);
      }
      return [
        run.phase,
        run.distance,
        run.x,
        run.height,
        run.shards,
        run.score,
        for (final obstacle in run.obstacles) ...[obstacle.x, obstacle.at],
      ];
    }

    expect(play(), play());
  });

  // The view may draw at any rate and any quality. The run must not notice.
  test('a slow device and a fast one play the same run', () {
    List<Object> play(int framesPerInput) {
      final run = SundownRun(seed: 12)..start();
      for (var i = 0; i < 30 * 45; i++) {
        _steer(run);
        for (var frame = 0; frame < framesPerInput; frame++) {
          run.advance(1 / 30 / framesPerInput);
        }
      }
      return [run.phase, run.shards, run.lane, run.distance.toStringAsFixed(3)];
    }

    expect(play(1), play(2));
    expect(play(1), play(4));
  });

  test('skips ahead at the speed a runner has by then', () {
    final run = SundownRun(seed: 4)..start(from: 900);
    expect(run.distance, closeTo(900, 1));
    expect(run.speed, greaterThan(SundownRun.startSpeed + 5));
    expect(run.obstacles.first.at, greaterThan(930));
  });

  test('different seeds lay different tracks', () {
    List<double> rows(int seed) => [
      for (final obstacle in SundownRun(seed: seed).obstacles) ...[
        obstacle.x,
        obstacle.at,
      ],
    ];
    expect(rows(1), isNot(rows(2)));
  });

  group('settings', () {
    test('start at defaults that let the engine choose', () async {
      final settings = Settings(_FakeStore({}));
      await settings.load();
      expect(settings.quality, isNull);
      expect(settings.frameRate, isNull);
      expect(settings.haptics, isTrue);
      expect(settings.bestScore, 0);
    });

    test('come back as they were saved', () async {
      final store = _FakeStore({});
      Settings(store).update((settings) {
        settings
          ..quality = RenderQualityTier.low
          ..frameRate = 30
          ..haptics = false
          ..knowsJump = true
          ..bestScore = 420
          ..bestDistance = 210.5;
      });
      final again = Settings(store);
      await again.load();
      expect(again.quality, RenderQualityTier.low);
      expect(again.frameRate, 30);
      expect(again.haptics, isFalse);
      expect(again.knowsJump, isTrue);
      expect(again.knowsSides, isFalse);
      expect(again.bestScore, 420);
      expect(again.bestDistance, 210.5);
    });

    test('save only what changed and tell the screens', () {
      final store = _FakeStore({});
      final settings = Settings(store);
      var told = 0;
      settings
        ..addListener(() => told++)
        ..update((settings) => settings.haptics = false);
      expect(store.values, {'haptics': false});
      expect(told, 1);
    });

    test('a best set while storage was opening is not lost', () async {
      final settings = Settings(_FakeStore({'bestScore': 100}));
      final loading = settings.load();
      settings.bestScore = 300;
      await loading;
      expect(settings.bestScore, 300);
    });

    test('broken storage leaves a working game', () async {
      final settings = Settings(_FakeStore({}, broken: true));
      await settings.load();
      settings.update((settings) => settings.bestScore = 50);
      await Future<void>.delayed(Duration.zero);
      expect(settings.bestScore, 50);
    });

    test('nonsense in storage is ignored', () async {
      final settings = Settings(
        _FakeStore({'quality': 'ultra', 'frameRate': -4}),
      );
      await settings.load();
      expect(settings.quality, isNull);
      expect(settings.frameRate, isNull);
    });
  });
}

class _FakeStore implements Store {
  _FakeStore(this.values, {this.broken = false});

  final Map<String, Object?> values;
  final bool broken;

  @override
  Future<Map<String, Object?>> load() async {
    if (broken) throw StateError('no disk');
    return Map.of(values);
  }

  @override
  Future<void> save(String key, Object value) async {
    if (broken) throw StateError('no disk');
    values[key] = value;
  }
}
