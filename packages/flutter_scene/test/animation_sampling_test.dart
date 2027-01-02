import 'dart:math';

import 'package:flutter_scene/scene.dart'
    hide Animation, AnimationClip, AnimationPlayer;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/animation.dart';
import 'package:vector_math/vector_math.dart';

Quaternion _randomRotation(Random random) => Quaternion(
  random.nextDouble() * 2 - 1,
  random.nextDouble() * 2 - 1,
  random.nextDouble() * 2 - 1,
  random.nextDouble() * 2 - 1,
).normalized();

/// [QuaternionSlerp.slerp] written with one quaternion operation per step.
Quaternion _referenceSlerp(Quaternion from, Quaternion to, double weight) {
  var cosine = from.dot(to);
  var target = to;
  if (cosine < 0) {
    target = to.scaled(-1);
    cosine = -cosine;
  }
  if (cosine >= 1 - 1e-3) {
    return (from.scaled(1 - weight) + target.scaled(weight)).normalized();
  }
  final sine = sqrt(1 - cosine * cosine);
  final angle = atan2(sine, cosine);
  return from.scaled(sin((1 - weight) * angle) / sine) +
      target.scaled(sin(weight * angle) / sine);
}

void main() {
  test('slerp agrees with the step by step formula', () {
    final random = Random(1);
    var opposite = 0;
    var close = 0;
    for (var i = 0; i < 5000; i++) {
      final from = _randomRotation(random);
      final to = i.isEven
          ? _randomRotation(random)
          : (from + _randomRotation(random).scaled(0.02)).normalized();
      final weight = i % 10 == 0 ? 1.0 : random.nextDouble();
      if (from.dot(to) < 0) opposite++;
      if (from.dot(to).abs() > 1 - 1e-3) close++;
      final actual = from.slerp(to, weight);
      final expected = _referenceSlerp(from, to, weight);
      for (var c = 0; c < 4; c++) {
        expect(actual[c], closeTo(expected[c], 1e-6), reason: 'pair $i');
      }
    }
    expect(opposite, greaterThan(500));
    expect(close, greaterThan(500));
  });

  test('a timeline of any length finds the keyframes around a time', () {
    final random = Random(2);
    for (var count = 1; count < 40; count++) {
      var time = 0.0;
      final times = [
        // A repeated time is a jump, and the earlier keyframe wins at it.
        for (var i = 0; i < count; i++)
          time += random.nextInt(5) == 0 ? 0 : 0.1 + random.nextDouble(),
      ];
      final values = [
        for (var i = 0; i < count; i++) Vector3(random.nextDouble() * 9, 0, 0),
      ];
      final resolver = PropertyResolver.makeTranslationTimeline(times, values);
      final probes = [
        -1.0,
        time + 1,
        ...times,
        for (var i = 0; i < 40; i++) random.nextDouble() * time,
      ];
      for (final probe in probes) {
        final pose = AnimationTransforms(
          bindPose: DecomposedTransform(
            translation: Vector3.zero(),
            rotation: Quaternion.identity(),
            scale: Vector3.all(1),
          ),
        );
        resolver.apply(pose, probe, 1);

        var next = times.indexWhere((t) => t >= probe);
        final double expected;
        if (count == 1 || next == 0) {
          expected = values.first.x;
        } else if (probe >= times.last) {
          expected = values.last.x;
        } else {
          final span = times[next] - times[next - 1];
          final lerp = (probe - times[next - 1]) / span;
          final from = values[next - 1].x;
          expected = from + (values[next].x - from) * lerp;
        }
        expect(
          pose.animatedPose.translation.x,
          closeTo(expected, 1e-5),
          reason: '$count keyframes at $probe',
        );
      }
    }
  });

  test('a clip that stops contributing leaves the bind pose', () {
    final bone = Node(name: 'bone')..position = Vector3(1, 2, 3);
    final root = Node()..add(bone);
    final player = AnimationPlayer();
    final clip = player.createAnimationClip(
      Animation(
        name: 'move',
        channels: [
          AnimationChannel(
            bindTarget: BindKey(
              nodeName: 'bone',
              property: AnimationProperty.translation,
            ),
            resolver: PropertyResolver.makeTranslationTimeline(
              [0, 1],
              [Vector3(1, 2, 3), Vector3(5, 2, 3)],
            ),
          ),
        ],
      ),
      root,
    )..play();

    player.update(0.5);
    expect(bone.position.x, closeTo(3, 1e-6));
    player.update(0.25);
    expect(bone.position.x, closeTo(4, 1e-6));
    clip.weight = 0;
    player.update(0.1);
    expect(bone.position, Vector3(1, 2, 3));
  });

  test('a node keeps its last pose while the next one is blended', () {
    final bone = Node(name: 'bone')..position = Vector3(1, 2, 3);
    final watch = _Watch(bone);
    final target = BindKey(
      nodeName: 'bone',
      property: AnimationProperty.translation,
    );
    final player = AnimationPlayer();
    player
        .createAnimationClip(
          Animation(
            name: 'move',
            channels: [
              AnimationChannel(
                bindTarget: target,
                resolver: PropertyResolver.makeTranslationTimeline(
                  [0, 1],
                  [Vector3(1, 2, 3), Vector3(5, 2, 3)],
                ),
              ),
              AnimationChannel(bindTarget: target, resolver: watch),
            ],
          ),
          Node()..add(bone),
        )
        .play();

    for (var i = 0; i < 3; i++) {
      final before = bone.position.x;
      player.update(0.25);
      expect(watch.seen, before);
      expect(bone.position.x, isNot(before));
    }
  });
}

/// Moves nothing, and notes where [node] is while a frame is blended.
class _Watch extends PropertyResolver {
  _Watch(this.node);

  final Node node;
  double? seen;

  @override
  double getEndTime() => 1;

  @override
  void apply(AnimationTransforms target, double timeInSeconds, double weight) {
    seen = node.position.x;
  }
}
