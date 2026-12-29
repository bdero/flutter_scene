/// Replay the benchmark flight with synchronous frame-by-frame readback.
/// Keep GPU readbacks entirely outside the throughput benchmark.
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene3d/scene.dart';
import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/instanced_city.dart';
import 'package:stress_scenes/offscreen.dart';

// Commands occupy consecutive five-word slots. Temporal recovery adds a
// second set and a trailing deferred count. The dedicated
// Hi-Z depth pass reuses the first slot before the final cull resets it.
class _Probe extends MeshGeometry {
  _Probe(MeshData data)
    : super.fromArrays(
        positions: data.positions,
        normals: data.normals,
        texCoords: data.texCoords,
        tangents: data.tangents,
        indices: data.indices,
      );

  late gpu.DeviceBuffer buffer;

  @override
  void drawIndirect(gpu.RenderPass pass, gpu.BufferView arguments) {
    buffer = arguments.buffer;
    // Only the diagnostic probe observes Scene's internal command layout.
    // ignore: invalid_use_of_internal_member
    super.drawIndirect(pass, arguments);
  }
}

Future<void> main() async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
    shaderDirectory: Directory('../../packages/scene_metal/assets/macos'),
  );
  await Scene.preload(compute: true);
  final target = ExternalRenderTarget.allocate(
    width: benchmarkWidth,
    height: benchmarkHeight,
  );
  try {
    for (final mode in CityVisibility.values) {
      final geometry = _Probe(
        InstancedCity.createTowerGeometry().extractMeshData(),
      );
      final model = InstancedCity(
        gpuCulling: true,
        visibility: mode,
        towerGeometry: geometry,
      );
      final levels = mode != CityVisibility.ids && mode != CityVisibility.packed
          ? 3
          : 1;
      final temporal = mode == CityVisibility.temporal;
      final commands = temporal ? 2 * levels : levels;
      var recovered = 0, deferred = 0;
      final lots = List<int>.filled(levels, 0);
      var triangles = 0;
      try {
        for (var frame = -benchmarkWarmup; frame < benchmarkSamples; frame++) {
          model.animate(frame * 16 / benchmarkSamples);
          model.scene.update(1 / 60);
          final submission = model.scene.renderViewsToTargets([
            RenderViewGroup([
              RenderView(camera: model.camera, externalTarget: target),
            ]),
          ]);
          await submission.whenGpuDone;
          if (submission.skipped) throw StateError('Skipped frame $frame');
          model.checkDraw();
          if (frame < 0) continue;
          final words = Uint32List.sublistView(
            await backend.readBufferAsync(
              geometry.buffer,
              lengthInBytes: 20 * commands + (temporal ? 4 : 0),
            ),
          );
          if (temporal) deferred += words[5 * commands];
          for (var level = 0; level < commands; level++) {
            final count = words[5 * level + 1];
            lots[level % levels] += count;
            if (level >= levels) recovered += count;
            triangles += count * words[5 * level] ~/ 3;
          }
        }
        if (temporal) print('$deferred deferred, $recovered recovered');
        print(
          '${mode.name} across $benchmarkSamples frames: $lots lots by level, '
          '$triangles color triangles',
        );
      } finally {
        model.scene.dispose();
      }
    }
  } finally {
    backend.host.releaseTexture(target.color);
  }
}
