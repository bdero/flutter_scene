// Modifiers that run after the animations: a limb reaching a point, a head
// turning to one, and both starting from the animated pose each frame.
// GPU-free.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/render_scene.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/animation_poses.dart';

void main() {
  late RenderScene scene;
  late Node root;
  late Node upper;
  late Node middle;
  late Node tip;

  // A leg from a hip at 2 up, its knee bent a little toward +Z.
  setUp(() {
    scene = RenderScene();
    tip = Node(name: 'foot')..position = Vector3(0, -1, 0);
    middle = Node(name: 'knee')
      ..position = Vector3(0, -1, 0)
      ..rotation = Quaternion.axisAngle(Vector3(1, 0, 0), 0.4)
      ..add(tip);
    upper = Node(name: 'hip')
      ..position = Vector3(0, 2, 0)
      ..rotation = Quaternion.axisAngle(Vector3(1, 0, 0), -0.2)
      ..add(middle);
    root = Node(name: 'rig')..add(upper);
  });

  Future<void> mount(List<Component> components) async {
    components.forEach(root.addComponent);
    root.debugMountInto(scene);
    await Future<void>.delayed(Duration.zero);
  }

  void tick([double deltaSeconds = 1 / 60]) =>
      scene.ensureAnimationResolver().update(deltaSeconds);

  Vector3 at(Node node) => node.globalTransform.getTranslation().clone();

  void expectAt(Node node, Vector3 where, [double within = 1e-5]) {
    expect(at(node).distanceTo(where), lessThan(within), reason: '${at(node)}');
  }

  group('two bones', () {
    test('reach a point, and keep their lengths', () async {
      final leg = TwoBoneIkComponent(tip);
      await mount([leg]);
      for (final target in [
        Vector3(0, 0.5, 0),
        Vector3(0.6, 0.9, 0.7),
        Vector3(-0.4, 1.8, -1.1),
        Vector3(0, 3.5, 0.2),
      ]) {
        leg.target = target;
        tick();
        expectAt(tip, target);
        expect(at(upper).distanceTo(at(middle)), closeTo(1, 1e-5));
        expect(at(middle).distanceTo(at(tip)), closeTo(1, 1e-5));
        expect(leg.miss, lessThan(1e-5));
      }
    });

    test('a target out of reach is pointed at with a straight limb', () async {
      final leg = TwoBoneIkComponent(tip, target: Vector3(5, 2, 0));
      await mount([leg]);
      tick();
      expectAt(tip, Vector3(2, 2, 0), 1e-4);
      expect(leg.miss, closeTo(3, 1e-4));
    });

    test('a target too close is met as near as the bones allow', () async {
      tip.position = Vector3(0, -0.4, 0);
      final leg = TwoBoneIkComponent(tip, target: Vector3(0, 1.9, 0.01));
      await mount([leg]);
      tick();
      expect(at(tip).distanceTo(at(upper)), closeTo(0.6, 1e-4));
      expect(at(tip).storage.every((v) => v.isFinite), isTrue);
    });

    test('the joint bends the way it did, or toward the pole', () async {
      final leg = TwoBoneIkComponent(tip, target: Vector3(0, 0.6, 0));
      await mount([leg]);
      tick();
      expect(at(middle).z, greaterThan(0.3));
      expect(at(middle).x, closeTo(0, 1e-5));
      leg.pole = Vector3(5, 1, 0);
      tick();
      expect(at(middle).x, greaterThan(0.3));
      expect(at(middle).z, closeTo(0, 1e-5));
      expectAt(tip, Vector3(0, 0.6, 0));
    });

    test('a straight limb still bends, and bends the same each time', () async {
      upper.rotation = Quaternion.identity();
      middle.rotation = Quaternion.identity();
      final leg = TwoBoneIkComponent(tip, target: Vector3(0, 0.6, 0));
      await mount([leg]);
      tick();
      expectAt(tip, Vector3(0, 0.6, 0));
      final knee = at(middle);
      tick();
      expectAt(middle, knee);
    });

    test('a half weight lands halfway, and stays there', () async {
      final rest = at(tip);
      final target = Vector3(0.5, 0.8, 0.3);
      final leg = TwoBoneIkComponent(tip, target: target, weight: 0.5);
      await mount([leg]);
      // Nothing animates the leg, so each solve must not start from the last.
      for (var i = 0; i < 5; i++) {
        tick();
        expectAt(tip, (rest + target) * 0.5);
      }
      leg.weight = 0;
      tick();
      expectAt(tip, rest);
    });

    test('the tip keeps its turn, or takes the target\'s', () async {
      final before = tip.globalTransform.getRotation();
      final handle = Node(name: 'handle')
        ..position = Vector3(0.3, 0.7, 0.4)
        ..rotation = Quaternion.axisAngle(Vector3(0, 1, 0), 0.7);
      root.add(handle);
      final leg = TwoBoneIkComponent(tip, targetNode: handle);
      await mount([leg]);
      tick();
      expectAt(tip, Vector3(0.3, 0.7, 0.4));
      void expectTurn(Matrix3 expected) {
        for (var i = 0; i < 9; i++) {
          expect(
            tip.globalTransform.getRotation().storage[i],
            closeTo(expected.storage[i], 1e-5),
          );
        }
      }

      expectTurn(before);
      leg.matchRotation = true;
      tick();
      expectAt(tip, Vector3(0.3, 0.7, 0.4));
      expectTurn(handle.globalTransform.getRotation());
    });

    test('works under a scaled, turned and mirrored root', () async {
      root.localTransform = Matrix4.compose(
        Vector3(3, 1, -2),
        Quaternion.axisAngle(Vector3(0.2, 1, 0.1).normalized(), 2.1),
        Vector3(-0.5, 0.5, 0.5),
      );
      final target = at(upper) + Vector3(0.3, -0.5, 0.2);
      final leg = TwoBoneIkComponent(tip, target: target);
      await mount([leg]);
      tick();
      expectAt(tip, target);
    });

    test('solves on the pose the animation gives this frame', () async {
      final clip = root.createAnimationClip(
        slideClip('crouch', 0, 1, bone: 'hip'),
      );
      // The clip slides the hip along X, from the 2 up it is authored at 0.
      final leg = TwoBoneIkComponent(tip, target: Vector3(0.5, -1, 0.2));
      await mount([leg]);
      clip.play();
      for (var i = 0; i < 4; i++) {
        tick(0.2);
        expect(at(upper).x, closeTo(0.2 * (i + 1), 1e-5));
        expectAt(tip, Vector3(0.5, -1, 0.2));
      }
    });
  });

  group('looking', () {
    late Node head;
    setUp(() {
      head = Node(name: 'head')..position = Vector3(0, 3, 0);
      root.add(head);
    });

    Vector3 facing() =>
        head.globalTransform.rotated3(Vector3(0, 0, 1)).normalized();

    test('turns to a point with the head level', () async {
      final look = LookAtComponent(head, target: Vector3(2, 4, 3));
      await mount([look]);
      tick();
      expect(facing().dot(Vector3(2, 1, 3).normalized()), closeTo(1, 1e-6));
      // Turned and nodded, never rolled.
      final side = head.globalTransform.rotated3(Vector3(1, 0, 0));
      expect(side.y, closeTo(0, 1e-6));
    });

    test('stops at its limits', () async {
      final look = LookAtComponent(
        head,
        target: Vector3(5, 8, -5),
        yawLimit: 0.6,
        pitchLimit: 0.3,
      );
      await mount([look]);
      tick();
      expect(look.yaw, closeTo(0.6, 1e-6));
      expect(look.pitch, closeTo(0.3, 1e-6));
      final to = facing();
      expect(math.atan2(to.x, to.z), closeTo(0.6, 1e-5));
      expect(math.asin(to.y), closeTo(0.3, 1e-5));
    });

    test('measures its limits from the animated head', () async {
      head.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), 1);
      final look = LookAtComponent(
        head,
        target: Vector3(0, 3, 5),
        yawLimit: 0.25,
      );
      await mount([look]);
      tick();
      final to = facing();
      expect(math.atan2(to.x, to.z), closeTo(0.75, 1e-5));
    });

    test('finds the way a turned bone faces from the model', () async {
      head.rotation = Quaternion.axisAngle(
        Vector3(1, 0.4, 0.2).normalized(),
        2,
      );
      root.rotation = Quaternion.axisAngle(Vector3(0, 1, 0), 0.8);
      final front = root.globalTransform.rotated3(Vector3(0, 0, 1));
      final inHead = (head.globalTransform.clone()..invert()).rotated3(front);
      final look = LookAtComponent.facing(head, root, yawLimit: 3);
      final target = at(head) + Vector3(0.3, 0.5, -2);
      look.target = target;
      await mount([look]);
      tick();
      final now = head.globalTransform.rotated3(inHead).normalized();
      expect(now.dot((target - at(head)).normalized()), closeTo(1, 1e-5));
    });

    test('eases in, and back when there is nothing to look at', () async {
      final look = LookAtComponent(
        head,
        target: Vector3(5, 3, 5),
        smoothing: 0.5,
      );
      await mount([look]);
      tick(0.5);
      final full = math.pi / 4;
      expect(look.yaw, closeTo(full * (1 - math.exp(-1)), 1e-5));
      expect(look.requiresContinuousTick, isTrue);
      look.target = null;
      tick(0.5);
      expect(look.yaw, closeTo(full * (1 - math.exp(-1)) * math.exp(-1), 1e-5));
    });
  });

  group('modifiers', () {
    test('run lowest order first, on what the one before left', () async {
      final drop = _Drop(upper)..order = -1;
      final leg = TwoBoneIkComponent(tip, target: Vector3(0, 0, 0));
      // Added last and run first.
      await mount([leg, drop]);
      drop.by = 0.5;
      tick();
      expect(at(upper).y, closeTo(1.5, 1e-6));
      expectAt(tip, Vector3.zero());
      tick();
      expect(at(upper).y, closeTo(1.5, 1e-6));
    });

    test('leave a node that code moved where it was put', () async {
      final drop = _Drop(upper)..by = 0.5;
      await mount([drop]);
      tick();
      upper.position = Vector3(0, 9, 0);
      tick();
      expect(at(upper).y, closeTo(8.5, 1e-6));
      drop.enabled = false;
      tick();
      expect(at(upper).y, closeTo(9, 1e-6));
    });

    test('are never taken for the rest pose of a clip', () async {
      final drop = _Drop(upper)..by = 0.5;
      await mount([drop]);
      tick();
      final clip = root.createAnimationClip(slideClip('a', 0, 0, bone: 'hip'));
      clip.weight = 0;
      drop.by = 0;
      tick();
      expect(at(upper).y, closeTo(2, 1e-6));
    });
  });
}

class _Drop extends PoseModifierComponent {
  _Drop(this.bone);

  final Node bone;
  double by = 0;

  @override
  void modifyPose(double deltaSeconds) =>
      move(bone, bone.position - Vector3(0, by, 0));
}
