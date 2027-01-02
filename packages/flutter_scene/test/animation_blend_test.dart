// Poses blended by hand against what the player gives: weights within a
// layer, layers over each other, additive clips, soft masks and cross-fades.
// GPU-free.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/animation.dart' as engine;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

/// Channels holding [node] still at whatever is given.
List<engine.AnimationChannel> hold(
  String node, {
  Vector3? at,
  Quaternion? turned,
  Vector3? scaled,
}) => [
  if (at != null)
    engine.AnimationChannel(
      bindTarget: engine.BindKey(nodeName: node),
      resolver: engine.PropertyResolver.makeTranslationTimeline(
        [0, 1],
        [at, at],
      ),
    ),
  if (turned != null)
    engine.AnimationChannel(
      bindTarget: engine.BindKey(
        nodeName: node,
        property: engine.AnimationProperty.rotation,
      ),
      resolver: engine.PropertyResolver.makeRotationTimeline(
        [0, 1],
        [turned, turned],
      ),
    ),
  if (scaled != null)
    engine.AnimationChannel(
      bindTarget: engine.BindKey(
        nodeName: node,
        property: engine.AnimationProperty.scale,
      ),
      resolver: engine.PropertyResolver.makeScaleTimeline(
        [0, 1],
        [scaled, scaled],
      ),
    ),
];

/// An animation sliding `bone` from [from] to [to] along X in a second.
Animation slide(String name, double from, double to) => Animation(
  name: name,
  channels: [
    engine.AnimationChannel(
      bindTarget: engine.BindKey(nodeName: 'bone'),
      resolver: engine.PropertyResolver.makeTranslationTimeline(
        [0, 1],
        [Vector3(from, 0, 0), Vector3(to, 0, 0)],
      ),
    ),
  ],
);

Quaternion about(Vector3 axis, double radians) =>
    Quaternion.axisAngle(axis.normalized(), radians);

void expectRotation(Quaternion actual, Quaternion expected, [double? within]) {
  final cosine = actual.dot(expected).abs().clamp(0.0, 1.0);
  expect(2 * math.acos(cosine), lessThan(within ?? 2e-3));
}

