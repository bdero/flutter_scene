// The CPU occlusion buffer: what it hides, and that it never hides anything
// a ray from the eye can reach.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart' hide Material;
import 'package:flutter_scene/scene.dart' as scene show Material;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/occluder_polygons.dart';
import 'package:scene_3d/src/render/occlusion_buffer.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/scale_library.dart';
import 'package:scene_3d/src/render/scene_scale.dart';
import 'package:scene_core/src/gpu/gpu.dart'
    as gpu
    show CullMode, IndexType, RenderPass, Shader;
import 'package:vector_math/vector_math.dart';

Matrix4 _viewProjection(Vector3 eye, Vector3 target, {double fov = 1.0}) =>
    makePerspectiveMatrix(fov, 16 / 9, 0.1, 500) *
    makeViewMatrix(eye, target, Vector3(0, 1, 0));

/// A quad as four world-space corners.
Float32List _quad(Vector3 a, Vector3 b, Vector3 c, Vector3 d) =>
    Float32List.fromList([
      ...a.storage,
      ...b.storage,
      ...c.storage,
      ...d.storage,
    ]);

/// A wall in the plane z = [z] spanning [left]..[right] and [bottom]..[top].
Float32List _wall(
  double z, {
  double left = -10,
  double right = 10,
  double bottom = -10,
  double top = 10,
}) => _quad(
  Vector3(left, bottom, z),
  Vector3(right, bottom, z),
  Vector3(right, top, z),
  Vector3(left, top, z),
);

bool _hides(OcclusionBuffer buffer, Vector3 center, double half) =>
    buffer.hides(
      center.x - half,
      center.y - half,
      center.z - half,
      center.x + half,
      center.y + half,
      center.z + half,
    );

/// Whether the segment from [eye] to [point] crosses the convex polygon
/// whose corners are the first [count] of [corners], short of [point].
bool _blocked(Vector3 eye, Vector3 point, Float32List corners, int count) {
  Vector3 at(int i) =>
      Vector3(corners[i * 3], corners[i * 3 + 1], corners[i * 3 + 2]);
  final a = at(0);
  final normal = (at(1) - a).cross(at(2) - a);
  final direction = point - eye;
  final along = normal.dot(direction);
  if (along.abs() < 1e-12) return false;
  final t = normal.dot(a - eye) / along;
  // Strictly between the eye and the point.
  if (t <= 1e-9 || t >= 1 - 1e-7) return false;
  final hit = eye + direction * t;
  for (var i = 0; i < count; i++) {
    final edge = at((i + 1) % count) - at(i);
    if (normal.dot(edge.cross(hit - at(i))) < 0) return false;
  }
  return true;
}

/// Points over the surface of a box, corners and edges included.
Iterable<Vector3> _surface(Vector3 center, double half, {int steps = 6}) sync* {
  for (var i = 0; i <= steps; i++) {
    for (var j = 0; j <= steps; j++) {
      final u = -half + 2 * half * i / steps;
      final v = -half + 2 * half * j / steps;
      for (final side in [-half, half]) {
        yield center + Vector3(side, u, v);
        yield center + Vector3(u, side, v);
        yield center + Vector3(u, v, side);
      }
    }
  }
}

class _Box extends Geometry {
  _Box(Vector3 size, {int copies = 1}) {
    final h = size * 0.5;
    // Six faces of four corners each, wound counter-clockwise from outside.
    final faces = <List<Vector3>>[
      [
        Vector3(-h.x, -h.y, h.z),
        Vector3(h.x, -h.y, h.z),
        Vector3(h.x, h.y, h.z),
        Vector3(-h.x, h.y, h.z),
      ],
      [
        Vector3(h.x, -h.y, -h.z),
        Vector3(-h.x, -h.y, -h.z),
        Vector3(-h.x, h.y, -h.z),
        Vector3(h.x, h.y, -h.z),
      ],
      [
        Vector3(h.x, -h.y, h.z),
        Vector3(h.x, -h.y, -h.z),
        Vector3(h.x, h.y, -h.z),
        Vector3(h.x, h.y, h.z),
      ],
      [
        Vector3(-h.x, -h.y, -h.z),
        Vector3(-h.x, -h.y, h.z),
        Vector3(-h.x, h.y, h.z),
        Vector3(-h.x, h.y, -h.z),
      ],
      [
        Vector3(-h.x, h.y, h.z),
        Vector3(h.x, h.y, h.z),
        Vector3(h.x, h.y, -h.z),
        Vector3(-h.x, h.y, -h.z),
      ],
      [
        Vector3(-h.x, -h.y, -h.z),
        Vector3(h.x, -h.y, -h.z),
        Vector3(h.x, -h.y, h.z),
        Vector3(-h.x, -h.y, h.z),
      ],
    ];
    _positions = Float32List.fromList([
      for (final face in faces)
        for (final corner in face) ...corner.storage,
    ]);
    _indices = ByteData.sublistView(
      Uint16List.fromList([
        for (var copy = 0; copy < copies; copy++)
          for (var f = 0; f < 6; f++) ...[
            f * 4, f * 4 + 1, f * 4 + 2, //
            f * 4, f * 4 + 2, f * 4 + 3,
          ],
      ]),
    );
    setLocalBounds(Aabb3.minMax(-h, h), null);
  }

