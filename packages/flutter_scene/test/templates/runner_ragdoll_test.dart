// The web runner cannot read a file outside test/, and the simulation is
// plain Dart, so the VM covers it.
@TestOn('vm')
library;

import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';

// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/game.dart';
// ignore: avoid_relative_lib_imports
import '../../templates/runner/lib/ragdoll.dart';

/// A run that has just hit a rock of [kind], [aside] meters off its middle.
SundownRun _crash(ObstacleKind kind, {double from = 0, double aside = 0}) {
  final run = SundownRun(seed: 1)..start(from: from);
  run.obstacles
    ..clear()
    ..add((kind: kind, x: aside, at: run.distance + 20))
    ..add((kind: kind, x: 90, at: run.distance + 600));
  return _toTheEnd(run);
}

SundownRun _toTheEnd(SundownRun run) {
  while (run.phase == Phase.playing) {
    run.step(SundownRun.timeStep);
  }
  return run;
}

void _fall(SundownRun run, double seconds, [void Function()? check]) {
  for (var t = 0.0; t < seconds; t += SundownRun.timeStep) {
    run.step(SundownRun.timeStep);
    check?.call();
  }
}

/// Plays with careless inputs, which end in every kind of crash.
SundownRun _careless(int seed) {
  final dice = math.Random(seed);
  final run = SundownRun(seed: seed)
    ..start(seed: seed, from: const [0.0, 300.0, 900.0, 2500.0][seed % 4]);
  while (run.phase == Phase.playing) {
    if (dice.nextDouble() < 0.015) {
      [run.left, run.right, run.jump][dice.nextInt(3)]();
    }
    run.step(SundownRun.timeStep);
  }
  return run;
}

void main() {
  test('a fall starts in the pose and at the place of the run', () {
    final run = _crash(ObstacleKind.pillar);
    final joints = run.stride.joints();
    for (var i = 0; i < Ragdoll.count; i++) {
      expect(run.body!.points[i].distanceTo(joints[i]), lessThan(0.02));
    }
  });

  test('limbs keep their length and nothing sinks into the ground', () {
    for (var seed = 0; seed < 40; seed++) {
      final run = _careless(seed);
      final body = run.body!;
      _fall(run, 3, () {
        for (final Rod(:a, :b, :least) in body.rods) {
          final length = body.points[a].distanceTo(body.points[b]);
          expect(length, closeTo(least, least * 0.15), reason: 'seed $seed');
        }
        for (var i = 0; i < Ragdoll.count; i++) {
          final under = Ragdoll.girth[i] - body.points[i].y;
          expect(under, lessThan(0.001), reason: 'seed $seed');
        }
      });
    }
  });

  test('knees never fold forward for long', () {
    for (var seed = 0; seed < 40; seed++) {
      final run = _careless(seed);
      _fall(run, 3);
      final p = run.body!.points;
      final across = p[Ragdoll.hip + 1] - p[Ragdoll.hip];
      for (var side = 0; side < 2; side++) {
        final knee = p[Ragdoll.knee + side];
        final back = (knee - p[Ragdoll.hip + side]).cross(across).normalized();
        final bend = (p[Ragdoll.foot + side] - knee).dot(back);
        expect(bend, greaterThan(-0.03), reason: 'seed $seed');
      }
    }
  });

  test('comes to rest lying down, and then holds perfectly still', () {
    var quick = 0;
    for (var seed = 0; seed < 60; seed++) {
      final run = _careless(seed);
      final body = run.body!;
      _fall(run, 2.1);
      if (body.resting) quick++;
      _fall(run, 2.4);
      expect(body.resting, isTrue, reason: 'seed $seed');
      expect(body.middle.y, lessThan(0.5), reason: 'seed $seed');
      final before = [for (final point in body.points) point.clone()];
      _fall(run, 0.5);
      expect(body.points, before);
    }
    expect(quick, greaterThan(50));
  });

  test('a low rock lets the body fly on and a tall one throws it back', () {
    for (final from in const [0.0, 2500.0]) {
      final low = _crash(ObstacleKind.low, from: from);
      final tall = _crash(ObstacleKind.pillar, from: from);
      _fall(low, 3);
      _fall(tall, 3);
      expect(low.carry, greaterThan(1.4));
      expect(tall.carry, lessThan(-0.3));
    }
  });

  test('a clip on the edge spins the body', () {
    double turn(double aside) {
      final run = _crash(ObstacleKind.pillar, from: 600, aside: aside);
      _fall(run, 0.12);
      final p = run.body!.points;
      final across = p[Ragdoll.shoulder + 1] - p[Ragdoll.shoulder];
      return math.atan2(across.z, across.x);
    }

    expect(turn(0.8).abs(), greaterThan(0.8));
    expect(turn(0.8).sign, -turn(-0.8).sign);
  });

  test('the view follows the body and the score holds still', () {
    final run = _crash(ObstacleKind.low, from: 900);
    final score = run.score, reached = run.reached;
    _fall(run, 3);
    expect(run.score, score);
    expect(run.reached, reached);
    expect(run.viewDistance - reached, closeTo(-run.body!.middle.z, 0.05));
    expect(run.x, closeTo(run.body!.middle.x, 0.05));
  });

  test('a seed replays the same fall at any frame rate', () {
    List<double> play(double frame) {
      final run = SundownRun(seed: 5)..start(seed: 5, from: 350);
      while (run.phase == Phase.playing) {
        run.advance(frame);
      }
      // Long enough to be at rest, since the frames end at different times.
      for (var t = 0.0; t < 5; t += frame) {
        run.advance(frame);
      }
      return [for (final point in run.body!.points) ...point.storage];
    }

    expect(play(1 / 60), play(1 / 60));
    expect(play(1 / 60), play(1 / 24));
    expect(play(1 / 60), play(1 / 240));
  });

  test('a new run stands up again', () {
    final run = _crash(ObstacleKind.slab);
    _fall(run, 1);
    run.start();
    expect(run.body, isNull);
    expect(run.carry, 0);
    expect(run.viewDistance, 0);
  });
}
