// Verifies that PunctualLightBuffer keeps froxels eligible for 24-bit
// lightChannelMask values, invalidates cached froxels when a light's
// channelMask changes, and falls back to per-object lists only when a light
// and an item both carry a mask outside 24 bits.
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/bvh.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/punctual_lights.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:vector_math/vector_math.dart';

class _StubGeometry extends Geometry {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) => throw UnsupportedError('stub');
}

class _StubMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) => throw UnsupportedError('stub');
}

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
    'froxels stay eligible for 24-bit masks, rebuild on mask change, and fall back when both sides pass bit 23',
    () {
      final buffer = PunctualLightBuffer();
      final geometry = _StubGeometry();
      final material = _StubMaterial();
      final item = RenderItem(geometry: geometry, material: material)
        ..lightChannelMask = 0x800001
        ..worldBounds = Aabb3.minMax(Vector3(-1, -1, -6), Vector3(1, 1, -4));
      final bvh = Bvh.build([item]);
      final light = PointLight(intensity: 2.0, range: 5.0, channelMask: 0x01);
      final lightNode = Node(
        localTransform: Matrix4.translationValues(0, 0, -5),
      );
      final lightComp = PointLightComponent(light);
      lightNode.addComponent(lightComp);

      final created = Set<gpu.Texture>.identity();
      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      final lighting1 = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: [item],
        bvh: bvh,
        enableFroxels: true,
      );
      if (lighting1.paramsTexture case final t?) created.add(t);
      expect(lighting1.internalBuffer, isNotNull);
      expect(buffer.debugPerObjectAssignmentCount, 0);

      final froxels1 = buffer.buildFroxels(
        cameraPosition: Vector3.zero(),
        forward: Vector3(0, 0, -1),
        right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0),
        projection: _perspective,
      )!;
      created.add(froxels1.texture);

      // Unchanged masks hit the cache.
      final lightingSame = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: [item],
        bvh: bvh,
        enableFroxels: true,
      );
      if (lightingSame.paramsTexture case final t?) created.add(t);
      final froxelsSame = buffer.buildFroxels(
        cameraPosition: Vector3.zero(),
        forward: Vector3(0, 0, -1),
        right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0),
        projection: _perspective,
      )!;
      expect(froxelsSame, same(froxels1));

      // Changing only channelMask must invalidate cached froxels while keeping
      // lazy per-object assignment skipped.
      light.channelMask = 0x02;
      final lighting2 = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: [item],
        bvh: bvh,
        enableFroxels: true,
      );
      if (lighting2.paramsTexture case final t?) created.add(t);
      expect(lighting2.internalBuffer, isNotNull);
      expect(buffer.debugPerObjectAssignmentCount, 0);

      final froxels2 = buffer.buildFroxels(
        cameraPosition: Vector3.zero(),
        forward: Vector3(0, 0, -1),
        right: Vector3(1, 0, 0),
        up: Vector3(0, 1, 0),
        projection: _perspective,
      )!;
      created.add(froxels2.texture);
      expect(froxels2, isNot(same(froxels1)));

      // Muted channelMask == 0 stays froxel-eligible without fallback.
      item.lightChannelMask = 0;
      final lightingMuted = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: [item],
        bvh: bvh,
        enableFroxels: true,
      );
      if (lightingMuted.paramsTexture case final t?) created.add(t);
      expect(lightingMuted.internalBuffer, isNotNull);
      expect(buffer.debugPerObjectAssignmentCount, 0);
      item.lightChannelMask = 0x01;

      PunctualLighting build() {
        final lighting = buffer.build(
          directionals: const [],
          primaryDirectional: null,
          points: [lightComp],
          spots: const [],
          items: [item],
          bvh: bvh,
          enableFroxels: true,
        );
        if (lighting.paramsTexture case final t?) created.add(t);
        // Reading the index texture of a clustered frame would assign the
        // per-object lists it deferred.
        if (lighting.internalBuffer != null) return lighting;
        if (lighting.indexTexture case final t?) created.add(t);
        return lighting;
      }

      // A mask outside 24 bits on one side stays clustered while the other
      // side fits, "every channel" spelled -1 included.
      for (final (lightMask, itemMask) in const [
        (1 << 24, 0x01),
        (-1, 0x01),
        (0x02, 1 << 24),
        (0x02, -1),
      ]) {
        light.channelMask = lightMask;
        item.lightChannelMask = itemMask;
        final reason = 'light $lightMask, item $itemMask';
        expect(build().internalBuffer, isNotNull, reason: reason);
        expect(buffer.debugPerObjectAssignmentCount, 0, reason: reason);
      }

      // A light and an item both outside 24 bits fall back to per-object
      // lists.
      for (final (lightMask, itemMask) in const [
        (1 << 24, -1),
        (-1, 1 << 24),
      ]) {
        light.channelMask = lightMask;
        item.lightChannelMask = itemMask;
        final reason = 'light $lightMask, item $itemMask';
        expect(build().internalBuffer, isNull, reason: reason);
        expect(
          buffer.debugPerObjectAssignmentCount,
          greaterThan(0),
          reason: reason,
        );
      }
    },
  );
}
