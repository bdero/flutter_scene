// Covers the scene animation resolver: one rest value and one write for
// sources that drive the same node, weights shared within a layer, a higher
// layer taking over by its weight, and a scene ticking it ahead of its walk.
// GPU-free.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/animation.dart' as engine;
// ignore: implementation_imports
import 'package:scene3d/src/render/render_scene.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

class _Source implements engine.AnimationSource {
  _Source(this.animationPlayer, {this.animationLayer = 0});

  @override
  final Node animationNode = Node();

  @override
  final engine.AnimationPlayer animationPlayer;

  @override
  int animationLayer;

  @override
  double animationWeight = 1;

  bool active = true;

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!active) return false;
    animationPlayer.advance(deltaSeconds);
    return true;
  }

  @override
  Map<String, Object?> describeAnimation() => const {};
}

Animation _holdX(String name, double x) => Animation(
  name: name,
  channels: [
    engine.AnimationChannel(
      bindTarget: engine.BindKey(
        nodeName: 'bone',
        property: engine.AnimationProperty.translation,
      ),
      resolver: engine.PropertyResolver.makeTranslationTimeline(
        [0, 1],
        [Vector3(x, 0, 0), Vector3(x, 0, 0)],
      ),
    ),
  ],
);

Animation _holdYaw(String name, double radians) => Animation(
  name: name,
  channels: [
    engine.AnimationChannel(
      bindTarget: engine.BindKey(
        nodeName: 'bone',
        property: engine.AnimationProperty.rotation,
      ),
      resolver: engine.PropertyResolver.makeRotationTimeline(
        [0, 1],
        [
          Quaternion.axisAngle(Vector3(0, 1, 0), radians),
          Quaternion.axisAngle(Vector3(0, 1, 0), radians),
        ],
      ),
    ),
  ],
);

