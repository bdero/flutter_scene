// Verifies that PunctualLightBuffer defers per-object light assignment and
// index-texture upload on froxel-eligible frames until a consumer actually
// falls back to per-object lists.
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
import 'package:scene_world_3d/src/render/render_scene.dart';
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
    'froxel-eligible frames defer per-object culling and index upload until requested',
    () {
      final buffer = PunctualLightBuffer();
      final geometry = _StubGeometry();
      final material = _StubMaterial();
      final items = [
        RenderItem(geometry: geometry, material: material)
          ..worldBounds = Aabb3.minMax(
            Vector3(-0.5, -0.5, -5.5),
            Vector3(0.5, 0.5, -4.5),
          )
          ..lightListOffset = 99
          ..lightListCount = 7,
        RenderItem(geometry: geometry, material: material)
          ..worldBounds = Aabb3.minMax(
            Vector3(20.0, -0.5, -5.5),
            Vector3(21.0, 0.5, -4.5),
          ),
      ];
      final bvh = Bvh.build(items);
      final lightNode = Node(
        localTransform: Matrix4.translationValues(0, 0, -5),
      );
      final lightComp = PointLightComponent(PointLight(range: 3.0));
      lightNode.addComponent(lightComp);

      final created = Set<gpu.Texture>.identity();
      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      // Clustered frames move the light every frame yet never touch per-object
      // assignment or allocate the per-object index ring.
      late PunctualLighting previousLighting;
      for (var frame = 0; frame < 3; frame++) {
        lightNode.localTransform = Matrix4.translationValues(
          frame * 0.1,
          0,
          -5,
        );
        final lighting = buffer.build(
          directionals: const [],
          primaryDirectional: null,
          points: [lightComp],
          spots: const [],
          items: items,
          bvh: bvh,
          enableFroxels: true,
        );
        if (lighting.paramsTexture case final t?) created.add(t);
        final froxels = buffer.buildFroxels(
          cameraPosition: Vector3.zero(),
          forward: Vector3(0, 0, -1),
          right: Vector3(1, 0, 0),
          up: Vector3(0, 1, 0),
          projection: _perspective,
        )!;
        created.add(froxels.texture);
        previousLighting = lighting;
      }

      expect(buffer.debugPerObjectAssignmentCount, 0);
      expect(buffer.debugHoldsIndexTextures, isFalse);
      // Sentinel slices stayed untouched while only froxels were built.
      expect(items[0].lightListOffset, 99);
      expect(items[0].lightListCount, 7);

      // Start a new frame; reading indexTexture from an older frame's handle
      // is a safe no-op and does not trigger assignment.
      final fallbackLighting = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: items,
        bvh: bvh,
        enableFroxels: true,
      );
      if (fallbackLighting.paramsTexture case final t?) created.add(t);

      expect(previousLighting.indexTexture, isNull);
      expect(previousLighting.indexWidth, 0);
      expect(previousLighting.indexHeight, 0);
      expect(buffer.debugPerObjectAssignmentCount, 0);

      // Now a fallback consumer reads the current frame's per-object buffer:
      // assignment runs once, item slices update, and repeated reads reuse it.
      final indexTex = fallbackLighting.indexTexture;
      expect(indexTex, isNotNull);
      created.add(indexTex!);
      expect(fallbackLighting.indexWidth, greaterThan(0));
      expect(fallbackLighting.indexHeight, greaterThan(0));
      expect(fallbackLighting.indexTexture, same(indexTex));
      expect(buffer.debugPerObjectAssignmentCount, 1);
      expect(buffer.debugHoldsIndexTextures, isTrue);
      expect(items[0].lightListOffset, 0);
      expect(items[0].lightListCount, 1);
      expect(items[1].lightListCount, 0);
    },
  );

  test(
    'non-froxel frames materialize per-object lists eagerly during build',
    () {
      final buffer = PunctualLightBuffer();
      final geometry = _StubGeometry();
      final material = _StubMaterial();
      final items = [
        RenderItem(geometry: geometry, material: material)
          ..worldBounds = Aabb3.minMax(
            Vector3(-0.5, -0.5, -5.5),
            Vector3(0.5, 0.5, -4.5),
          ),
      ];
      final bvh = Bvh.build(items);
      final lightNode = Node(
        localTransform: Matrix4.translationValues(0, 0, -5),
      );
      final lightComp = PointLightComponent(PointLight(range: 3.0));
      lightNode.addComponent(lightComp);

      final created = Set<gpu.Texture>.identity();
      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      final lighting = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: items,
        bvh: bvh,
        enableFroxels: false,
      );
      if (lighting.paramsTexture case final t?) created.add(t);
      if (lighting.indexTexture case final t?) created.add(t);

      expect(buffer.debugPerObjectAssignmentCount, 1);
      expect(buffer.debugHoldsIndexTextures, isTrue);
      expect(items[0].lightListOffset, 0);
      expect(items[0].lightListCount, 1);
    },
  );

  test(
    'replacing the BVH on froxel frames drops stale cached assignment without eager recompute',
    () {
      final buffer = PunctualLightBuffer();
      final geometry = _StubGeometry();
      final material = _StubMaterial();
      final item = RenderItem(geometry: geometry, material: material)
        ..worldBounds = Aabb3.minMax(
          Vector3(-0.5, -0.5, -5.5),
          Vector3(0.5, 0.5, -4.5),
        );
      final items = [item];
      final bvh1 = Bvh.build(items);
      final lightNode = Node(
        localTransform: Matrix4.translationValues(0, 0, -5),
      );
      final lightComp = PointLightComponent(PointLight(range: 3.0));
      lightNode.addComponent(lightComp);

      final created = Set<gpu.Texture>.identity();
      addTearDown(() {
        buffer.releaseTextures();
        created.forEach(gpu.gpuHost.releaseTexture);
      });

      // Populate the per-object assignment cache via a fallback read.
      final first = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: items,
        bvh: bvh1,
        enableFroxels: true,
      );
      if (first.paramsTexture case final t?) created.add(t);
      if (first.indexTexture case final t?) created.add(t);
      expect(buffer.debugPerObjectAssignmentCount, 1);

      // Froxel frames with the same BVH preserve the cached assignment.
      final sameBvhFroxel = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: items,
        bvh: bvh1,
        enableFroxels: true,
      );
      if (sameBvhFroxel.paramsTexture case final t?) created.add(t);
      if (sameBvhFroxel.indexTexture case final t?) created.add(t);
      expect(buffer.debugPerObjectAssignmentCount, 1);

      // Removing the item replaces the BVH; froxel frames clear the stale
      // assignment cache without running eager per-object assignment.
      final bvh2 = Bvh.build(const []);
      final afterRemove = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: const [],
        bvh: bvh2,
        enableFroxels: true,
      );
      if (afterRemove.paramsTexture case final t?) created.add(t);
      expect(buffer.debugPerObjectAssignmentCount, 1);

      // Because bvh2 cleared the cached bvh1 entry, reusing bvh1 on a later
      // fallback must recompute instead of hitting stale cached items.
      final verifyCleared = buffer.build(
        directionals: const [],
        primaryDirectional: null,
        points: [lightComp],
        spots: const [],
        items: items,
        bvh: bvh1,
        enableFroxels: true,
      );
      if (verifyCleared.paramsTexture case final t?) created.add(t);
      if (verifyCleared.indexTexture case final t?) created.add(t);
      expect(buffer.debugPerObjectAssignmentCount, 2);
    },
  );
}
