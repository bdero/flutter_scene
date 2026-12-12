// Verifies that PunctualLightBuffer reuses cached froxels across radiance-only
// light changes (intensity, color, falloff) on a static camera, while
// invalidating on spatial or membership changes (position, range, count).
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/bvh.dart';
import 'package:scene_world_3d/src/render/projection_params.dart';
import 'package:scene_world_3d/src/render/punctual_lights.dart';
import 'package:vector_math/vector_math.dart';

const _perspective = ProjectionParams(
  scaleX: 1.0,
  scaleY: 1.0,
  offsetX: 0.0,
  offsetY: 0.0,
  orthographic: false,
  near: 0.1,
  far: 1000.0,
);

void main() {
  setUpAll(gpu.initializeGpuBackend);

  test(
    'radiance-only light edits reuse cached froxels while spatial edits rebuild',
    () {
      final buffer = PunctualLightBuffer();
      final emptyBvh = Bvh.build(const []);
      final created = Set<gpu.Texture>.identity();
      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      final point = PointLight(
        color: Vector3(1.0, 0.8, 0.5),
        intensity: 2.0,
        range: 4.0,
      );
      final pointNode = Node(
        localTransform: Matrix4.translationValues(0, 0, -5),
      );
      final pointComp = PointLightComponent(point);
      pointNode.addComponent(pointComp);

      final unranged = PointLight(intensity: 1.0, range: 0.0);
      final unrangedNode = Node(
        localTransform: Matrix4.translationValues(2, 0, -6),
      );
      final unrangedComp = PointLightComponent(unranged);
      unrangedNode.addComponent(unrangedComp);

      FroxelLighting step(List<PointLightComponent> points) {
        final lighting = buffer.build(
          directionals: const [],
          primaryDirectional: null,
          points: points,
          spots: const [],
          items: const [],
          bvh: emptyBvh,
          enableFroxels: true,
        );
        if (lighting.paramsTexture case final t?) created.add(t);
        if (lighting.indexTexture case final t?) created.add(t);
        final froxels = buffer.buildFroxels(
          cameraPosition: Vector3.zero(),
          forward: Vector3(0, 0, -1),
          right: Vector3(1, 0, 0),
          up: Vector3(0, 1, 0),
          projection: _perspective,
        )!;
        created.add(froxels.texture);
        return froxels;
      }

      final initial = step([pointComp, unrangedComp]);

      // Flickering intensity, color, and falloff leave spatial bounds intact.
      point.intensity = 3.5;
      point.color = Vector3(1.0, 0.6, 0.3);
      point.falloffExponent = 1.5;
      final afterRadiance = step([pointComp, unrangedComp]);
      expect(afterRadiance, same(initial));

      // Changing range alters the influence sphere -> must rebuild.
      point.range = 6.0;
      final afterRange = step([pointComp, unrangedComp]);
      expect(afterRange, isNot(same(initial)));

      // Moving a bounded light -> must rebuild.
      pointNode.localTransform = Matrix4.translationValues(1.5, 0, -5);
      final afterMove = step([pointComp, unrangedComp]);
      expect(afterMove, isNot(same(afterRange)));

      // Moving an unranged light along Z only -> must rebuild.
      unrangedNode.localTransform = Matrix4.translationValues(2, 0, -9);
      final afterUnrangedZ = step([pointComp, unrangedComp]);
      expect(afterUnrangedZ, isNot(same(afterMove)));

      // Dropping to zero lights and returning must rebuild.
      final empty = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: const [],
        spots: const [],
        items: const [],
        bvh: emptyBvh,
        enableFroxels: true,
      );
      expect(empty.paramsCount, 0);
      final afterReturn = step([pointComp, unrangedComp]);
      expect(afterReturn, isNot(same(afterUnrangedZ)));
    },
  );
}
