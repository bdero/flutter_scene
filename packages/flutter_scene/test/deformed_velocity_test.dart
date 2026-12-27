// The motion vectors of meshes with morph targets, joints or two sides.
//
//   flutter test --enable-impeller --enable-flutter-gpu test/deformed_velocity_test.dart
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' as vm;

// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'support/gpu_available.dart';

const int _size = 128;

class _VelocityReader extends CustomRenderPass {
  gpu.Texture? velocity;

  @override
  String get name => 'velocity_reader';

  @override
  RenderStage get stage => RenderStage.afterScene;

  // The depth prepass writes the motion of plain meshes itself, but not beside
  // normals.
  @override
  Set<RenderInput> get inputs => const {
    RenderInput.velocity,
    RenderInput.normals,
  };

  @override
  void execute(RenderPassContext context) => velocity = context.velocityTexture;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? false
      : 'needs --enable-impeller --enable-flutter-gpu';
  final step = vm.Vector3(0.05, 0, 0);
  final camera = PerspectiveCamera(
    position: vm.Vector3(0.6, 1.1, 3),
    target: vm.Vector3.zero(),
  );
  late Scene scene;
  late _VelocityReader reader;

  setUpAll(() async {
    if (noGpu != false) return;
    await Scene.initializeStaticResources();
  });
  setUp(() {
    if (noGpu != false) return;
    reader = _VelocityReader();
    scene = Scene()
      ..maxGpuFramesInFlight = 0
      ..antiAliasingMode = AntiAliasingMode.none
      ..addRenderPass(reader);
  });

  Future<Float32List> draw() async {
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: ui.Rect.fromLTWH(0, 0, _size.toDouble(), _size.toDouble()),
    );
    recorder.endRecording().dispose();
    // It may be read before the GPU has finished it, so it counts once it stays
    // the same.
    var last = Float32List(0);
    for (var same = 0; same < 3;) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
      final image = reader.velocity!.asHostImage() as ui.Image;
      final bytes = await image.toByteData(
        format: ui.ImageByteFormat.rawExtendedRgba128,
      );
      image.dispose();
      final next = bytes!.buffer.asFloat32List();
      same = listEquals(last, next) ? same + 1 : 0;
      last = next;
    }
    return last;
  }

  // Draws [node] a few times, then once more after [move].
  Future<Float32List> motionAfter(Node node, void Function() move) async {
    scene.add(node);
    for (var i = 0; i < 8; i++) {
      scene.update(0);
      await draw();
    }
    move();
    scene.update(0);
    final result = await draw();
    scene.remove(node);
    return result;
  }

  int movingPixels(Float32List motion) {
    var count = 0;
    for (var i = 2; i < motion.length; i += 4) {
      if (motion[i] > 0.5) count++;
    }
    return count;
  }

  void expectSameMotion(Float32List actual, Float32List expected) {
    var off = 0;
    for (var i = 0; i < expected.length; i += 4) {
      final isSame =
          (expected[i + 2] - actual[i + 2]).abs() < 0.5 &&
          (expected[i] - actual[i]).abs() < 0.001 &&
          (expected[i + 1] - actual[i + 1]).abs() < 0.001;
      if (!isSame) off++;
    }
    final count = movingPixels(expected);
    printOnFailure('$count should move, ${movingPixels(actual)} do, $off off');
    expect(count, greaterThan(1000));
    expect(off, lessThan(count ~/ 50));
  }

  // A sphere bound to one joint if [skinned]. If [morphed], it has one target
  // that moves it by [step] at a weight of 1.
  Mesh createDeformingMesh({required bool skinned, bool morphed = true}) {
    final data = SphereGeometry(radius: 1).extractMeshData();
    final count = data.positions.length ~/ 3;
    final deltas = Float32List(count * 3);
    for (var i = 0; i < deltas.length; i += 3) {
      deltas.setAll(i, step.storage);
    }
    final morphTargets = MorphTargetData(
      vertexCount: count,
      targetCount: 1,
      positionDeltas: deltas,
    );
    final stride = skinned ? 26 : 18;
    final vertices = Float32List(count * stride);
    for (var v = 0; v < count; v++) {
      vertices
        ..setRange(v * stride, v * stride + 3, data.positions, v * 3)
        ..setRange(v * stride + 3, v * stride + 6, data.normals!, v * 3)
        ..fillRange(v * stride + 10, v * stride + 14, 1);
      if (skinned) vertices[v * stride + 22] = 1;
    }
    final Geometry geometry = !morphed
        ? SkinnedGeometry()
        : skinned
        ? MorphedSkinnedGeometry(morphTargets)
        : MorphedUnskinnedGeometry(morphTargets);
    geometry.uploadVertexData(
      vertices,
      count,
      Uint32List.fromList(data.indices!),
      indexType: gpu.IndexType.int32,
    );
    return Mesh(geometry, PhysicallyBasedMaterial());
  }

  test('a character moves with its joints wherever its node is', () async {
    final plain = Node(
      mesh: Mesh(SphereGeometry(radius: 1), PhysicallyBasedMaterial()),
    );
    final moved = await motionAfter(
      plain,
      () => plain.localTransform = vm.Matrix4.translation(step),
    );
    final joint = Node();
    scene.add(joint);
    final character = Node(
      mesh: createDeformingMesh(skinned: true, morphed: false),
      localTransform: vm.Matrix4.translationValues(0.4, 0, 0),
    );
    character.skin = Skin()
      ..joints.add(joint)
      ..inverseBindMatrices.add(vm.Matrix4.identity());
    expectSameMotion(
      await motionAfter(
        character,
        () => joint.localTransform = vm.Matrix4.translation(step),
      ),
      moved,
    );
  }, skip: noGpu);

  test('a double-sided mesh moves seen from behind', () async {
    Future<Float32List> moved({required bool turned}) {
      final node = Node(
        mesh: Mesh(
          PlaneGeometry(width: 2, depth: 2),
          PhysicallyBasedMaterial()..doubleSided = true,
        ),
      );
      vm.Matrix4 at(vm.Vector3 position) =>
          vm.Matrix4.translation(position)..rotateX(turned ? math.pi : 0);
      node.localTransform = at(vm.Vector3.zero());
      return motionAfter(node, () => node.localTransform = at(step));
    }

    expectSameMotion(await moved(turned: true), await moved(turned: false));
  }, skip: noGpu);

  for (final skinned in [false, true]) {
    test(
      'a morph target moves ${skinned ? 'a character' : 'a mesh'}',
      () async {
        final joint = Node();
        Node create() {
          final node = Node(mesh: createDeformingMesh(skinned: skinned));
          if (skinned) {
            // The joints place it, so where its node is does not matter.
            node.localTransform = vm.Matrix4.translationValues(0.4, 0, 0);
            node.skin = Skin()
              ..joints.add(joint)
              ..inverseBindMatrices.add(vm.Matrix4.identity());
          }
          return node;
        }

        final plain = Node(
          mesh: Mesh(SphereGeometry(radius: 1), PhysicallyBasedMaterial()),
        );
        final moved = await motionAfter(
          plain,
          () => plain.localTransform = vm.Matrix4.translation(step),
        );
        if (skinned) scene.add(joint);
        for (final move in <void Function(Node)>[
          (node) => (skinned ? joint : node).localTransform =
              vm.Matrix4.translation(step),
          (node) => node.setMorphWeights([1]),
        ]) {
          joint.localTransform = vm.Matrix4.identity();
          final node = create();
          expectSameMotion(await motionAfter(node, () => move(node)), moved);
        }
      },
      skip: noGpu,
    );
  }
}
