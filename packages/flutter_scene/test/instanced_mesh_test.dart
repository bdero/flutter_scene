// InstancedMesh API tests. Uses stub Geometry and Material so the tests
// run without a Flutter GPU context.

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_scene.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

/// Geometry that skips shader-library access. Optionally carries a
/// local-space AABB so aggregate-bounds logic can be exercised.
class _StubGeometry extends Geometry {
  _StubGeometry({Aabb3? aabb}) {
    if (aabb != null) {
      setLocalBounds(
        aabb,
        Sphere.centerRadius(
          (aabb.min + aabb.max) * 0.5,
          ((aabb.max - aabb.min) * 0.5).length,
        ),
      );
    }
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    throw UnsupportedError('Stub geometry is not renderable');
  }
}

class _StubMaterial extends Material {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    throw UnsupportedError('Stub material is not renderable');
  }
}

InstancedMesh _instancedMesh({
  Aabb3? aabb,
  bool sortTransparentInstances = true,
}) => InstancedMesh(
  geometry: _StubGeometry(aabb: aabb),
  material: _StubMaterial(),
  sortTransparentInstances: sortTransparentInstances,
);

void main() {
  group('InstancedMesh instances', () {
    test('GPU culling opts into per-instance CPU fallback', () {
      expect(_instancedMesh().gpuCullInstances, isFalse);
      final mesh = InstancedMesh(
        geometry: _StubGeometry(),
        material: _StubMaterial(),
        gpuCullInstances: true,
      );
      expect(mesh.cullInstances, isTrue);
      expect(mesh.gpuCullInstances, isTrue);
    });
    test('visibility requests imply ID, GPU and CPU culling', () {
      final geometry = UnskinnedGeometry();
      final levels = [InstanceLod(geometry: geometry, belowPixels: 24)];
      for (final mesh in [
        InstancedMesh(
          geometry: geometry,
          material: _StubMaterial(),
          gpuLods: levels,
        ),
        InstancedMesh(
          geometry: geometry,
          material: _StubMaterial(),
          gpuOcclusionCulling: true,
        ),
        InstancedMesh(
          geometry: geometry,
          material: _StubMaterial(),
          compactInstanceIds: true,
        ),
      ]) {
        expect(mesh.compactInstanceIds, isTrue);
        expect(mesh.gpuCullInstances, isTrue);
        expect(mesh.cullInstances, isTrue);
      }
    });

    test('split visibility modes enable culling without the prepass flag', () {
      for (final mode in InstanceOcclusion.values) {
        final mesh = InstancedMesh(
          geometry: _StubGeometry(),
          material: _StubMaterial(),
          gpuOcclusionMode: mode,
        );
        expect(mesh.gpuOcclusionMode, mode);
        expect(mesh.gpuOcclusionCulling, isTrue);
        expect(mesh.compactInstanceIds, isTrue);
        expect(mesh.cullInstances, isTrue);
      }
      expect(_instancedMesh().gpuOcclusionMode, isNull);
    });

    test('detail thresholds are ordered, finite and immutable', () {
      final geometry = UnskinnedGeometry();
      InstancedMesh create(List<InstanceLod> levels) => InstancedMesh(
        geometry: geometry,
        material: _StubMaterial(),
        gpuLods: levels,
      );
      InstanceLod level(double size) =>
          InstanceLod(geometry: geometry, belowPixels: size);
      final levels = [level(80), level(40), level(20)];
      final mesh = create(levels);
      levels.clear();
      expect(mesh.gpuLods, hasLength(3));
      expect(() => mesh.gpuLods.clear(), throwsUnsupportedError);
      for (final invalid in [
        [level(0)],
        [level(-1)],
        [level(double.infinity)],
        [level(double.nan)],
        [level(5), level(10)],
        [level(5), level(5)],
        [...mesh.gpuLods, level(1)],
      ]) {
        expect(() => create(invalid), throwsArgumentError);
      }
    });
    test('a new instanced mesh has no instances', () {
      final mesh = _instancedMesh();
      expect(mesh.instanceCount, 0);
      expect(mesh.sortTransparentInstances, isTrue);
      expect(
        _instancedMesh(
          sortTransparentInstances: false,
        ).sortTransparentInstances,
        isFalse,
      );
    });

    test('addInstance appends and returns the new index', () {
      final mesh = _instancedMesh();
      expect(mesh.addInstance(Matrix4.identity()), 0);
      expect(mesh.addInstance(Matrix4.identity()), 1);
      expect(mesh.instanceCount, 2);
    });

    test('addInstance copies the transform', () {
      final mesh = _instancedMesh();
      final transform = Matrix4.identity();
      mesh.addInstance(transform);
      transform.setTranslationRaw(9, 9, 9);

      expect(mesh.instances[0], Matrix4.identity());
    });

    test('stores white by default and copies explicit colors', () {
      final mesh = _instancedMesh();
      mesh.addInstance(Matrix4.identity());
      final color = Vector4(0.2, 0.4, 0.6, 0.8);
      mesh.addInstance(Matrix4.identity(), color: color);
      color.setZero();

      expect(mesh.colors[0], Vector4(1, 1, 1, 1));
      expect(mesh.colors[1], Vector4(0.2, 0.4, 0.6, 0.8));
    });

    test('updates an instance color', () {
      final mesh = _instancedMesh()..addInstance(Matrix4.identity());
      mesh.setInstanceColor(0, Vector4(0.1, 0.2, 0.3, 1));
      expect(mesh.colors[0], Vector4(0.1, 0.2, 0.3, 1));
    });

    test('reads back copies of an instance transform and color', () {
      final placed = Matrix4.translation(Vector3(1, 2, 3));
      final mesh = _instancedMesh()
        ..addInstance(placed, color: Vector4(0.2, 0.4, 0.6, 0.8));
      expect(mesh.instanceTransformAt(0), placed);
      expect(mesh.instanceColorAt(0), Vector4(0.2, 0.4, 0.6, 0.8));

      mesh.instanceTransformAt(0).setIdentity();
      mesh.instanceColorAt(0).setZero();
      expect(mesh.instances[0], placed);
      expect(mesh.colors[0], Vector4(0.2, 0.4, 0.6, 0.8));
    });

    test('reading an instance does not dirty the mesh', () {
      final mesh = _instancedMesh()..addInstance(Matrix4.identity());
      final revision = mesh.revision;
      mesh.instanceTransformAt(0);
      mesh.instanceColorAt(0);
      expect(mesh.revision, revision);
    });

    test('reads an instance into a caller target', () {
      final placed = Matrix4.translation(Vector3(1, 2, 3));
      final mesh = _instancedMesh()
        ..addInstance(placed, color: Vector4(0.2, 0.4, 0.6, 0.8));
      final transform = Matrix4.identity();
      final color = Vector4.zero();
      expect(mesh.instanceTransformAt(0, transform), same(transform));
      expect(mesh.instanceColorAt(0, color), same(color));
      expect(transform, placed);
      expect(color, Vector4(0.2, 0.4, 0.6, 0.8));
    });

    test('setInstanceTransform replaces an instance transform', () {
      final mesh = _instancedMesh();
      mesh.addInstance(Matrix4.identity());
      final moved = Matrix4.translation(Vector3(5, 0, 0));
      mesh.setInstanceTransform(0, moved);

      expect(mesh.instances[0], moved);
    });

    test('retains winding parity when transforms change', () {
      final mesh = _instancedMesh();
      final mirrored = Matrix4.identity()..scaleByVector3(Vector3(-1, 1, 1));
      mesh.addInstance(mirrored);
      expect(mesh.windingFlipped, [true]);

      mesh.setInstanceTransform(0, Matrix4.identity());
      expect(mesh.windingFlipped, [false]);
    });

    test('updates a transform batch with one revision', () {
      final mesh = _instancedMesh()
        ..addInstance(Matrix4.identity())
        ..addInstance(Matrix4.identity());
      final revision = mesh.revision;

      mesh.updateInstanceTransforms((transforms) {
        transforms[0].setTranslationRaw(2, 0, 0);
        transforms[1]
          ..setIdentity()
          ..scaleByVector3(Vector3(-1, 1, 1));
      });

      expect(mesh.instances[0].getTranslation().x, 2);
      expect(mesh.windingFlipped, [false, true]);
      expect(mesh.revision, revision + 1);
    });

    test('bulk transform view has a fixed structure', () {
      final mesh = _instancedMesh()..addInstance(Matrix4.identity());
      expect(
        () => mesh.updateInstanceTransforms((transforms) {
          transforms.add(Matrix4.identity());
        }),
        throwsUnsupportedError,
      );
      expect(mesh.instanceCount, 1);
    });

    test('bulk transform update can retain known winding parity', () {
      final mesh = _instancedMesh()..addInstance(Matrix4.identity());
      mesh.updateInstanceTransforms(
        (transforms) => transforms[0].scaleByVector3(Vector3(-1, 1, 1)),
        recomputeWinding: false,
      );
      expect(mesh.windingFlipped, [false]);
    });

    test('removeInstanceAt removes and shifts later instances', () {
      final mesh = _instancedMesh();
      final a = Matrix4.translation(Vector3(1, 0, 0));
      final b = Matrix4.translation(Vector3(2, 0, 0));
      final c = Matrix4.translation(Vector3(3, 0, 0));
      mesh.addInstance(a);
      mesh.addInstance(b);
      mesh.addInstance(c);

      mesh.removeInstanceAt(0);
      expect(mesh.instanceCount, 2);
      expect(mesh.instances[0], b);
      expect(mesh.colors, hasLength(2));
      expect(mesh.instances[1], c);
    });

    test('clearInstances removes every instance', () {
      final mesh = _instancedMesh();
      mesh.addInstance(Matrix4.identity());
      mesh.addInstance(Matrix4.identity());
      mesh.clearInstances();

      expect(mesh.instanceCount, 0);
      expect(mesh.colors, isEmpty);
    });
  });

  group('InstancedMesh aggregate bounds', () {
    test('bounds are null without a geometry bound', () {
      final mesh = _instancedMesh();
      mesh.addInstance(Matrix4.identity());
      expect(mesh.aggregateBounds, isNull);
    });

    test('bounds are null when there are no instances', () {
      final mesh = _instancedMesh(
        aabb: Aabb3.minMax(Vector3(-0.5, -0.5, -0.5), Vector3(0.5, 0.5, 0.5)),
      );
      expect(mesh.aggregateBounds, isNull);
    });

    test('bounds hull every instance and update after a change', () {
      final mesh = _instancedMesh(
        aabb: Aabb3.minMax(Vector3(-0.5, -0.5, -0.5), Vector3(0.5, 0.5, 0.5)),
      );
      mesh.addInstance(Matrix4.translation(Vector3(10, 0, 0)));
      mesh.addInstance(Matrix4.translation(Vector3(-10, 0, 0)));

      final bounds = mesh.aggregateBounds!;
      expect(bounds.min.x, closeTo(-10.5, 1e-6));
      expect(bounds.max.x, closeTo(10.5, 1e-6));

      mesh.clearInstances();
      expect(mesh.aggregateBounds, isNull);
    });

    test('bounds update when the geometry bounds change', () {
      final geometry = _StubGeometry(
        aabb: Aabb3.minMax(Vector3.all(-0.5), Vector3.all(0.5)),
      );
      final mesh = InstancedMesh(geometry: geometry, material: _StubMaterial())
        ..addInstance(Matrix4.identity());
      expect(mesh.aggregateBounds!.max.x, 0.5);

      geometry.setLocalBounds(
        Aabb3.minMax(Vector3.all(-2), Vector3.all(2)),
        Sphere.centerRadius(Vector3.zero(), 4),
      );
      expect(mesh.aggregateBounds!.max.x, 2);
    });
  });

  group('InstancedMesh culling', () {
    test('selects individual instances through frustum and custom planes', () {
      final geometry = _StubGeometry(
        aabb: Aabb3.minMax(Vector3.all(-0.5), Vector3.all(0.5)),
      );
      final item = RenderItem(geometry: geometry, material: _StubMaterial())
        ..cullInstances = true
        ..instanceTransforms = [
          Matrix4.translation(Vector3(0, 0, 0)),
          Matrix4.translation(Vector3(4, 0, 0)),
          Matrix4.translation(Vector3(8, 0, 0)),
        ]
        ..worldBounds = Aabb3.minMax(
          Vector3(-0.5, -0.5, -0.5),
          Vector3(8.5, 0.5, 0.5),
        );
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-5, 5, -5, 5, -5, 5),
      );

      expect(
        item.cullVisibleInstances(frustum, [Plane.components(1, 0, 0, -2)]),
        isTrue,
      );
      expect(item.visibleInstanceIndices, [1]);
    });

    test('uses null selection when every instance passes', () {
      final geometry = _StubGeometry(
        aabb: Aabb3.minMax(Vector3.all(-0.5), Vector3.all(0.5)),
      );
      final item = RenderItem(geometry: geometry, material: _StubMaterial())
        ..cullInstances = true
        ..instanceTransforms = [Matrix4.identity()]
        ..worldBounds = Aabb3.minMax(Vector3.all(-0.5), Vector3.all(0.5));

      expect(
        item.cullVisibleInstances(
          Frustum.matrix(makeOrthographicMatrix(-5, 5, -5, 5, -5, 5)),
          const [],
        ),
        isTrue,
      );
      expect(item.visibleInstanceIndices, isNull);
    });

    test('refreshes cached world bounds after a transform change', () {
      final geometry = _StubGeometry(
        aabb: Aabb3.minMax(Vector3.all(-0.5), Vector3.all(0.5)),
      );
      final item = RenderItem(geometry: geometry, material: _StubMaterial())
        ..cullInstances = true
        ..instanceTransforms = [Matrix4.identity()];
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-5, 5, -5, 5, -5, 5),
      );

      item.refreshInstanceData();
      final version = item.instanceDataVersion;
      expect(item.cullVisibleInstances(frustum, const []), isTrue);
      item.worldTransform.setTranslationRaw(20, 0, 0);
      item.refreshInstanceData();
      expect(item.instanceDataVersion, greaterThan(version));
      expect(item.cullVisibleInstances(frustum, const []), isFalse);
    });
  });
}
