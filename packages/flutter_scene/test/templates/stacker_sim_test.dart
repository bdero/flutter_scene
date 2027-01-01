// The web runner cannot read a file outside test/, and the simulation is
// plain Dart, so the VM covers it.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/stacker/lib/shell.dart';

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
    expect(game.lastDrop!.offcut, game.lastDrop!.slab);

    game.press();
    expect(game.phase, Phase.over, reason: 'a late drop must not restart');
    for (var i = 0; i < 120; i++) {
      game.step(Game.fixedStep);
    }
    game.press();
    expect(game.phase, Phase.playing);
    expect(game.slabs, hasLength(3));
    expect(game.lastDrop, isNull);

    game.quit();
    expect(game.phase, Phase.title);
    expect(game.sliding, isNull);
  });

  test('a perfect drop snaps into place and costs nothing', () {
    final game = Game()..start();
    final below = game.top;
    dropAt(game, 0.05);
    expect(game.score, 1);
    expect(game.lastDrop!.isPerfect, isTrue);
    expect(game.top.x, below.x);
    expect(game.top.width, below.width);
    expect(game.top.bottom, below.top);
    expect(game.lastDrop!.offcut, isNull);
  });

  test('an overhang is sliced off and the rest carries on', () {
    final game = Game()..start();
    slideTo(game, 0.8);
    final distance = game.offset;
    game.drop();
    expect(game.score, 1);
    expect(game.lastDrop!.isPerfect, isFalse);
    expect(game.top.width, closeTo(Game.fullSize - distance, 1e-9));
    expect(game.top.depth, Game.fullSize);
    expect(game.top.x, closeTo(distance / 2, 1e-9));
    final drop = game.lastDrop!;
    expect(drop.index, 3);
    expect(drop.side, 1);
    expect(drop.offcut!.width, closeTo(distance, 1e-9));
    // The offcut and the slab that stayed meet at the cut.
    expect(
      drop.offcut!.x - drop.offcut!.width / 2,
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

  /// Everything a run decides, as plain values.
  List<Object> outcome(Game game) => [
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
  ];

  test('the same seed and drops replay to the same cairn', () {
    List<Object> play(int seed) {
      final game = Game(seed: seed)..start();
      for (var i = 1; i <= 2000 && game.phase == Phase.playing; i++) {
        game.step(Game.fixedStep);
        if (i % 165 == 0) game.drop();
      }
      return outcome(game);
    }

    expect(play(3), play(3));
    expect(play(3), isNot(play(4)));
  });

  // The simulation is never told the quality tier. What a tier can change is
  // how often frames come, so a slow device on low and a fast one on high must
  // still build the same cairn from the same presses.
  test('low at 15 frames a second plays the same run as high at 120', () {
    List<Object> play({required int framesPerSecond}) {
      final game = Game(seed: 5)..start();
      for (var tick = 1; tick <= 15 * 20; tick++) {
        for (var i = 0; i < framesPerSecond ~/ 15; i++) {
          game.advance(1 / framesPerSecond);
        }
        if (game.offset.abs() < 0.15) game.press();
      }
      return outcome(game);
    }

    final low = play(framesPerSecond: 15);
    expect(low[1], greaterThan(3), reason: 'a run worth comparing');
    expect(play(framesPerSecond: 120), low);
    expect(play(framesPerSecond: 60), low);
  });

  group('save data', () {
    test('comes back as it was left', () async {
      final store = FakeStore();
      SaveData(store)
        ..quality = QualityChoice.low
        ..frameRate = FrameRateChoice.thirty
        ..haptics = false
        ..sound = false
        ..hasLearned = true
        ..best = 31;
      final data = SaveData(store);
      expect(data.quality, QualityChoice.auto);
      expect(data.isLoaded, isFalse);
      await data.load();
      expect(data.isLoaded, isTrue);
      expect(data.quality, QualityChoice.low);
      expect(data.quality.tier, isNotNull);
      expect(data.frameRate.limit, 30);
      expect(data.haptics, isFalse);
      expect(data.sound, isFalse);
      expect(data.hasLearned, isTrue);
      expect(data.best, 31);
    });

    test('keeps a better score made before it loaded', () async {
      final store = FakeStore();
      SaveData(store).best = 12;
      final data = SaveData(store);
      final loading = data.load();
      data.best = 20;
      await loading;
      expect(data.best, 20);
    });

    test('survives a store that is broken or full of nonsense', () async {
      for (final store in [
        FakeStore(isBroken: true),
        FakeStore(text: 'not json'),
        FakeStore(text: '{"quality": "ultra", "best": "many"}'),
        FakeStore(),
      ]) {
        final data = SaveData(store);
        await data.load();
        expect(data.isLoaded, isTrue);
        expect(data.sound, isTrue);
        expect(data.quality, QualityChoice.auto);
        expect(data.best, 0);
        data.best = 5;
        expect(data.best, 5);
      }
    });
  });
}

class FakeStore implements SaveStore {
  FakeStore({this.text, this.isBroken = false});

  String? text;
  final bool isBroken;

  @override
  Future<String?> read() async => isBroken ? throw StateError('broken') : text;

  @override
  Future<void> write(String data) async =>
      isBroken ? throw StateError('broken') : text = data;
}
