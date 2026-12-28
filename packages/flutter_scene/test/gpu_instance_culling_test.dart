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
  int direct = 0;

  @override
  void drawIndirect(gpu.RenderPass pass, gpu.BufferView arguments) {
    command = arguments.buffer;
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
}
