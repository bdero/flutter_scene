import 'dart:math' as math;

// ignore: implementation_imports
import 'package:scene_world_3d/src/animation.dart' show DecomposedTransform;
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/node_2d.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// Matrix4 and Quaternion store float32, so readbacks hold to about 1e-7.
void _expectVector2(Vector2 actual, Vector2 expected) {
  expect(actual.x, closeTo(expected.x, 1e-6));
  expect(actual.y, closeTo(expected.y, 1e-6));
}

// Where [node] maps its local point [p] in world space.
Vector2 _world(Node node, Vector2 p) {
  final v = node.globalTransform.transform3(Vector3(p.x, p.y, 0));
  return Vector2(v.x, v.y);
}

void main() {
  test('components read back as written and build the matrix', () {
    final node = Node2D(
      position: Vector2(3, -2),
      rotation: 0.5,
      scale: Vector2(2, 0.5),
    );
    _expectVector2(node.position2D, Vector2(3, -2));
    expect(node.rotation2D, 0.5);
    _expectVector2(node.scale2D, Vector2(2, 0.5));
    // The local x axis turned counterclockwise and scaled.
    _expectVector2(
      _world(node, Vector2(1, 0)),
      Vector2(3 + 2 * math.cos(0.5), -2 + 2 * math.sin(0.5)),
    );
    _expectVector2(
      _world(node, Vector2(0, 1)),
      Vector2(3 - 0.5 * math.sin(0.5), -2 + 0.5 * math.cos(0.5)),
    );
  });

  test('a negative scale reads back as written', () {
    final node = Node2D(scale: Vector2(-1, 2), rotation: 0.25);
    _expectVector2(node.scale2D, Vector2(-1, 2));
    expect(node.rotation2D, 0.25);
    _expectVector2(
      _world(node, Vector2(1, 0)),
      Vector2(-math.cos(0.25), -math.sin(0.25)),
    );
  });

  test('skew leans the y axis and survives a round trip through a matrix', () {
    final node = Node2D(rotation: 0.3, scale: Vector2(1.5, 0.75), skew: 0.4);
    final copy = Node2D()..localTransform = node.localTransform.clone();
    expect(copy.rotation2D, closeTo(0.3, 1e-6));
    _expectVector2(copy.scale2D, Vector2(1.5, 0.75));
    expect(copy.skew2D, closeTo(0.4, 1e-6));
    _expectVector2(
      _world(node, Vector2(0, 1)),
      Vector2(-0.75 * math.sin(0.7), 0.75 * math.cos(0.7)),
    );
  });

  test('z and scale z stay pinned whichever way the transform is set', () {
    final node = Node2D()
      ..position = Vector3(1, 2, 3)
      ..scale = Vector3(2, 3, 4);
    expect(node.position, Vector3(1, 2, 0));
    expect(node.localTransform.storage[10], 1);
    _expectVector2(node.scale2D, Vector2(2, 3));

    node.rotation = Quaternion.axisAngle(Vector3(0, 0, 1), 0.6);
    expect(node.rotation2D, closeTo(0.6, 1e-6));

    node.localTransform =
        Matrix4.translationValues(4, 5, 6) * Matrix4.rotationX(0.5);
    expect(node.position, Vector3(4, 5, 0));
    final m = node.localTransform.storage;
    expect([m[2], m[6], m[8], m[9], m[14]], everyElement(0));
    expect(m[10], 1);
  });

  test('in-place edits and authored poses update the components', () {
    final node = Node2D()
      ..mutateLocalTransform((m) => m.translateByVector3(Vector3(2, 1, 9)));
    _expectVector2(node.position2D, Vector2(2, 1));
    expect(node.position.z, 0);

    node.setLocalTransformTrs(
      DecomposedTransform(
        translation: Vector3(1, 1, 1),
        rotation: Quaternion.axisAngle(Vector3(0, 0, 1), -0.4),
        scale: Vector3(-2, 1, 1),
      ),
    );
    _expectVector2(node.position2D, Vector2(1, 1));
    expect(node.rotation2D, closeTo(-0.4, 1e-6));
    _expectVector2(node.scale2D, Vector2(-2, 1));
  });

  group('global components under a transformed parent', () {
    late Node2D parent;
    late Node2D child;

    setUp(() {
      parent = Node2D(
        position: Vector2(10, 5),
        rotation: math.pi / 2,
        scale: Vector2(2, 2),
      );
      child = Node2D(position: Vector2(1, 0));
      parent.add(child);
    });

    test('read through the parent', () {
      _expectVector2(child.globalPosition2D, Vector2(10, 7));
      expect(child.globalRotation2D, closeTo(math.pi / 2, 1e-6));
      _expectVector2(child.globalScale2D, Vector2(2, 2));
    });

    test('write back through the parent', () {
      child.globalPosition2D = Vector2(4, 1);
      _expectVector2(child.globalPosition2D, Vector2(4, 1));
      child.globalRotation2D = 0.2;
      expect(child.globalRotation2D, closeTo(0.2, 1e-6));
      expect(child.rotation2D, closeTo(0.2 - math.pi / 2, 1e-6));
      child.globalScale2D = Vector2(3, 1);
      _expectVector2(child.globalScale2D, Vector2(3, 1));
      _expectVector2(child.globalPosition2D, Vector2(4, 1));
    });

    test('lookAt2D points the x axis at a world position', () {
      child.lookAt2D(Vector2(10, 17));
      expect(child.globalRotation2D, closeTo(math.pi / 2, 1e-6));
      child.lookAt2D(Vector2(0, 7));
      expect(child.globalRotation2D.abs(), closeTo(math.pi, 1e-6));
    });
  });

  test('a 2D node under a 3D node composes the full transform', () {
    final stand = Node(localTransform: Matrix4.rotationY(0.7));
    final label = Node2D(position: Vector2(1, 2));
    stand.add(label);
    final expected =
        Matrix4.rotationY(0.7) * Matrix4.translationValues(1, 2, 0);
    for (var i = 0; i < 16; i++) {
      expect(
        label.globalTransform.storage[i],
        closeTo(expected.storage[i], 1e-6),
      );
    }
  });
}
