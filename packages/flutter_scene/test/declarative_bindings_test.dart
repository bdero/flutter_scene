// The framework-free bindings behind the declarative scene widgets, with no
// widget tree and no GPU.

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/declarative.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';

class _Behavior extends Component {
  int attached = 0;
  int detached = 0;

  @override
  void onAttach() => attached++;

  @override
  void onDetach() => detached++;
}

void main() {
  group('SceneNodeBinding', () {
    test('an unchanged update leaves the node alone', () {
      final binding = SceneNodeBinding()
        ..update(SceneNodeProps(name: 'a', position: Vector3(1, 2, 3)));
      // A transform write clears a matrix the node was handed since.
      binding.node.localTransform = Matrix4.translation(Vector3(9, 9, 9));
      binding.update(SceneNodeProps(name: 'a', position: Vector3(1, 2, 3)));
      expect(binding.node.localTransform.getTranslation(), Vector3(9, 9, 9));

      binding.update(SceneNodeProps(name: 'a', position: Vector3(4, 2, 3)));
      expect(binding.node.localTransform.getTranslation(), Vector3(4, 2, 3));
    });

    test('a matrix prop is copied', () {
      final matrix = Matrix4.translation(Vector3(1, 0, 0));
      final binding = SceneNodeBinding()
        ..update(SceneNodeProps(transform: matrix));
      matrix.setTranslation(Vector3(7, 0, 0));
      expect(binding.node.localTransform.getTranslation(), Vector3(1, 0, 0));
    });

    test('components diff by identity and detach on dispose', () {
      final binding = SceneNodeBinding();
      final keep = _Behavior();
      final drop = _Behavior();
      binding.update(SceneNodeProps(components: [keep, drop]));
      binding.update(SceneNodeProps(components: [keep]));
      expect([keep.attached, keep.detached], [1, 0]);
      expect([drop.attached, drop.detached], [1, 1]);
      binding.dispose();
      expect(keep.detached, 1);
    });

    test('attach moves the node and the controller follows the binding', () {
      final a = Node(name: 'a');
      final b = Node(name: 'b');
      final controller = SceneNodeController();
      final binding = SceneNodeBinding()
        ..update(SceneNodeProps(name: 'n', controller: controller))
        ..attachTo(a);
      expect(a.children.single, same(controller.node));
      binding.attachTo(b);
      expect(a.children, isEmpty);
      expect(b.children.single.name, 'n');
      binding.detach();
      expect(b.children, isEmpty);
      expect(controller.node, isNotNull);
      binding.dispose();
      expect(controller.node, isNull);
    });
  });

  group('SceneNodeHostBinding', () {
    test('hosts a node and leaves its contents alone', () {
      final parent = Node();
      final owned = Node(name: 'owned')..add(Node(name: 'inner'));
      final binding = SceneNodeHostBinding()..attach(owned, parent);
      expect(parent.children.single, same(owned));
      binding.detach();
      expect(parent.children, isEmpty);
      expect(owned.children.single.name, 'inner');
    });
  });

  group('KeyUsage', () {
    test('reads a browser key code', () {
      expect(KeyUsage.fromCode('KeyW'), KeyUsage.keyW);
      expect(KeyUsage.fromCode('ShiftLeft'), KeyUsage.shiftLeft);
      expect(KeyUsage.fromCode('NotAKey'), isNull);
    });
  });

  group('camera controllers', () {
    test('ask for frames only while they are still moving', () {
      final node = Node();
      final orbit = OrbitCameraController(distance: 5);
      node.addComponent(orbit);
      expect(orbit.requiresContinuousTick, isFalse);
      orbit.orbitBy(0.5, 0);
      expect(orbit.requiresContinuousTick, isTrue);
      for (var i = 0; i < 600; i++) {
        orbit.update(1 / 60);
      }
      expect(orbit.requiresContinuousTick, isFalse);
    });

    test('a held fly key keeps the camera moving', () {
      final node = Node();
      final fly = FlyCameraController();
      node.addComponent(fly);
      expect(fly.requiresContinuousTick, isFalse);
      fly.handleKeyEvent(KeyUsage.keyW, isDown: true);
      expect(fly.requiresContinuousTick, isTrue);
      fly.handleKeyEvent(KeyUsage.keyW, isDown: false);
      fly.update(1 / 60);
      expect(fly.requiresContinuousTick, isFalse);
    });
  });
}
