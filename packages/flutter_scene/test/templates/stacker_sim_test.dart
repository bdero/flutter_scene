// The web runner cannot read a file outside test/, and the simulation is
// plain Dart, so the VM covers it.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/game.dart';

/// Steps until the sliding slab is [distance] off center, give or take a step.
void slideTo(Game game, double distance) {
  for (var i = 0; i < 2400; i++) {
    if ((game.offset - distance).abs() < 0.035) return;
    game.step(Game.fixedStep);
  }
  fail('The slab never came within reach of $distance');
}

void dropAt(Game game, double distance) {
  slideTo(game, distance);
  game.drop();
}

void main() {
  test('a press begins, ends in a miss, and begins again', () {
    final game = Game();
    expect(game.phase, Phase.title);
    expect(game.sliding, isNull);
    game.press();
    expect(game.phase, Phase.playing);
    expect(game.sliding, isNotNull);

    // The slab starts at the far end of its travel, clear of the cairn.
    game.press();
    expect(game.phase, Phase.over);
    expect(game.score, 0);
    expect(game.shards, hasLength(1));

    game.press();
    expect(game.phase, Phase.over, reason: 'a late drop must not restart');
    for (var i = 0; i < 120; i++) {
      game.step(Game.fixedStep);
    }
    game.press();
    expect(game.phase, Phase.playing);
    expect(game.slabs, hasLength(3));
    expect(game.shards, isEmpty);
  });

  test('a perfect drop snaps into place and costs nothing', () {
    final game = Game()..start();
    final below = game.top;
    dropAt(game, 0.05);
    expect(game.score, 1);
    expect(game.lastPerfect, isTrue);
    expect(game.top.x, below.x);
    expect(game.top.width, below.width);
    expect(game.top.bottom, below.top);
    expect(game.shards, isEmpty);
  });

  test('an overhang is sliced off and the rest carries on', () {
    final game = Game()..start();
    slideTo(game, 0.8);
    final distance = game.offset;
    game.drop();
    expect(game.score, 1);
    expect(game.lastPerfect, isFalse);
    expect(game.top.width, closeTo(Game.fullSize - distance, 1e-9));
    expect(game.top.depth, Game.fullSize);
    expect(game.top.x, closeTo(distance / 2, 1e-9));
    final shard = game.shards.single;
    expect(shard.shape.width, closeTo(distance, 1e-9));
    expect(shard.velocity.x, greaterThan(0));
    // The offcut and the slab that stayed meet at the cut.
    expect(
      shard.shape.x - shard.shape.width / 2,
      closeTo(game.top.x + game.top.width / 2, 1e-9),
    );
  });

  test('slabs take turns along each axis', () {
    final game = Game()..start();
    expect(game.slidesAlongX, isTrue);
    dropAt(game, 0);
    expect(game.slidesAlongX, isFalse);
    dropAt(game, 0.5);
    expect(game.top.width, Game.fullSize);
    expect(game.top.depth, lessThan(Game.fullSize));
  });

  test('a streak grows the slab back, never past full size', () {
    final game = Game()..start();
    dropAt(game, 0.5);
    dropAt(game, 0.5);
    final width = game.top.width;
    dropAt(game, 0);
    dropAt(game, 0);
    expect(game.top.width, width);
    dropAt(game, 0);
    expect(game.top.width, closeTo(width + Game.growth, 1e-9));
    for (var i = 0; i < 20; i++) {
      dropAt(game, 0);
    }
    expect(game.top.width, Game.fullSize);
    expect(game.top.depth, Game.fullSize);
  });

  test('the slide speeds up and tightens with height', () {
    final game = Game()..start();
    final speed = game.speed;
    final reach = game.reach;
    for (var i = 0; i < 30; i++) {
      dropAt(game, 0);
    }
    expect(game.speed, greaterThan(speed * 1.5));
    expect(game.reach, lessThan(reach));
    expect(
      game.reach,
      greaterThan(Game.fullSize),
      reason: 'the slab must always clear the cairn at the ends',
    );
  });

  test('the best score outlives a worse run', () {
    final game = Game()..start();
    dropAt(game, 0);
    dropAt(game, 0);
    dropAt(game, game.reach);
    expect(game.phase, Phase.over);
    expect(game.best, 2);
    expect(game.isNewBest, isTrue);
    game.start();
    game.drop();
    expect(game.phase, Phase.over);
    expect(game.best, 2);
    expect(game.isNewBest, isFalse);
  });

  test('time slows when a run ends, then recovers', () {
    final game = Game()..start();
    expect(game.timeScale, 1);
    game.drop();
    expect(game.timeScale, lessThan(0.3));
    for (var i = 0; i < 240; i++) {
      game.step(Game.fixedStep);
    }
    expect(game.timeScale, 1);
  });

  test('falling pieces are capped and cleaned up', () {
    final game = Game()..start();
    for (var i = 0; i < 12; i++) {
      dropAt(game, 0.2);
      expect(game.shards.length, lessThanOrEqualTo(Game.maxShards));
    }
    for (var i = 0; i < 600; i++) {
      game.step(Game.fixedStep);
    }
    expect(game.shards, isEmpty);
  });

  test('the same seed and drops replay to the same cairn', () {
    List<Object> play(int seed) {
      final game = Game(seed: seed)..start();
      for (var i = 1; i <= 2000 && game.phase == Phase.playing; i++) {
        game.step(Game.fixedStep);
        if (i % 165 == 0) game.drop();
      }
      return [
        game.phase,
        game.score,
        game.offset,
        for (final slab in game.slabs) ...[
          slab.x,
          slab.z,
          slab.width,
          slab.depth,
          slab.height,
        ],
        for (final shard in game.shards) ...[shard.angle, shard.position.y],
      ];
    }

    expect(play(3), play(3));
    expect(play(3), isNot(play(4)));
  });

  test('frames of any length advance the same fixed steps', () {
    final smooth = Game()..start();
    final uneven = Game()..start();
    for (var i = 0; i < 60; i++) {
      smooth.advance(1 / 60);
    }
    for (var i = 0; i < 20; i++) {
      uneven
        ..advance(1 / 30)
        ..advance(1 / 60);
    }
    expect(uneven.offset, closeTo(smooth.offset, 0.06));
  });
}
