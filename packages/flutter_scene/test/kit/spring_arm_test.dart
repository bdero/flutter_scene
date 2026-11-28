import 'dart:math' as math;
import 'dart:typed_data';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

class _TestBlockGeometry extends Geometry {
  _TestBlockGeometry({double halfSize = 1.0}) {
    primitiveType = gpu.PrimitiveType.triangle;
    _positions = Float32List.fromList([
      -halfSize,
      -halfSize,
      0,
      halfSize,
      -halfSize,
      0,
      halfSize,
      halfSize,
      0,
      -halfSize,
      -halfSize,
      0,
      halfSize,
      halfSize,
      0,
      -halfSize,
      halfSize,
      0,
    ]);
    setLocalBounds(
      vm.Aabb3.minMax(
        vm.Vector3(-halfSize, -halfSize, -halfSize),
        vm.Vector3(halfSize, halfSize, halfSize),
      ),
      null,
    );
  }

  late final Float32List _positions;

  @override
  ({
    ByteData? vertices,
    Float32List? positions,
    Float32List? texCoords,
    ByteData? indices,
    gpu.IndexType indexType,
    int vertexCount,
    int indexCount,
  })
  get cpuMeshData => (
    vertices: null,
    positions: _positions,
    texCoords: null,
    indices: null,
    indexType: gpu.IndexType.int16,
    vertexCount: _positions.length ~/ 3,
    indexCount: 0,
  );

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    vm.Matrix4 modelTransform,
    vm.Matrix4 cameraTransform,
    vm.Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {}
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('SpringArmComponent', () {
    test('computes unoccluded socket transform at target length', () {
      final node = Node()..position = vm.Vector3(10, 0, 10);
      final arm = SpringArmComponent(
        targetLength: 5.0,
        targetOffset: vm.Vector3(0, 2, 0),
        socketOffset: vm.Vector3(1, 0, 0),
      );
      node.addComponent(arm);
      arm.onMount();

      final xform = arm.socketTransform;
      final pos = (xform * vm.Vector4(0, 0, 0, 1)).xyz;

      expect(pos.x, closeTo(11.0, 0.001));
      expect(pos.y, closeTo(2.0, 0.001));
      expect(pos.z, closeTo(15.0, 0.001));
    });

    test('drives camera node under parent transform without drift', () {
      final root = Node();
      final parentNode = Node()
        ..localTransform = (vm.Matrix4.identity()
          ..setTranslation(vm.Vector3(10.0, 0.0, 0.0))
          ..scaleByVector3(vm.Vector3(1.0, 1.0, -1.0)));
      root.add(parentNode);

      final characterNode = Node()..position = vm.Vector3(0, 0, 5);
      parentNode.add(characterNode);

      final cameraNode = Node();
      parentNode.add(cameraNode);

      final arm = SpringArmComponent(
        targetLength: 4.0,
        targetOffset: vm.Vector3(0, 1, 0),
        cameraNode: cameraNode,
      );
      characterNode.addComponent(arm);

      arm.update(0.1);

      final expectedWorldPos =
          (arm.socketTransform * vm.Vector4(0, 0, 0, 1)).xyz;
      final actualWorldPos =
          (cameraNode.globalTransform * vm.Vector4(0, 0, 0, 1)).xyz;

      expect(actualWorldPos.x, closeTo(expectedWorldPos.x, 0.001));
      expect(actualWorldPos.y, closeTo(expectedWorldPos.y, 0.001));
      expect(actualWorldPos.z, closeTo(expectedWorldPos.z, 0.001));
    });

    test('excludes character node itself from raycast occlusion', () {
      final root = Node();
      final characterNode = Node(
        mesh: Mesh(_TestBlockGeometry(halfSize: 2.0), UnlitMaterial()),
      )..position = vm.Vector3.zero();
      root.add(characterNode);

      final arm = SpringArmComponent(
        targetLength: 5.0,
        targetOffset: vm.Vector3(0, 0.5, 0),
      );
      characterNode.addComponent(arm);

      arm.update(0.1);

      expect(arm.currentLength, closeTo(5.0, 0.01));
    });

    test('supports independent yaw and pitch boom rotation', () {
      final characterNode = Node()..position = vm.Vector3(5, 0, 5);
      // Turn character by 90 degrees
      characterNode.rotation = vm.Quaternion.axisAngle(
        vm.Vector3(0, 1, 0),
        math.pi / 2,
      );

      final arm = SpringArmComponent(
        targetLength: 4.0,
        inheritYaw: false,
        inheritPitch: false,
        yaw: 0.0,
        pitch: 0.0,
      );
      characterNode.addComponent(arm);

      arm.update(0.1);

      final socketPos = (arm.socketTransform * vm.Vector4(0, 0, 0, 1)).xyz;
      // Socket should be offset by +Z (behind character along world -Z forward), not +X
      expect(socketPos.x, closeTo(5.0, 0.01));
      expect(socketPos.y, closeTo(1.5, 0.01));
      expect(socketPos.z, closeTo(9.0, 0.01));
    });

    test('an inherited pitch looks where the owner looks', () {
      final characterNode = Node()
        ..rotation = vm.Quaternion.axisAngle(vm.Vector3(1, 0, 0), 0.4);
      final arm = SpringArmComponent(
        targetLength: 4.0,
        targetOffset: vm.Vector3.zero(),
        inheritYaw: false,
      );
      characterNode.addComponent(arm);
      arm.update(0.1);

      final ownerForward = characterNode.globalTransform.transformed3(
        vm.Vector3(0, 0, -1),
      )..normalize();
      final eye = (arm.socketTransform * vm.Vector4(0, 0, 0, 1)).xyz;
      final cameraForward =
          (characterNode.globalTransform.getTranslation() - eye)..normalize();
      expect(ownerForward.y, closeTo(math.sin(0.4), 1e-4));
      expect(cameraForward.y, closeTo(ownerForward.y, 1e-4));
      expect(cameraForward.z, closeTo(ownerForward.z, 1e-4));
    });

    test('empirical simulation of movement and camera dragging', () {
      final root = Node();
      final characterNode = Node()..position = vm.Vector3(0, 0.9, 0);

      final cameraNode = Node();
      root.add(characterNode);
      root.add(cameraNode);

      final controller = ThirdPersonControllerComponent(
        walkSpeed: 5.0,
        groundPlaneHeight: 0.0,
      );
      characterNode.addComponent(controller);

      final arm = SpringArmComponent(
        targetLength: 5.5,
        targetOffset: vm.Vector3(0, 1.4, 0),
        enablePositionLag: false,
        cameraNode: cameraNode,
        inheritYaw: false,
        inheritPitch: false,
        yaw: 0.0,
        pitch: 0.28,
      );
      characterNode.addComponent(arm);

      // Simulate 30 frames:
      for (var frame = 0; frame < 30; frame++) {
        // Frame 10-20: User presses W (move forward)
        if (frame >= 10 && frame < 20) {
          controller.setMoveInput(vm.Vector2(0, 1), cameraHeadingYaw: arm.yaw);
        } else {
          controller.setMoveInput(vm.Vector2.zero(), cameraHeadingYaw: arm.yaw);
        }

        // Frame 5-15: User drags camera yaw
        if (frame >= 5 && frame < 15) {
          arm.yaw += 0.05;
        }

        controller.fixedUpdate(0.016);
        arm.update(0.016);

        final pivotPos = characterNode.position + arm.targetOffset;
        final camPos =
            (cameraNode.globalTransform * vm.Vector4(0, 0, 0, 1)).xyz;

        expect((camPos - pivotPos).length, closeTo(5.5, 0.05));
      }
    });
  });
}