void main() {
  late Node root;
  late Node bone;

  setUp(() {
    bone = Node(name: 'bone');
    root = Node(name: 'rig')..add(bone);
  });

  group('within a layer', () {
    final poses = [
      about(Vector3(1, 0, 0), 1.1),
      about(Vector3(0, 1, 0), 0.9),
      about(Vector3(0.3, 0.2, 1), -1.3),
    ];
    const weights = [0.5, 0.3, 0.2];

    Quaternion blended(List<int> order, {bool negate = false}) {
      final bone = Node(name: 'bone');
      final root = Node(name: 'rig')..add(bone);
      for (final i in order) {
        final pose = negate && i == 1 ? poses[i].scaled(-1) : poses[i];
        root
                .createAnimationClip(
                  Animation(
                    name: '$i',
                    channels: hold('bone', turned: pose),
                  ),
                )
                .weight =
            weights[i];
      }
      root.scenePrePass(0);
      return bone.rotation;
    }

    test('three rotations blend the same in any order', () {
      final first = blended([0, 1, 2]);
      for (final order in [
        [0, 2, 1],
        [1, 0, 2],
        [1, 2, 0],
        [2, 0, 1],
        [2, 1, 0],
      ]) {
        final other = blended(order);
        for (var c = 0; c < 4; c++) {
          expect(other.storage[c], closeTo(first.storage[c], 1e-6));
        }
      }
      // The sign a rotation is stored with says nothing.
      expectRotation(blended([0, 1, 2], negate: true), first);
    });

    test('the blend is where the weighted turns to each pose cancel', () {
      final mean = blended([0, 1, 2]);
      final sum = Vector3.zero();
      for (var i = 0; i < 3; i++) {
        var turn = mean.conjugated() * poses[i];
        if (turn.w < 0) turn = turn.scaled(-1);
        sum.addScaled(turn.axis, turn.radians * weights[i]);
      }
      expect(sum.length, lessThan(1e-5));
    });

    test('three rotations about one axis average their angles', () {
      final angles = [0.2, 1.0, 1.8];
      for (var i = 0; i < 3; i++) {
        root
                .createAnimationClip(
                  Animation(
                    name: '$i',
                    channels: hold(
                      'bone',
                      turned: about(Vector3(0, 0, 1), angles[i]),
                    ),
                  ),
                )
                .weight =
            weights[i];
      }
      root.scenePrePass(0);
      expectRotation(
        bone.rotation,
        about(Vector3(0, 0, 1), 0.5 * 0.2 + 0.3 * 1.0 + 0.2 * 1.8),
      );
    });

    test('scales average, so one pose twice is that pose', () {
      for (final name in ['a', 'b']) {
        root
                .createAnimationClip(
                  Animation(
                    name: name,
                    channels: hold('bone', scaled: Vector3(2, 1, 1)),
                  ),
                )
                .weight =
            0.5;
      }
      root.scenePrePass(0);
      expect(bone.scale.x, closeTo(2, 1e-6));
    });

    test('a partly weighted blend leans on the rest pose', () {
      bone.position = Vector3(10, 0, 0);
      root.createAnimationClip(slide('a', 2, 2)).weight = 0.25;
      root.createAnimationClip(slide('b', 6, 6)).weight = 0.25;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(0.25 * 2 + 0.25 * 6 + 0.5 * 10, 1e-6));
    });
  });

  group('layers', () {
    test('a higher layer takes over by its weight', () {
      root.createAnimationClip(slide('walk', 4, 4));
      final wave = root.createAnimationClip(slide('wave', 10, 10))..layer = 1;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(10, 1e-6));
      wave.weight = 0.25;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(4 + (10 - 4) * 0.25, 1e-6));
      wave.weight = 0;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(4, 1e-6));
    });

    test('the order clips are made in does not matter', () {
      root.createAnimationClip(slide('wave', 10, 10))
        ..layer = 1
        ..weight = 0.5;
      root.createAnimationClip(slide('walk', 4, 4));
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(7, 1e-6));
    });

    test('a soft mask hands over a share of each node', () {
      final hand = Node(name: 'hand');
      bone.add(hand);
      Animation pose(String name, double x) => Animation(
        name: name,
        channels: [
          ...hold('bone', at: Vector3(x, 0, 0)),
          ...hold('hand', at: Vector3(x, 0, 0)),
        ],
      );
      root.createAnimationClip(pose('walk', 0));
      root
              .createAnimationClip(
                pose('wave', 8),
                mask: AnimationMask(weights: {'bone': 0.25}),
              )
              .layer =
          1;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(2, 1e-6));
      expect(hand.position.x, closeTo(8, 1e-6));
    });

    test('a feathered subtree rises to full weight, its complement falls', () {
      final spine = Node(name: 'spine');
      final chest = Node(name: 'chest');
      final head = Node(name: 'head');
      bone.add(spine..add(chest..add(head)));
      final upper = AnimationMask.subtree(spine, feather: 2);
      final lower = AnimationMask.exceptSubtree(spine, feather: 2);
      expect(upper.weightOf('bone'), 0);
      expect(upper.weightOf('spine'), closeTo(1 / 3, 1e-9));
      expect(upper.weightOf('chest'), closeTo(2 / 3, 1e-9));
      expect(upper.weightOf('head'), 1);
      for (final name in ['bone', 'spine', 'chest', 'head']) {
        expect(
          upper.weightOf(name) + lower.weightOf(name),
          closeTo(1, 1e-9),
          reason: name,
        );
      }
      expect(lower.allows('head'), isFalse);
    });
  });

  group('additive', () {
    test('adds the way moved from the first frame, over any clip', () {
      root.createAnimationClip(slide('walk', 5, 5));
      final breath = root.createAnimationClip(slide('breath', 100, 102))
        ..additive = const AnimationAdditive()
        ..seek(0.5);
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(5 + 1, 1e-5));
      breath.weight = 0.5;
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(5 + 0.5, 1e-5));
    });

    test('takes no weight from the clips it is over', () {
      root.createAnimationClip(slide('a', 2, 2));
      root.createAnimationClip(slide('b', 6, 6));
      root.createAnimationClip(slide('add', 0, 1))
        ..additive = const AnimationAdditive()
        ..seek(1);
      root.scenePrePass(0);
      expect(bone.position.x, closeTo((2 + 6) / 2 + 1, 1e-6));
    });

    test('measures from another animation or from rest when told', () {
      bone.position = Vector3(3, 0, 0);
      final clip = root.createAnimationClip(slide('lean', 10, 10));
      clip.additive = AnimationAdditive(
        animation: slide('stand', 4, 8),
        time: 0.5,
      );
      root.scenePrePass(0);
      // 10 is 4 past the 6 the reference is at, over the rest of 3.
      expect(bone.position.x, closeTo(3 + 4, 1e-6));
      clip.additive = const AnimationAdditive.fromRest();
      root.scenePrePass(0);
      expect(bone.position.x, closeTo(10, 1e-6));
    });

    test('a rotation turns the pose below it in its own frame', () {
      final walk = about(Vector3(0, 1, 0), 0.8);
      final from = about(Vector3(1, 0, 0), 0.3);
      final to = about(Vector3(1, 0, 0), 0.9);
      root.createAnimationClip(
        Animation(
          name: 'walk',
          channels: hold('bone', turned: walk),
        ),
      );
      final aim = root.createAnimationClip(
        Animation(
          name: 'aim',
          channels: hold('bone', turned: to),
        ),
      );
      aim.additive = AnimationAdditive(
        animation: Animation(
          name: 'ref',
          channels: hold('bone', turned: from),
        ),
      );
      root.scenePrePass(0);
      // The matrix of the whole is the walk's times the offset's.
      final expected =
          walk.asRotationMatrix() *
                  about(Vector3(1, 0, 0), 0.6).asRotationMatrix()
              as Matrix3;
      for (var i = 0; i < 9; i++) {
        expect(
          bone.localTransform.getRotation().storage[i],
          closeTo(expected.storage[i], 1e-6),
        );
      }
      aim.weight = 0.5;
      root.scenePrePass(0);
      expectRotation(bone.rotation, walk * about(Vector3(1, 0, 0), 0.3));
    });

    test('scale multiplies', () {
      root.createAnimationClip(
        Animation(
          name: 'big',
          channels: hold('bone', scaled: Vector3.all(3)),
        ),
      );
      root
              .createAnimationClip(
                Animation(
                  name: 'puff',
                  channels: hold('bone', scaled: Vector3.all(1.5)),
                ),
              )
              .additive =
          const AnimationAdditive.fromRest();
      root.scenePrePass(0);
      expect(bone.scale.x, closeTo(4.5, 1e-6));
    });

    test('two additive rotations add the same in either order', () {
      Quaternion both(List<Quaternion> turns) {
        final bone = Node(name: 'bone');
        final root = Node(name: 'rig')..add(bone);
        for (var i = 0; i < turns.length; i++) {
          root
                  .createAnimationClip(
                    Animation(
                      name: '$i',
                      channels: hold('bone', turned: turns[i]),
                    ),
                  )
                  .additive =
              const AnimationAdditive.fromRest();
        }
        root.scenePrePass(0);
        return bone.rotation;
      }

      final a = about(Vector3(1, 0, 0), 0.7);
      final b = about(Vector3(0, 0, 1), 0.4);
      final one = both([a, b]);
      final other = both([b, a]);
      for (var c = 0; c < 4; c++) {
        expect(other.storage[c], closeTo(one.storage[c], 1e-7));
      }
    });
  });

  group('cross-fades', () {
    test('a cross-fade is linear and ends on the next clip', () {
      final walk = root.createAnimationClip(slide('walk', 0, 0))..play();
      final run = root.createAnimationClip(slide('run', 8, 8))
        ..weight = 0
        ..loop = true;
      walk.crossFadeTo(run, duration: 1);
      expect(run.playing, isTrue);
      for (final (step, x) in [(0.25, 2.0), (0.5, 6.0), (0.25, 8.0)]) {
        root.scenePrePass(step);
        expect(bone.position.x, closeTo(x, 1e-6));
      }
      expect(walk.playing, isFalse);
      expect(walk.fading || run.fading, isFalse);
    });

    test('one that interrupts another never leans on the rest pose', () {
      final clips = [
        for (final name in ['a', 'b', 'c'])
          root.createAnimationClip(slide(name, 5, 5))
            ..weight = 0
            ..loop = true,
      ];
      clips[0]
        ..weight = 1
        ..play();
      clips[0].crossFadeTo(clips[1], duration: 1);
      root.scenePrePass(0.5);
      clips[1].crossFadeTo(clips[2], duration: 1);
      for (var i = 0; i < 12; i++) {
        root.scenePrePass(0.1);
        expect(bone.position.x, closeTo(5, 1e-6));
      }
      expect([for (final clip in clips) clip.weight], [0, 0, 1]);
    });

    test('a synced cross-fade starts at the same phase', () {
      final walk = root.createAnimationClip(slide('walk', 0, 0))
        ..gotoAndPlay(0.4);
      final run = root.createAnimationClip(
        Animation(
          name: 'run',
          channels: slide('', 1, 1).channels,
          duration: 0.5,
        ),
      )..weight = 0;
      walk.crossFadeTo(run, sync: true);
      expect(run.playbackTime, closeTo(0.2, 1e-9));
    });

    test('setting a weight ends its fade, and additive clips are left', () {
      final walk = root.createAnimationClip(slide('walk', 0, 0))..play();
      final breath = root.createAnimationClip(slide('breath', 0, 1))
        ..additive = const AnimationAdditive()
        ..play();
      final run = root.createAnimationClip(slide('run', 1, 1))..weight = 0;
      walk.crossFadeTo(run, duration: 1);
      expect(breath.fading, isFalse);
      run.weight = 0.5;
      root.scenePrePass(0.5);
      expect(run.weight, 0.5);
      expect(walk.weight, closeTo(0.5, 1e-9));
    });
  });
}
