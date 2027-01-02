/// Clip masks limit which named nodes a clip drives, without diluting
/// overlapping clips or registering masked-out nodes with the player.
library;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/animation.dart'
    show AnimationChannel, AnimationPlayer, BindKey, PropertyResolver;
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

/// An animation holding each named node at translation `(x, 0, 0)`.
Animation _slide(Map<String, double> targets, {String name = 'slide'}) =>
    Animation(
      name: name,
      channels: [
        for (final entry in targets.entries)
          AnimationChannel(
            bindTarget: BindKey(nodeName: entry.key),
            resolver: PropertyResolver.makeTranslationTimeline(
              [0, 1],
              [Vector3(entry.value, 0, 0), Vector3(entry.value, 0, 0)],
            ),
          ),
      ],
    );

double _x(Node node) => node.position.x;

void main() {
  test('AnimationMask copies its sets and lets exclude win', () {
    final include = {'spine', 'arm'};
    final exclude = {'arm'};
    final mask = AnimationMask(include: include, exclude: exclude);
    include.add('leg');
    exclude.add('spine');

    expect(mask.allows('spine'), isTrue);
    expect(mask.allows('arm'), isFalse);
    expect(mask.allows('leg'), isFalse);
    expect(AnimationMask().allows('anything'), isTrue);
    expect(AnimationMask(exclude: {'arm'}).allows('spine'), isTrue);
  });

  test('subtree masks cover a node and everything under it', () {
    final hips = Node(name: 'hips');
    final spine = Node(name: 'spine');
    final arm = Node(name: 'arm');
    final leg = Node(name: 'leg');
    hips
      ..add(spine)
      ..add(leg);
    spine.add(arm);

    final upper = AnimationMask.subtree(spine);
    expect(upper.allows('spine'), isTrue);
    expect(upper.allows('arm'), isTrue);
    expect(upper.allows('leg'), isFalse);
    expect(upper.allows('hips'), isFalse);

    final lower = AnimationMask.exceptSubtree(spine);
    expect(lower.allows('spine'), isFalse);
    expect(lower.allows('arm'), isFalse);
    expect(lower.allows('leg'), isTrue);
    expect(lower.allows('hips'), isTrue);

    // Names are read once.
    spine.add(Node(name: 'hand'));
    expect(upper.allows('hand'), isFalse);
    expect(lower.allows('hand'), isTrue);
  });

  test('a masked-out node is not recorded or reset by the player', () {
    final root = Node(name: 'root');
    final spine = Node(name: 'spine');
    final arm = Node(name: 'arm')..position = Vector3(5, 0, 0);
    root
      ..add(spine)
      ..add(arm);

    root.createAnimationClip(
      _slide({'spine': 2, 'arm': 8}),
      mask: AnimationMask(include: {'spine'}),
    );
    // Moving the masked-out arm after clip creation proves the player did
    // not capture or rewrite its transform.
    arm.position = Vector3(7, 0, 0);
    root.scenePrePass(0);

    expect(_x(spine), closeTo(2, 1e-6));
    expect(_x(arm), closeTo(7, 1e-6));
  });

  test('a masked-out channel does not share another clip weight', () {
    final root = Node(name: 'root');
    final spine = Node(name: 'spine');
    final arm = Node(name: 'arm');
    root
      ..add(spine)
      ..add(arm);

    root.createAnimationClip(
      _slide({'spine': 2, 'arm': 2}, name: 'body'),
      mask: AnimationMask(exclude: {'arm'}),
    );
    root.createAnimationClip(_slide({'arm': 8}, name: 'arm'));
    root.scenePrePass(0);

    expect(_x(spine), closeTo(2, 1e-6));
    expect(_x(arm), closeTo(8, 1e-6));
  });

  test('a mask that excludes every resolved target is valid', () {
    final root = Node(name: 'root')..add(Node(name: 'hip'));
    expect(
      () => root.createAnimationClip(
        _slide({'hip': 2}),
        mask: AnimationMask(include: {'missing'}),
      ),
      returnsNormally,
    );
  });

  test('rebinding a player keeps the mask on the new subtree', () {
    final spine = Node(name: 'spine');
    final arm = Node(name: 'arm')..position = Vector3(5, 0, 0);
    final oldRoot = Node(name: 'root')
      ..add(spine)
      ..add(arm);
    final player = AnimationPlayer();
    player.createAnimationClip(
      _slide({'spine': 2, 'arm': 8}),
      oldRoot,
      mask: AnimationMask(include: {'spine'}),
    );
    player.update(0);
    expect(_x(spine), closeTo(2, 1e-6));
    expect(_x(arm), closeTo(5, 1e-6));

    final newSpine = Node(name: 'spine');
    final newArm = Node(name: 'arm')..position = Vector3(6, 0, 0);
    final newRoot = Node(name: 'root')
      ..add(newSpine)
      ..add(newArm);
    player.rebind(newRoot);
    player.update(0);

    expect(_x(newSpine), closeTo(2, 1e-6));
    // The new masked-out arm was never registered, so the player left its
    // current transform alone.
    expect(_x(newArm), closeTo(6, 1e-6));
  });

  test('editing mask applies on the next update', () {
    final spine = Node(name: 'spine');
    final arm = Node(name: 'arm')..position = Vector3(5, 0, 0);
    final root = Node(name: 'root')
      ..add(spine)
      ..add(arm);

    final clip = root.createAnimationClip(_slide({'spine': 2, 'arm': 8}));
    root.scenePrePass(0);
    expect(_x(spine), closeTo(2, 1e-6));
    expect(_x(arm), closeTo(8, 1e-6));

    clip.mask = AnimationMask(include: {'spine'});
    root.scenePrePass(0);
    expect(_x(spine), closeTo(2, 1e-6));
    // The previously bound arm settles at its bind pose.
    expect(_x(arm), closeTo(5, 1e-6));

    clip.mask = AnimationMask(include: {'arm'});
    root.scenePrePass(0);
    expect(_x(spine), closeTo(0, 1e-6));
    expect(_x(arm), closeTo(8, 1e-6));

    clip.mask = null;
    root.scenePrePass(0);
    expect(_x(spine), closeTo(2, 1e-6));
    expect(_x(arm), closeTo(8, 1e-6));
  });
}
