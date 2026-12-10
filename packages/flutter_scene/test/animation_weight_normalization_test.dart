/// Clip weights normalize per target (one property of one node): clips
/// that drive the same target cross-fade, and clips on different targets
/// play at their own weights however many are registered.
library;

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/animation.dart'
    show AnimationChannel, AnimationProperty, BindKey, PropertyResolver;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

/// An animation holding [node] at translation `(x, 0, 0)`.
Animation slide(String name, String node, double x) => Animation(
  name: name,
  channels: [
    AnimationChannel(
      bindTarget: BindKey(nodeName: node),
      resolver: PropertyResolver.makeTranslationTimeline(
        [0, 1],
        [Vector3(x, 0, 0), Vector3(x, 0, 0)],
      ),
    ),
  ],
);

/// An animation holding [node] at [radians] about Z.
Animation turn(String name, String node, double radians) => Animation(
  name: name,
  channels: [
    AnimationChannel(
      bindTarget: BindKey(nodeName: node, property: AnimationProperty.rotation),
      resolver: PropertyResolver.makeRotationTimeline([
        0,
        1,
      ], List.filled(2, Quaternion.axisAngle(Vector3(0, 0, 1), radians))),
    ),
  ],
);

double x(Node node) => node.localTransformTrs!.translation.x;

double angle(Node node) {
  final q = node.localTransformTrs!.rotation;
  return 2 * math.atan2(q.z, q.w);
}

void main() {
  test('clips on different nodes each play at full weight', () {
    final root = Node(name: 'root');
    final nodes = [for (var i = 0; i < 8; i++) Node(name: 'n$i')];
    nodes.forEach(root.add);
    for (var i = 0; i < nodes.length; i++) {
      root.createAnimationClip(slide('a$i', 'n$i', 4));
    }
    root.scenePrePass(0);
    for (final node in nodes) {
      expect(x(node), closeTo(4, 1e-6));
    }
  });

  test('clips on one node property are normalized', () {
    final root = Node(name: 'root'), node = Node(name: 'n');
    root.add(node);
    root.createAnimationClip(slide('a', 'n', 2));
    root.createAnimationClip(slide('b', 'n', 6));
    root.scenePrePass(0);
    expect(x(node), closeTo(4, 1e-6));
  });

  test('only clips sharing a target dilute each other', () {
    final root = Node(name: 'root'),
        shared = Node(name: 'shared'),
        alone = Node(name: 'alone');
    root.add(shared);
    root.add(alone);
    root.createAnimationClip(slide('walk', 'shared', 2));
    root.createAnimationClip(slide('run', 'shared', 6));
    // Another property of the shared node is a target of its own.
    root.createAnimationClip(turn('lean', 'shared', .5));
    root.createAnimationClip(slide('lamp', 'alone', 3));
    root.scenePrePass(0);
    expect(x(shared), closeTo(4, 1e-6));
    expect(angle(shared), closeTo(.5, 1e-6));
    expect(x(alone), closeTo(3, 1e-6));
  });
}