void main() {
  late Node root;
  late Node bone;
  late engine.SceneAnimationResolver resolver;

  setUp(() {
    root = Node(name: 'rig');
    bone = Node(name: 'bone');
    root.add(bone);
    resolver = engine.SceneAnimationResolver();
  });

  double x() => bone.localTransform.getTranslation().x;

  (_Source, AnimationClip) source(Animation animation, {int layer = 0}) {
    final player = engine.AnimationPlayer();
    final clip = player.createAnimationClip(animation, root);
    final added = _Source(player, animationLayer: layer);
    resolver.register(added);
    return (added, clip);
  }

  test('a source on its own poses as its player would', () {
    final (_, clip) = source(_holdX('a', 10));
    resolver.update(0);
    expect(x(), closeTo(10, 1e-6));
    clip.weight = 0.25;
    resolver.update(0);
    expect(x(), closeTo(2.5, 1e-6));
  });

  test('sources on one layer share a node by weight', () {
    final (_, a) = source(_holdX('a', 10));
    final (_, b) = source(_holdX('b', 30));
    // Two full weights are scaled to a half each.
    resolver.update(0);
    expect(x(), closeTo(20, 1e-5));

    // Under a total of one, the rest value fills what is left.
    a.weight = 0.25;
    b.weight = 0.25;
    resolver.update(0);
    expect(x(), closeTo(10 * 0.25 + 30 * 0.25, 1e-5));

    // The same as the two clips in one player.
    final together = engine.AnimationPlayer();
    final other = Node(name: 'rig')..add(Node(name: 'bone'));
    together.createAnimationClip(_holdX('a', 10), other).weight = 0.25;
    together.createAnimationClip(_holdX('b', 30), other).weight = 0.25;
    together.update(0);
    expect(
      x(),
      closeTo(
        other.getChildByName('bone')!.localTransform.getTranslation().x,
        1e-5,
      ),
    );
  });

  test('a higher layer takes a node over by its weight', () {
    source(_holdX('gameplay', 10));
    final (cutscene, _) = source(_holdX('cutscene', 30), layer: 100);
    resolver.update(0);
    expect(x(), closeTo(30, 1e-5));

    // Ramping its weight down hands the node back, with no jump on the way.
    cutscene.animationWeight = 0.25;
    resolver.update(0);
    expect(x(), closeTo(10 + (30 - 10) * 0.25, 1e-5));
    cutscene.animationWeight = 0;
    resolver.update(0);
    expect(x(), closeTo(10, 1e-5));
  });

  test('layer order decides, not the order sources were added', () {
    source(_holdX('cutscene', 30), layer: 100);
    source(_holdX('gameplay', 10));
    resolver.update(0);
    expect(x(), closeTo(30, 1e-5));
  });

  test('a rotation is handed over along the short arc', () {
    source(_holdYaw('gameplay', 0));
    final (cutscene, _) = source(_holdYaw('cutscene', math.pi / 2), layer: 1);
    cutscene.animationWeight = 0.5;
    resolver.update(0);
    final yaw = Quaternion.fromRotation(bone.localTransform.getRotation());
    expect(yaw.radians, closeTo(math.pi / 4, 1e-4));
  });

  test('a later source blends from the rest pose, not a moved one', () {
    final (_, a) = source(_holdX('a', 10));
    resolver.update(0);
    expect(x(), closeTo(10, 1e-6));

    // The node sits at 10 when the second source binds. Its rest is still 0.
    a.weight = 0;
    final (_, b) = source(_holdX('b', 30));
    b.weight = 0.5;
    resolver.update(0);
    expect(x(), closeTo(15, 1e-5));
  });

  test('a source with nothing to say leaves its nodes alone', () {
    final (a, _) = source(_holdX('a', 10));
    resolver.update(0);
    a.active = false;
    bone.localTransform = Matrix4.translationValues(7, 0, 0);
    resolver.update(0);
    expect(x(), closeTo(7, 1e-6));
  });

  test('a source that leaves gives its node up', () {
    final (a, _) = source(_holdX('a', 10));
    final (b, _) = source(_holdX('b', 30), layer: 1);
    resolver.update(0);
    expect(x(), closeTo(30, 1e-5));
    resolver.unregister(b);
    resolver.update(0);
    expect(x(), closeTo(10, 1e-5));
    expect(b.animationPlayer.isResolved, isFalse);
    expect(a.animationPlayer.isResolved, isTrue);
  });

  group('property tracks', () {
    Animation holdValue(String name, double value) => Animation(
      name: name,
      propertyTracks: [
        engine.PropertyTrack(
          targetPath: '',
          property: 'components.test.value',
          kind: engine.TrackValueKind.scalar,
          evaluator: engine.LanesEvaluator([
            engine.ScalarCurve.fromKeys(
              times: [0, 1],
              values: [value, value],
              modes: const [
                engine.CurveKeyMode.linear,
                engine.CurveKeyMode.linear,
              ],
              autoModes: const [false, false],
            ),
          ]),
        ),
      ],
    );

    Animation holdVisible(String name, bool visible) => Animation(
      name: name,
      duration: 1,
      propertyTracks: [
        engine.PropertyTrack(
          targetPath: 'bone',
          property: 'visible',
          kind: engine.TrackValueKind.discrete,
          evaluator: engine.DiscreteEvaluator(
            engine.DiscreteCurve([0], [visible]),
          ),
        ),
      ],
    );

    test('a number blends across sources and layers', () {
      var value = 4.0;
      _Source add(Animation animation, int layer) {
        final player = engine.AnimationPlayer()
          ..propertyBinder = (node, property, kind) =>
              engine.AnimationPropertyHandle.numeric(
                readRest: (out) => out[0] = value,
                write: (v) => value = v[0],
              );
        player.createAnimationClip(animation, root);
        final added = _Source(player, animationLayer: layer);
        resolver.register(added);
        return added;
      }

      add(holdValue('low', 10), 0);
      add(holdValue('lowToo', 30), 0);
      resolver.update(0);
      expect(value, closeTo(20, 1e-6));

      final top = add(holdValue('top', 100), 5);
      top.animationWeight = 0.5;
      resolver.update(0);
      expect(value, closeTo(60, 1e-6));
      // Each update blends from the rest of 4, not from the last result.
      top.animationWeight = 0;
      resolver.update(0);
      expect(value, closeTo(20, 1e-6));
    });

    test('a stepped value goes to a higher layer at half weight', () {
      source(holdVisible('shown', true));
      final (hide, _) = source(holdVisible('hidden', false), layer: 1);
      hide.animationWeight = 0.4;
      resolver.update(0);
      expect(bone.visible, isTrue);
      hide.animationWeight = 0.5;
      resolver.update(0);
      expect(bone.visible, isFalse);
    });
  });

  group('in a scene', () {
    test('a pose reaches the nodes below it in the same frame', () async {
      final scene = RenderScene();
      final child = Node(name: 'child');
      bone.add(child);
      final component = AnimationPlayerComponent(
        animations: [_holdX('slide', 10)],
      );
      root.addComponent(component);
      root.debugMountInto(scene);
      await Future<void>.delayed(Duration.zero);
      expect(component.player.isResolved, isTrue);

      component.play('slide');
      // A scene's tick: the resolver, then the walk.
      scene.ensureAnimationResolver().update(0.1);
      root.scenePrePass(0.1);
      expect(x(), closeTo(10, 1e-6));
      expect(child.globalTransform.getTranslation().x, closeTo(10, 1e-6));
    });

    test('a node player and a component on one node are blended', () async {
      final scene = RenderScene();
      final component = AnimationPlayerComponent(
        animations: [_holdX('cutscene', 30)],
      )..layer = 10;
      root.addComponent(component);
      root.debugMountInto(scene);
      await Future<void>.delayed(Duration.zero);
      root.createAnimationClip(_holdX('walk', 10)).play();

      void tick() {
        scene.ensureAnimationResolver().update(0.1);
        root.scenePrePass(0.1);
      }

      // The component has played nothing, so the node player has the bone.
      tick();
      expect(x(), closeTo(10, 1e-5));

      component.play('cutscene');
      tick();
      expect(x(), closeTo(30, 1e-5));

      component.weight = 0.5;
      tick();
      expect(x(), closeTo(20, 1e-5));

      root.debugUnmount();
      expect(component.player.isResolved, isFalse);
    });
  });
}