  late final Float32List _positions;
  late final ByteData _indices;

  @override
  ({
    ByteData? vertices,
    Float32List? positions,
    Float32List? texCoords,
    ByteData? indices,
    gpu.IndexType indexType,
    int vertexCount,
    int indexCount,
  })
  get cpuMeshData => (
    vertices: null,
    positions: _positions,
    texCoords: null,
    indices: _indices,
    indexType: gpu.IndexType.int16,
    vertexCount: 24,
    indexCount: _indices.lengthInBytes ~/ 2,
  );

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {}
}

class _Solid extends scene.Material {
  _Solid({this.cull = gpu.CullMode.backFace});

  final gpu.CullMode cull;

  @override
  gpu.CullMode get renderCullMode => cull;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {}
}

RenderItem _item(Geometry geometry, scene.Material material, Vector3 at) {
  final item = RenderItem(geometry: geometry, material: material)
    ..visible = true
    ..worldTransform.setTranslation(at);
  item.refreshWorldBounds();
  return item;
}

void main() {
  final eye = Vector3(0, 0, 10);
  final viewProjection = _viewProjection(eye, Vector3.zero());

  group('OcclusionBuffer', () {
    test('hides a box behind a wall and nothing else', () {
      final buffer = OcclusionBuffer()..begin(viewProjection);
      expect(_hides(buffer, Vector3(0, 0, -5), 1), isFalse);
      buffer.addPolygon(_wall(0, left: -4, right: 4, bottom: -3, top: 3), 0, 4);
      expect(buffer.coverage, greaterThan(0.05));
      // Behind the middle of the wall.
      expect(_hides(buffer, Vector3(0, 0, -5), 1), isTrue);
      // In front of it, and touching it.
      expect(_hides(buffer, Vector3(0, 0, 5), 1), isFalse);
      expect(_hides(buffer, Vector3(0, 0, -0.5), 1), isFalse);
      // Behind it but showing past its edge, or wholly beside it.
      expect(_hides(buffer, Vector3(5.5, 0, -5), 1), isFalse);
      expect(_hides(buffer, Vector3(12, 0, -5), 1), isFalse);
      // Reaching back past the eye.
      expect(buffer.hides(-1, -1, -5, 1, 1, 12), isFalse);
    });

    test('a gap between two walls hides nothing behind it', () {
      final buffer = OcclusionBuffer()..begin(viewProjection);
      buffer.addPolygon(_wall(0, left: -6, right: -0.01), 0, 4);
      buffer.addPolygon(_wall(0, left: 0.01, right: 6), 0, 4);
      expect(_hides(buffer, Vector3(-3, 0, -5), 1), isTrue);
      expect(_hides(buffer, Vector3(3, 0, -5), 1), isTrue);
      // A sliver shows through the two centimeter gap.
      expect(_hides(buffer, Vector3(0, 0, -5), 1), isFalse);
    });

    test('a wall that passes the eye is cut at the near plane', () {
      final buffer = OcclusionBuffer()..begin(viewProjection);
      // A floor from behind the eye out into the distance, below it.
      buffer.addPolygon(
        _quad(
          Vector3(-20, -2, 20),
          Vector3(20, -2, 20),
          Vector3(20, -2, -60),
          Vector3(-20, -2, -60),
        ),
        0,
        4,
      );
      expect(buffer.coverage, greaterThan(0.2));
      expect(_hides(buffer, Vector3(0, -6, -10), 1), isTrue);
      expect(_hides(buffer, Vector3(0, 1, -10), 1), isFalse);
    });

    test('serves only the view it was drawn for', () {
      final buffer = OcclusionBuffer()..begin(viewProjection);
      buffer.serve(Frustum.matrix(viewProjection));
      expect(buffer.serves(Frustum.matrix(viewProjection)), isTrue);
      // Another near and far range, and a pixel of jitter.
      final jittered =
          Matrix4.translation(Vector3(1 / 1280, -1 / 720, 0)) *
          makePerspectiveMatrix(1.0, 16 / 9, 0.5, 90) *
          makeViewMatrix(eye, Vector3.zero(), Vector3(0, 1, 0));
      expect(buffer.serves(Frustum.matrix(jittered)), isTrue);
      expect(
        buffer.serves(
          Frustum.matrix(_viewProjection(Vector3(0.1, 0, 10), Vector3.zero())),
        ),
        isFalse,
      );
      expect(
        buffer.serves(Frustum.matrix(_viewProjection(eye, Vector3(0.5, 0, 0)))),
        isFalse,
      );
    });

    test('never hides a box that a ray from the eye can reach', () {
      var hidden = 0, tested = 0;
      for (var seed = 0; seed < 60; seed++) {
        final random = math.Random(seed);
        double range(double lo, double hi) =>
            lo + (hi - lo) * random.nextDouble();
        final camera = Vector3(range(-3, 3), range(-2, 2), range(8, 14));
        final target = Vector3(range(-2, 2), range(-2, 2), range(-4, 0));
        final vp = _viewProjection(camera, target, fov: range(0.7, 1.3));
        final buffer = OcclusionBuffer()..begin(vp);
        final walls = <(Float32List, int)>[];
        for (var w = 0; w < 6; w++) {
          // A quad turned any way, some reaching past the eye.
          final center = Vector3(range(-8, 8), range(-5, 5), range(-6, 9));
          final u = Vector3(range(-1, 1), range(-1, 1), range(-0.6, 0.6))
            ..normalize();
          final v = u.cross(Vector3(range(-1, 1), range(-1, 1), range(-1, 1)))
            ..normalize();
          final hu = range(1, 7), hv = range(1, 6);
          final triangle = w % 3 == 2;
          final corners = _quad(
            center - u * hu - v * hv,
            center + u * hu - v * hv,
            center + u * hu + v * hv,
            center - u * hu + v * hv,
          );
          walls.add((corners, triangle ? 3 : 4));
          buffer.addPolygon(corners, 0, triangle ? 3 : 4);
        }
        for (var b = 0; b < 250; b++) {
          final center = Vector3(range(-14, 14), range(-9, 9), range(-30, 8));
          final half = range(0.1, 2.5);
          tested++;
          if (!_hides(buffer, center, half)) continue;
          hidden++;
          for (final point in _surface(center, half)) {
            // A point off the image is the frustum's to drop, and is in no
            // one's sight.
            final clip = vp.transformed(Vector4(point.x, point.y, point.z, 1));
            if (clip.w <= 0.1 ||
                clip.x.abs() > clip.w ||
                clip.y.abs() > clip.w) {
              continue;
            }
            final reached = !walls.any(
              (wall) => _blocked(camera, point, wall.$1, wall.$2),
            );
            expect(
              reached,
              isFalse,
              reason:
                  'seed $seed box $b at $center half $half is called hidden '
                  'but $point is in sight',
            );
          }
        }
      }
      // The buffer does hide things, or the loop above proved nothing.
      expect(hidden, greaterThan(tested ~/ 20));
    });
  });

  group('OccluderPolygons', () {
    test('a box is six quads', () {
      final polygons = OccluderPolygons.of(_Box(Vector3(2, 4, 6)))!;
      expect(polygons.count, 6);
      // No quad repeats a corner, as a triangle would.
      for (var p = 0; p < 6; p++) {
        final o = p * 12;
        expect(
          polygons.positions.sublist(o + 6, o + 9),
          isNot(polygons.positions.sublist(o + 9, o + 12)),
        );
      }
      expect(
        identical(OccluderPolygons.of(_Box(Vector3.all(1))), polygons),
        isFalse,
      );
    });

    test('a mesh past the triangle cap is not an occluder', () {
      expect(OccluderPolygons.of(_Box(Vector3.all(1), copies: 6)), isNull);
    });
  });

  group('culling', () {
    late RenderScene renderScene;
    final material = _Solid();
    final prop = _Box(Vector3.all(0.5));

    setUp(() {
      // The library a large scene would fetch, put in place directly.
      installSceneScale();
      SceneScale.occlusion = true;
      renderScene = RenderScene();
    });

    /// A wall across the view at z = 0 and 64 props in a block behind it,
    /// with 16 more out in the open beside it.
    ({RenderItem wall, List<RenderItem> behind, List<RenderItem> beside})
    build({scene.Material? wallMaterial}) {
      final wall = _item(
        _Box(Vector3(12, 8, 0.5)),
        wallMaterial ?? material,
        Vector3.zero(),
      );
      final behind = [
        for (var i = 0; i < 64; i++)
          _item(
            prop,
            material,
            Vector3(-2 + (i % 8) * 0.55, -2 + (i ~/ 8) * 0.55, -6),
          ),
      ];
      final beside = [
        for (var i = 0; i < 16; i++)
          _item(
            prop,
            material,
            Vector3(9 + (i % 4) * 0.6, -1 + (i ~/ 4) * 0.6, -6),
          ),
      ];
      for (final item in [wall, ...behind, ...beside]) {
        renderScene.add(item);
      }
      renderScene.rebuildIfDirty();
      return (wall: wall, behind: behind, beside: beside);
    }

    List<RenderItem> draw(Frustum frustum) {
      final drawn = <RenderItem>[];
      renderScene.cull(frustum, drawn.add);
      return drawn;
    }

    test('a pass of the view drops what the wall hides', () {
      final built = build();
      final frustum = Frustum.matrix(viewProjection);
      expect(draw(frustum), hasLength(81));
      renderScene.beginOcclusion(viewProjection, frustum, eye, 0xFFFFFFFF);
      expect(renderScene.occlusionHides, isNotNull);
      final drawn = draw(frustum);
      expect(drawn, contains(built.wall));
      expect(drawn, containsAll(built.beside));
      // The block behind the wall goes as whole groups, so a group that
      // also holds something in sight is drawn whole.
      final leaked = drawn.where(built.behind.contains).length;
      expect(leaked, lessThan(24));
      expect(SceneScale.lastOcclusionCulled, 64 - leaked);
      // A pass with another view, a shadow map say, draws everything.
      final other = Frustum.matrix(
        _viewProjection(Vector3(0, 12, -6), Vector3(0, 0, -6)),
      );
      expect(draw(other).where(built.behind.contains), hasLength(64));
      renderScene.endOcclusion();
      expect(draw(frustum), hasLength(81));
    });

    test('what the view does not draw hides nothing', () {
      build(wallMaterial: _Solid(cull: gpu.CullMode.frontFace));
      final frustum = Frustum.matrix(viewProjection);
      // Front faces are culled, so the face toward the eye is not drawn,
      // but the far one is, and it still hides the block.
      renderScene.beginOcclusion(viewProjection, frustum, eye, 0xFFFFFFFF);
      expect(draw(frustum).length, lessThan(41));

      // A wall on a layer the view does not draw.
      renderScene = RenderScene();
      final built = build();
      built.wall.layers = 2;
      renderScene.beginOcclusion(viewProjection, frustum, eye, 1);
      expect(renderScene.occlusionHides, isNull);
      expect(draw(frustum), hasLength(81));
    });

    test('an orthographic view and the switch draw everything', () {
      build();
      final ortho =
          makeOrthographicMatrix(-12, 12, -8, 8, 0.1, 100) *
          makeViewMatrix(eye, Vector3.zero(), Vector3(0, 1, 0));
      renderScene.beginOcclusion(ortho, Frustum.matrix(ortho), eye, 0xFFFFFFFF);
      expect(renderScene.occlusionHides, isNull);
      SceneScale.occlusion = false;
      final frustum = Frustum.matrix(viewProjection);
      renderScene.beginOcclusion(viewProjection, frustum, eye, 0xFFFFFFFF);
      expect(renderScene.occlusionHides, isNull);
      expect(draw(frustum), hasLength(81));
      SceneScale.occlusion = true;
    });
  });
}
