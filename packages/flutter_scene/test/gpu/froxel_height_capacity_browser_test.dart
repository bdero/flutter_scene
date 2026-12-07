// Verifies that PunctualLightBuffer retains its peak froxel texture height
// across camera motion instead of reallocating the ring at row boundaries,
// and resets the high-water mark on releaseTextures().
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/scene.dart';
import 'package:scene_world_3d/src/render/bvh.dart';
import 'package:scene_world_3d/src/render/projection_params.dart';
import 'package:scene_world_3d/src/render/punctual_lights.dart';
import 'package:vector_math/vector_math.dart';

final _forward = Vector3(0, 0, -1);
final _back = Vector3(0, 0, 1);
final _right = Vector3(1, 0, 0);
final _left = Vector3(-1, 0, 0);
final _up = Vector3(0, 1, 0);

const _perspective = ProjectionParams(
  scaleX: 1.0,
  scaleY: 1.0,
  offsetX: 0.0,
  offsetY: 0.0,
  orthographic: false,
  near: 0.1,
  far: 1000.0,
);

List<PointLightComponent> _makeClusterLights(int count) => [
  for (var i = 0; i < count; i++)
    () {
      final gx = i % 8;
      final gy = (i ~/ 8) % 4;
      final gz = i ~/ 32;
      final node = Node(
        localTransform: Matrix4.translationValues(
          (gx - 3.5) * 1.4,
          (gy - 1.5) * 1.4,
          -4.0 - gz * 4.0,
        ),
      );
      final comp = PointLightComponent(PointLight(intensity: 2.0, range: 3.0));
      node.addComponent(comp);
      return comp;
    }(),
];

void main() {
  setUpAll(gpu.initializeGpuBackend);

  test(
    'froxel texture height stays at high-water mark until releaseTextures',
    () {
      final buffer = PunctualLightBuffer();
      final denseLights = _makeClusterLights(64);
      final emptyBvh = Bvh.build(const []);
      final created = Set<gpu.Texture>.identity();

      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      FroxelLighting renderView(Vector3 position, {bool facingCluster = true}) {
        final lighting = buffer.build(
          directionals: const [],
          primaryDirectional: null,
          points: denseLights,
          spots: const [],
          items: const [],
          bvh: emptyBvh,
          enableFroxels: true,
        );
        if (lighting.paramsTexture case final t?) created.add(t);
        if (lighting.indexTexture case final t?) created.add(t);
        final froxels = buffer.buildFroxels(
          cameraPosition: position,
          forward: facingCluster ? _forward : _back,
          right: facingCluster ? _right : _left,
          up: _up,
          projection: _perspective,
        )!;
        created.add(froxels.texture);
        return froxels;
      }

      // Warm every slot of the froxel ring facing the dense cluster (height > 3).
      final warmSlots = Set<gpu.Texture>.identity();
      late int peakHeight;
      for (var frame = 0; frame < 8; frame++) {
        final froxels = renderView(Vector3(frame * 0.01, 0, 0));
        if (frame == 0) {
          peakHeight = froxels.height;
          expect(peakHeight, greaterThan(3));
        } else {
          expect(froxels.height, peakHeight);
        }
        expect(froxels.texture.height, peakHeight);
        warmSlots.add(froxels.texture);
      }

      // Alternate between facing the cluster and turning away (zero lights in
      // view): height stays at peak and every frame reuses an existing slot.
      for (var frame = 0; frame < 16; frame++) {
        final dense = (frame ~/ 2).isEven;
        final froxels = renderView(
          dense
              ? Vector3(frame * 0.01, 0, 0)
              : Vector3(0, 0, 50.0 + frame * 0.1),
          facingCluster: dense,
        );
        expect(froxels.height, peakHeight);
        expect(froxels.texture.height, peakHeight);
        expect(warmSlots, contains(froxels.texture));
      }

      // releaseTextures drops the ring and resets the high-water height.
      buffer.releaseTextures();
      final afterReset = renderView(Vector3(0, 0, 50.0), facingCluster: false);
      expect(afterReset.height, lessThan(peakHeight));
      expect(afterReset.texture.height, afterReset.height);
      expect(warmSlots, isNot(contains(afterReset.texture)));
    },
  );
}
