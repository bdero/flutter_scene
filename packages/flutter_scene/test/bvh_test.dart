// BVH tests. Builds a Bvh over RenderItems with stub geometry/material
// and checks that query agrees with a brute-force frustum test.

import 'dart:math' as math;

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
import 'package:scene_3d/src/render/bvh.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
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

class _InputMaterial extends _StubMaterial {
  _InputMaterial(this.inputs);

  final Set<RenderInput> inputs;

  @override
  Set<RenderInput> get sceneInputs => inputs;
}

RenderItem _renderItem() =>
    RenderItem(geometry: _StubGeometry(), material: _StubMaterial());

/// A render item with a unit world AABB centered at `(x, 0, 0)`.
RenderItem _itemAt(double x) {
  return _renderItem()
    ..worldBounds = Aabb3.minMax(
      Vector3(x - 0.5, -0.5, -0.5),
      Vector3(x + 0.5, 0.5, 0.5),
    );
}

void main() {
  group('Bvh', () {
    test('an empty BVH yields nothing', () {
      final hits = <RenderItem>[];
      Bvh.build([]).query(Frustum.matrix(Matrix4.identity()), hits.add);
      expect(hits, isEmpty);
    });

    test('a single-item BVH yields that item when it intersects', () {
      final item = _itemAt(0);
      final hits = <RenderItem>[];
      Bvh.build([item]).query(
        Frustum.matrix(makeOrthographicMatrix(-5, 5, -5, 5, -5, 5)),
        hits.add,
      );
      expect(hits, [item]);
    });

    test('query agrees with a brute-force frustum test', () {
      final items = [for (int i = 0; i < 8; i++) _itemAt(i * 4.0)];
      final bvh = Bvh.build(items);
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-2, 14, -10, 10, -100, 100),
      );

      final expected = items
          .where((i) => frustum.intersectsWithAabb3(i.worldBounds!))
          .toSet();
      // The frustum must select a proper, non-empty subset, or the test
      // proves nothing.
      expect(expected, isNotEmpty);
      expect(expected.length, lessThan(items.length));

      final hits = <RenderItem>{};
      bvh.query(frustum, hits.add);
      expect(hits, expected);
    });

    test('random views agree with a brute-force test, each item once', () {
      var busyViews = 0;
      for (var seed = 0; seed < 200; seed++) {
        final random = math.Random(seed);
        double within(double range) => (random.nextDouble() * 2 - 1) * range;
        final count = 1 + random.nextInt(400);
        final items = [
          for (var i = 0; i < count; i++)
            _renderItem()
              ..worldBounds = Aabb3.centerAndHalfExtents(
                Vector3(within(50), within(10), within(50)),
                Vector3.all(0.1 + random.nextDouble() * 4),
              ),
        ];
        final frustum = Frustum.matrix(
          makePerspectiveMatrix(0.5 + random.nextDouble(), 1.6, 0.1, 120) *
              makeViewMatrix(
                Vector3(within(60), within(20), within(60)),
                Vector3(within(20), 0, within(20)),
                Vector3(0, 1, 0),
              ),
        );
        final extraCount = random.nextInt(4);
        final extra = [
          for (var i = 0; i < extraCount; i++)
            Plane.normalconstant(
              Vector3(within(1), within(1), within(1)).normalized(),
              random.nextDouble() * 40,
            ),
        ];
        bool visible(RenderItem item) {
          final box = item.worldBounds!;
          return frustum.intersectsWithAabb3(box) &&
              extra.every((plane) {
                final n = plane.normal;
                final corner = Vector3(
                  n.x < 0 ? box.min.x : box.max.x,
                  n.y < 0 ? box.min.y : box.max.y,
                  n.z < 0 ? box.min.z : box.max.z,
                );
                return n.dot(corner) + plane.constant >= 0;
              });
        }

        final hits = <RenderItem>[];
        final visited = Bvh.build(
          items,
        ).query(frustum, hits.add, additionalPlanes: extra);

        expect(visited, hits.length, reason: 'seed $seed');
        expect(hits.toSet().length, hits.length, reason: 'seed $seed');
        expect(hits.toSet(), items.where(visible).toSet(), reason: '$seed');
        if (hits.length > 50) busyViews++;
      }
      expect(busyViews, greaterThan(20));
    });

    test('a frustum containing every item returns them all', () {
      final items = [for (int i = 0; i < 8; i++) _itemAt(i * 4.0)];
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-1000, 1000, -1000, 1000, -1000, 1000),
      );
      final hits = <RenderItem>{};
      Bvh.build(items).query(frustum, hits.add);
      expect(hits, items.toSet());
    });

    test('additional planes reject boxes outside their visible half-space', () {
      final items = [_itemAt(0), _itemAt(4), _itemAt(8)];
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-100, 100, -100, 100, -100, 100),
      );
      final hits = <RenderItem>{};
      Bvh.build(items).query(
        frustum,
        hits.add,
        additionalPlanes: [Plane.components(1, 0, 0, -5)],
      );

      expect(hits, {items[2]});
    });

    test('a plane past the masked ones still culls', () {
      final items = [_itemAt(0), _itemAt(4), _itemAt(8)];
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(-100, 100, -100, 100, -100, 100),
      );
      final hits = <RenderItem>{};
      Bvh.build(items).query(
        frustum,
        hits.add,
        additionalPlanes: [
          for (var i = 0; i < 60; i++) Plane.components(0, 1, 0, 50),
          Plane.components(1, 0, 0, -5),
        ],
      );

      expect(hits, {items[2]});
    });

    test('refit tracks an item that moved', () {
      final mover = _itemAt(0);
      final bvh = Bvh.build([
        mover,
        for (int i = 1; i < 5; i++) _itemAt(i * 4.0),
      ]);

      final nearOrigin = Frustum.matrix(
        makeOrthographicMatrix(-2, 2, -2, 2, -100, 100),
      );
      var hits = <RenderItem>{};
      bvh.query(nearOrigin, hits.add);
      expect(hits, {mover}, reason: 'mover starts in the frustum');

      // Move the item far away and refit.
      mover.worldBounds = Aabb3.minMax(
        Vector3(99.5, -0.5, -0.5),
        Vector3(100.5, 0.5, 0.5),
      );
      bvh.refit();

      hits = <RenderItem>{};
      bvh.query(nearOrigin, hits.add);
      expect(hits, isEmpty, reason: 'the moved item left the frustum');

      hits = <RenderItem>{};
      bvh.query(
        Frustum.matrix(makeOrthographicMatrix(98, 102, -2, 2, -100, 100)),
        hits.add,
      );
      expect(hits, {mover}, reason: 'the moved item is found at its new spot');
    });

    test('queryAabb agrees with a brute-force overlap test', () {
      final items = [for (int i = 0; i < 8; i++) _itemAt(i * 4.0)];
      final bvh = Bvh.build(items);
      // Overlaps the items at x = 4, 8, 12 (each a unit box), none others.
      final box = Aabb3.minMax(Vector3(3, -1, -1), Vector3(13, 1, 1));

      final expected = items
          .where((i) => i.worldBounds!.intersectsWithAabb3(box))
          .toSet();
      expect(expected.length, 3);

      final hits = <RenderItem>{};
      bvh.queryAabb(box, hits.add);
      expect(hits, expected);
    });

    test('queryAabb on an empty BVH yields nothing', () {
      final hits = <RenderItem>[];
      Bvh.build(
        [],
      ).queryAabb(Aabb3.minMax(Vector3.zero(), Vector3.all(1)), hits.add);
      expect(hits, isEmpty);
    });
  });

  group('RenderScene.cull', () {
    test('always-visible items are returned regardless of the frustum', () {
      final scene = RenderScene();
      final bounded = _itemAt(0);
      final unbounded = _renderItem(); // worldBounds stays null
      final optedOut = _itemAt(1000)..frustumCulled = false;
      scene.add(bounded);
      scene.add(unbounded);
      scene.add(optedOut);
      scene.rebuildIfDirty();

      // A frustum far from every item's bounds.
      final frustum = Frustum.matrix(
        makeOrthographicMatrix(500, 510, 500, 510, -1, 1),
      );
      final hits = <RenderItem>{};
      scene.cull(frustum, hits.add);

      expect(hits.contains(unbounded), isTrue);
      expect(hits.contains(optedOut), isTrue);
      expect(hits.contains(bounded), isFalse);
    });

    test('material inputs include only visible frustum candidates', () {
      final scene = RenderScene();
      final visible = _itemAt(0)
        ..visible = true
        ..material = _InputMaterial(const {RenderInput.opaqueSceneColor});
      final offscreen = _itemAt(1000)
        ..visible = true
        ..material = _InputMaterial(const {RenderInput.depth});
      final hidden = _itemAt(0)
        ..visible = false
        ..material = _InputMaterial(const {RenderInput.filteredSceneColor});
      scene.add(visible);
      scene.add(offscreen);
      scene.add(hidden);
      scene.rebuildIfDirty();

      final inputs = scene.collectMaterialInputs(
        Frustum.matrix(makeOrthographicMatrix(-5, 5, -5, 5, -5, 5)),
      );

      expect(inputs, const {RenderInput.opaqueSceneColor});
    });
  });
}
