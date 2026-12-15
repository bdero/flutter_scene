/// Clip weights normalize per target (one property of one node): clips
/// that drive the same target cross-fade, and clips on different targets
/// play at their own weights however many are registered.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/animation.dart'
    show
        AnimationChannel,
        AnimationPlayer,
        AnimationProperty,
        BindKey,
        PropertyResolver;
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
    final root = Node(name: 'root');
    final node = Node(name: 'n');
    root.add(node);
    root.createAnimationClip(slide('a', 'n', 2));
    root.createAnimationClip(slide('b', 'n', 6));
    root.scenePrePass(0);
    expect(x(node), closeTo(4, 1e-6));
  });

  test('only clips sharing a target dilute each other', () {
    final root = Node(name: 'root');
    final shared = Node(name: 'shared');
    final alone = Node(name: 'alone');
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

  test('one clip normalizes each of its bindings independently', () {
    final root = Node(name: 'root');
    final shared = Node(name: 'shared');
    final alone = Node(name: 'alone');
    root.add(shared);
    root.add(alone);
    root.createAnimationClip(
      Animation(
        name: 'both',
        channels: [
          ...slide('shared', 'shared', 2).channels,
          ...slide('alone', 'alone', 8).channels,
        ],
      ),
    );
    root.createAnimationClip(slide('other', 'shared', 6));
    root.scenePrePass(0);
    expect(x(shared), closeTo(4, 1e-6));
    expect(x(alone), closeTo(8, 1e-6));
  });

  test('partial weights retain the nonzero bind pose contribution', () {
    final node = Node(name: 'n')..position = Vector3(10, 0, 0);
    node.createAnimationClip(slide('a', 'n', 2)).weight = 0.25;
    node.createAnimationClip(slide('b', 'n', 6)).weight = 0.25;
    node.createAnimationClip(turn('unrelated', 'n', 1));
    node.scenePrePass(0);
    expect(x(node), closeTo(7, 1e-6));
    expect(angle(node), closeTo(1, 1e-6));
  });

  test('unequal overlapping weights preserve their ratio', () {
    final node = Node(name: 'n')..position = Vector3(10, 0, 0);
    node.createAnimationClip(slide('a', 'n', 2)).weight = 0.5;
    node.createAnimationClip(slide('b', 'n', 8));
    node.scenePrePass(0);
    expect(x(node), closeTo(6, 1e-6));
  });

  test('rotation keeps its own bind weight and normalizes overlaps', () {
    final node = Node(name: 'n')
      ..rotation = Quaternion.axisAngle(Vector3(0, 0, 1), 0.2);
    final a = node.createAnimationClip(turn('a', 'n', 0.6))..weight = 0.5;
    final b = node.createAnimationClip(turn('b', 'n', 1.0))..weight = 0;
    node.createAnimationClip(slide('unrelated', 'n', 8));
    node.scenePrePass(0);
    expect(angle(node), closeTo(0.4, 1e-6));
    a.weight = 1;
    b.weight = 1;
    node.scenePrePass(0);
    expect(angle(node), closeTo(0.8, 1e-6));
  });

  test('scale does not share the translation weight budget', () {
    final node = Node(name: 'n')..scale = Vector3.all(2);
    node
            .createAnimationClip(
              Animation(
                name: 'scale',
                channels: [
                  AnimationChannel(
                    bindTarget: BindKey(
                      nodeName: 'n',
                      property: AnimationProperty.scale,
                    ),
                    resolver: PropertyResolver.makeScaleTimeline(
                      [0],
                      [Vector3.all(6)],
                    ),
                  ),
                ],
              ),
            )
            .weight =
        0.5;
    node.createAnimationClip(slide('translation', 'n', 4));
    node.scenePrePass(0);
    expect(node.scale.x, closeTo(4, 1e-6));
    expect(x(node), closeTo(4, 1e-6));
  });

  test('weight totals reset after weight changes and clip removal', () {
    final node = Node(name: 'n')..position = Vector3(10, 0, 0);
    final player = AnimationPlayer();
    final a = player.createAnimationClip(slide('a', 'n', 2), node);
    final b = player.createAnimationClip(slide('b', 'n', 6), node);
    player.update(0);
    expect(x(node), closeTo(4, 1e-6));
    b.weight = 0;
    player.update(0);
    expect(x(node), closeTo(2, 1e-6));
    a.weight = 0.5;
    player.removeClip(b);
    player.update(0);
    expect(x(node), closeTo(6, 1e-6));
    player.removeClip(a);
    player.update(0);
    expect(x(node), closeTo(10, 1e-6));
  });

  test('morph weights normalize independently of transform channels', () {
    final node = Node(name: 'n');
    node.mesh = Mesh(
      MorphedUnskinnedGeometry(
        MorphTargetData(
          vertexCount: 1,
          targetCount: 1,
          positionDeltas: Float32List(3),
          defaultWeights: const [0.2],
        ),
      ),
      UnlitMaterial(),
    );
    Animation morph(String name, double value) => Animation(
      name: name,
      channels: [
        AnimationChannel(
          bindTarget: BindKey(
            nodeName: 'n',
            property: AnimationProperty.weights,
          ),
          resolver: PropertyResolver.makeMorphWeightsTimeline(
            [0],
            Float32List.fromList([value]),
            targetCount: 1,
          ),
        ),
      ],
    );
    node.createAnimationClip(morph('a', 0.4));
    final b = node.createAnimationClip(morph('b', 0.8));
    node.createAnimationClip(slide('translation', 'n', 4));
    node.scenePrePass(0);
    expect(node.morphWeights![0], closeTo(0.6, 1e-6));
    expect(x(node), closeTo(4, 1e-6));
    b.weight = 0;
    node.scenePrePass(0);
    expect(node.morphWeights![0], closeTo(0.4, 1e-6));
  });

  test('each path has its own weight budget, reset each frame', () {
    final node = Node(name: 'n');
    final light = PointLightComponent(PointLight());
    node.addComponent(light);
    Animation path(String name, String path, double value) => Animation(
      name: name,
      channels: [
        AnimationChannel(
          bindTarget: BindKey(
            nodeName: 'n',
            property: AnimationProperty.path,
            path: path,
          ),
          resolver: PropertyResolver.makePathTimeline(
            path,
            [0],
            Float32List.fromList([value]),
            componentCount: 1,
          ),
        ),
      ],
    );
    node.createAnimationClip(path('a', 'light/intensity', 2));
    final b = node.createAnimationClip(path('b', 'light/intensity', 6));
    node.createAnimationClip(path('range', 'light/range', 12));
    node.createAnimationClip(slide('translation', 'n', 4));
    node.scenePrePass(0);
    expect(light.light.intensity, closeTo(4, 1e-6));
    expect(light.light.range, closeTo(12, 1e-6));
    expect(x(node), closeTo(4, 1e-6));
    b.weight = 0;
    node.scenePrePass(0);
    expect(light.light.intensity, closeTo(2, 1e-6));
    expect(light.light.range, closeTo(12, 1e-6));
  });
}
