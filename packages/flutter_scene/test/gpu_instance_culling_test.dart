@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

// Observe the draw itself. A color image alone cannot distinguish a correct
// cull from a full-capacity draw clipped by the rasterizer.
class _Triangle extends MeshGeometry {
  _Triangle(bool indexed)
    : super.fromArrays(
        positions: Float32List.fromList([-.5, -.5, 0, .5, -.5, 0, 0, .5, 0]),
        indices: indexed ? [0, 1, 2] : null,
      );

  gpu.DeviceBuffer? command;
  int offset = 0;
  int direct = 0;

  @override
  void drawIndirect(gpu.RenderPass pass, gpu.BufferView arguments) {
    command = arguments.buffer;
    offset = arguments.offsetInBytes;
    super.drawIndirect(pass, arguments);
  }

  @override
  void draw(gpu.RenderPass pass, {int instanceCount = 1}) {
    direct += instanceCount;
    super.draw(pass, instanceCount: instanceCount);
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final available = gpuAvailable();
  setUpAll(() async {
    if (available) await Scene.preload(compute: true);
  });
  for (final indexed in [false, true]) {
    test(
      'instance count follows visibility (indexed: $indexed)',
      () async {
        final geometry = _Triangle(indexed);
        final mesh = InstancedMesh(
          geometry: geometry,
          material: UnlitMaterial(),
          gpuCullInstances: true,
        );
        // The aggregate straddles the frustum even when all copies miss it.
        // The last record is in the partially occupied second workgroup.
        for (var i = 0; i < 64; i++) {
          mesh.addInstance(
            Matrix4.translationValues(i.isEven ? -20 : 20, 0, 0),
          );
        }
        mesh.addInstance(Matrix4.identity(), color: Vector4(1, 0, 0, 1));
        final node = Node()..addComponent(InstancedMeshComponent(mesh));
        final scene = Scene()..add(node);
        final target = ExternalRenderTarget.allocate(width: 64, height: 64);
        addTearDown(() {
          scene.dispose();
          gpu.gpuHost.releaseTexture(target.color);
        });
        final camera = PerspectiveCamera();
        Future<void> check(int count, {bool forceDirect = false}) async {
          geometry.command = null;
          geometry.direct = 0;
          scene.update(1 / 60);
          final frame = scene.renderViewsToTargets([
            RenderViewGroup([
              RenderView(camera: camera, externalTarget: target),
            ]),
          ]);
          await frame.whenGpuDone;
          expect(frame.skipped, isFalse);
          final indirect =
              !forceDirect && gpu.supportsCompute && gpu.supportsIndirectDraw;
          expect(
            scene.renderStats.latest!.counters.indirectDraws,
            indirect ? 1 : 0,
          );
          expect(geometry.direct, indirect ? 0 : count);
          if (!indirect) {
            expect(geometry.command, isNull);
          } else if (gpu.supportsBufferReadback) {
            final bytes = await gpu.readBufferAsync(
              geometry.command!,
              lengthInBytes: indexed ? 20 : 16,
            );
            expect(Uint32List.sublistView(bytes), [
              3,
              count,
              0,
              0,
              if (indexed) 0,
            ]);
          }
        }

        await check(1);
        node.position = Vector3(10, 0, 0);
        await check(0);
        node.position = Vector3.zero();
        mesh.setInstanceTransform(0, Matrix4.translationValues(1, 0, 0));
        await check(2);
        mesh.drawSelector = (_) => const MeshDrawSelection(instanceCount: 1);
        await check(1, forceDirect: true);
        mesh.drawSelector = null;
        await check(2);
        mesh.setInstanceTransform(0, Matrix4.diagonal3Values(-1, 1, 1));
        await check(2, forceDirect: true);
      },
      skip: available
          ? null
          : 'Requires --enable-impeller --enable-flutter-gpu.',
    );
  }

  for (final mode in InstanceOcclusion.values) {
    test('LOD commands follow a moving occluder with ${mode.name}', () async {
      if (!gpu.supportsCompute ||
          !gpu.supportsIndirectDraw ||
          !gpu.supportsRenderStorageBuffers ||
          !gpu.supportsBufferReadback) {
        markTestSkipped(
          'Requires compute, indirect, vertex storage and readback',
        );
        return;
      }
      if (mode != InstanceOcclusion.depthPrepass &&
          !gpu.supportsComputeDepthSampling) {
        markTestSkipped('Requires device depth sampling in compute');
        return;
      }
      final near = _Triangle(true), far = _Triangle(false);
      final mesh = InstancedMesh(
        geometry: near,
        material: UnlitMaterial()..doubleSided = true,
        gpuLods: [InstanceLod(geometry: far, belowPixels: 32)],
        gpuOcclusionMode: mode,
      );
      final wall = Matrix4.diagonal3Values(2, 2, 1);
      mesh.addInstance(wall);
      mesh.addInstance(Matrix4.translationValues(0, 0, -8));
      final scene = Scene()
        ..antiAliasingMode = AntiAliasingMode.none
        ..add(Node()..addComponent(InstancedMeshComponent(mesh)));
      final target = ExternalRenderTarget.allocate(width: 129, height: 127);
      addTearDown(() {
        scene.dispose();
        gpu.gpuHost.releaseTexture(target.color);
      });
      final camera = PerspectiveCamera()
        ..position = Vector3(0, 0, 3)
        ..target = Vector3.zero();
      Future<void> check(
        int expectedNear,
        int expectedFar, {
        int recovered = 0,
        int deferred = 0,
      }) async {
        scene.update(1 / 60);
        final frame = scene.renderViewsToTargets([
          RenderViewGroup([RenderView(camera: camera, externalTarget: target)]),
        ]);
        await frame.whenGpuDone;
        expect(frame.skipped, isFalse);

        final counters = scene.renderStats.latest!.counters;
        final temporal = mode == InstanceOcclusion.temporal;
        expect(
          counters.instanceDepthSplits,
          mode == InstanceOcclusion.depthPrepass ? 0 : 1,
        );
        expect(counters.instanceIdDraws, switch (mode) {
          InstanceOcclusion.depthPrepass => 3,
          InstanceOcclusion.lodFirst => 2,
          InstanceOcclusion.temporal => 4,
        });
        expect(far.command, same(near.command));
        expect(near.offset, temporal ? 40 : 0);
        expect(far.offset, temporal ? 60 : 20);
        final bytes = await gpu.readBufferAsync(
          near.command!,
          lengthInBytes: temporal ? 84 : 40,
        );
        expect(Uint32List.sublistView(bytes), [
          3,
          expectedNear,
          0,
          0,
          0,
          3,
          expectedFar,
          0,
          0,
          0,
          if (temporal) ...[3, 0, 0, 0, 0, 3, recovered, 0, 0, 0, deferred],
        ]);
      }

      if (mode == InstanceOcclusion.temporal) {
        // Cold frame draws both. A stationary frame defers the hidden one.
        await check(1, 1);
        await check(1, 0, deferred: 1);
        // The previous view is now wrong. Recover in the same frame.
        mesh.setInstanceTransform(0, Matrix4.translationValues(10, 0, 0));
        await check(0, 0, deferred: 1, recovered: 1);
        await check(0, 1);
      } else {
        await check(1, 0);
        mesh.setInstanceTransform(0, Matrix4.translationValues(10, 0, 0));
        await check(0, 1);
        mesh.setInstanceTransform(0, wall);
        await check(1, 0);
      }
    }, skip: available ? null : 'Requires a GPU.');
  }
}
