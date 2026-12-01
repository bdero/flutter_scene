// Pure-CPU tests for LatheGeometry, RoundedBoxGeometry, MeshData.weld, and
// closed ScenePath loops (no GPU context required; runs on VM and web).

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/geometry/swept_geometry.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _FakeGeometry extends Geometry {
  _FakeGeometry(MeshData data) : _data = data {
    final indices = data.indices!;
    _idxBytes = ByteData(indices.length * 4);
    for (var i = 0; i < indices.length; i++) {
      _idxBytes.setUint32(i * 4, indices[i], Endian.little);
    }
    var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
    var maxX = double.negativeInfinity,
        maxY = double.negativeInfinity,
        maxZ = double.negativeInfinity;
    for (var i = 0; i < data.vertexCount; i++) {
      final x = data.positions[i * 3];
      final y = data.positions[i * 3 + 1];
      final z = data.positions[i * 3 + 2];
      if (x < minX) minX = x;
      if (y < minY) minY = y;
      if (z < minZ) minZ = z;
      if (x > maxX) maxX = x;
      if (y > maxY) maxY = y;
      if (z > maxZ) maxZ = z;
    }
    setLocalBounds(
      Aabb3.minMax(Vector3(minX, minY, minZ), Vector3(maxX, maxY, maxZ)),
      null,
    );
  }

  final MeshData _data;
  late final ByteData _idxBytes;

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
    positions: _data.positions,
    texCoords: _data.texCoords,
    indices: _idxBytes,
    indexType: gpu.IndexType.int32,
    vertexCount: _data.vertexCount,
    indexCount: _data.indices!.length,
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

class _FakeMaterial extends Material {}

void _expectOutwardWinding(MeshData data, {double minDot = 0.0}) {
  final indices = data.indices!;
  final p = data.positions;
  final n = data.normals!;
  expect(indices.length % 3, 0);
  for (var i = 0; i < indices.length; i += 3) {
    final i0 = indices[i];
    final i1 = indices[i + 1];
    final i2 = indices[i + 2];
    final a = Vector3(p[i0 * 3], p[i0 * 3 + 1], p[i0 * 3 + 2]);
    final b = Vector3(p[i1 * 3], p[i1 * 3 + 1], p[i1 * 3 + 2]);
    final c = Vector3(p[i2 * 3], p[i2 * 3 + 1], p[i2 * 3 + 2]);
    final face = (b - a).cross(c - a);
    expect(face.length2, greaterThan(1e-12), reason: 'degenerate triangle $i');
    final avgN = Vector3(
      n[i0 * 3] + n[i1 * 3] + n[i2 * 3],
      n[i0 * 3 + 1] + n[i1 * 3 + 1] + n[i2 * 3 + 1],
      n[i0 * 3 + 2] + n[i1 * 3 + 2] + n[i2 * 3 + 2],
    );
    expect(face.dot(avgN), greaterThan(minDot));
  }
}

void main() {
  group('MeshData.roundedBox', () {
    test('short-circuits to a 24-vertex sharp cuboid when radius is zero', () {
      final sharp = MeshData.roundedBox(Vector3(2, 3, 4), radius: 0);
      expect(sharp.vertexCount, 24);
      expect(sharp.triangleCount, 12);
    });

    test('matches exact outer dimensions and C1 unit normals across seams', () {
      final extents = Vector3(2.0, 1.4, 3.0);
      final box = MeshData.roundedBox(extents, radius: 0.25, segments: 3);
      expect(box.tangents, isNotNull);
      _expectOutwardWinding(box);

      var maxX = 0.0, maxY = 0.0, maxZ = 0.0;
      for (var i = 0; i < box.vertexCount; i++) {
        final px = box.positions[i * 3].abs();
        final py = box.positions[i * 3 + 1].abs();
        final pz = box.positions[i * 3 + 2].abs();
        if (px > maxX) maxX = px;
        if (py > maxY) maxY = py;
        if (pz > maxZ) maxZ = pz;

        final nx = box.normals![i * 3];
        final ny = box.normals![i * 3 + 1];
        final nz = box.normals![i * 3 + 2];
        expect(math.sqrt(nx * nx + ny * ny + nz * nz), closeTo(1.0, 1e-5));
      }
      expect(maxX, closeTo(1.0, 1e-5));
      expect(maxY, closeTo(0.7, 1e-5));
      expect(maxZ, closeTo(1.5, 1e-5));

      // Welding with position+normal matching collapses seam vertices whose
      // normals match across adjacent faces, proving C1 seam continuity.
      final welded = box.weld(tolerance: 1e-4, uvTolerance: 2.0);
      expect(welded.vertexCount, lessThan(box.vertexCount));
    });

    test('clamps radius cleanly when equal to half the shortest extent', () {
      final sphereLike = MeshData.roundedBox(
        Vector3(2, 2, 2),
        radius: 5.0,
        segments: 2,
      );
      _expectOutwardWinding(sphereLike);
    });
  });

  group('MeshData.lathe', () {
    test(
      'revolves a closed dome-cone profile with no degenerate pole tris',
      () {
        final profile = <Vector2>[
          Vector2(0.0, 0.0),
          Vector2(0.5, 0.0),
          Vector2(1.0, 0.5),
          Vector2(0.5, 1.2),
          Vector2(0.0, 1.5),
        ];
        final data = MeshData.lathe(profile, segments: 16);
        expect(data.tangents, isNotNull);
        _expectOutwardWinding(data);
      },
    );

    test('splits normals across sharp profile creases and caps open ends', () {
      final profile = <Vector2>[
        Vector2(1.0, 0.0),
        Vector2(1.0, 1.0),
        Vector2(0.5, 1.0),
        Vector2(0.5, 2.0),
      ];
      final creased = MeshData.lathe(
        profile,
        segments: 12,
        creaseAngle: math.pi / 4,
        capStart: true,
        capEnd: true,
      );
      final smooth = MeshData.lathe(
        profile,
        segments: 12,
        creaseAngle: null,
        capStart: false,
        capEnd: false,
      );
      expect(creased.vertexCount, greaterThan(smooth.vertexCount));
      _expectOutwardWinding(creased);
      _expectOutwardWinding(smooth);
    });

    test(
      'arc-length V decreases from 1 at bottom to 0 at top with matching tangent handedness',
      () {
        final profile = <Vector2>[
          Vector2(1.0, 0.0),
          Vector2(1.0, 0.1),
          Vector2(1.0, 1.0),
        ];
        final data = MeshData.lathe(
          profile,
          segments: 8,
          creaseAngle: null,
          capStart: true,
          capEnd: true,
        );
        // Row 1 is at y = 0.1 of total height 1.0, so V is ~0.9 (v=0 at top, v=1 at bottom).
        final cols = 9;
        expect(data.texCoords![cols * 2 + 1], closeTo(0.9, 1e-5));

        // Verify bitangent cross(N, T) * w aligns with -dP/dv (engine convention)
        // on both side and caps.
        final p = data.positions;
        final n = data.normals!;
        final uv = data.texCoords!;
        final t = data.tangents!;
        final idx = data.indices!;
        for (var tri = 0; tri < idx.length; tri += 3) {
          final i0 = idx[tri];
          final i1 = idx[tri + 1];
          final i2 = idx[tri + 2];
          final p0 = Vector3(p[i0 * 3], p[i0 * 3 + 1], p[i0 * 3 + 2]);
          final p1 = Vector3(p[i1 * 3], p[i1 * 3 + 1], p[i1 * 3 + 2]);
          final p2 = Vector3(p[i2 * 3], p[i2 * 3 + 1], p[i2 * 3 + 2]);
          final du1 = uv[i1 * 2] - uv[i0 * 2];
          final dv1 = uv[i1 * 2 + 1] - uv[i0 * 2 + 1];
          final du2 = uv[i2 * 2] - uv[i0 * 2];
          final dv2 = uv[i2 * 2 + 1] - uv[i0 * 2 + 1];
          final det = du1 * dv2 - du2 * dv1;
          if (det.abs() < 1e-6) continue;
          final dPdv = ((p2 - p0) * du1 - (p1 - p0) * du2) / det;
          if (dPdv.length2 < 1e-8) continue;
          final nv = Vector3(n[i0 * 3], n[i0 * 3 + 1], n[i0 * 3 + 2]);
          final tv = Vector3(t[i0 * 4], t[i0 * 4 + 1], t[i0 * 4 + 2]);
          final bv = nv.cross(tv) * t[i0 * 4 + 3];
          expect(bv.dot(-dPdv.normalized()), greaterThan(0.5));
        }
      },
    );

    test(
      'area-weights smooth normals so wide flat washers stay flat next to tiny chamfers',
      () {
        // Wide horizontal washer from r=1.8 to r=0.2 adjacent to a tiny 0.015
        // 45-degree groove chamfer (the corner angle is 45 deg, below the
        // 60 deg default crease threshold).
        final profile = <Vector2>[
          Vector2(2.35, 1.06),
          Vector2(1.785, 1.06),
          Vector2(1.77, 1.045),
          Vector2(1.77, 1.015),
          Vector2(1.71, 1.015),
          Vector2(1.71, 1.045),
          Vector2(1.695, 1.06),
          Vector2(0.185, 1.06),
        ];
        final data = MeshData.lathe(profile, segments: 16);
        final n = data.normals!;
        final p = data.positions;
        var washerVertices = 0;
        for (var i = 0; i < data.vertexCount; i++) {
          final r = math.sqrt(
            p[i * 3] * p[i * 3] + p[i * 3 + 2] * p[i * 3 + 2],
          );
          final y = p[i * 3 + 1];
          if ((y - 1.06).abs() < 1e-4 && r > 0.25 && r < 2.3) {
            // Area weighting keeps the flat washer nearly vertical (+Y), not
            // tilted ~22.5 degrees (ny ~ 0.924) by the tiny chamfer.
            expect(n[i * 3 + 1], greaterThan(0.995));
            washerVertices++;
          }
        }
        expect(washerVertices, greaterThan(0));
      },
    );
  });

  group('MeshData.weld', () {
    test('welds vertices straddling a spatial cell boundary', () {
      // Place two vertices 1e-5 apart straddling x = 0.0001 (cell boundary).
      final positions = Float32List.fromList([
        0.000095,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0.000105,
        0,
        0,
        0,
        1,
        0,
        -1,
        0,
        0,
      ]);
      final normals = Float32List.fromList([
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
      ]);
      final mesh = MeshData(
        positions: positions,
        vertexCount: 6,
        normals: normals,
      );
      final welded = mesh.weld(tolerance: 1e-4);
      expect(welded.vertexCount, 4);
      expect(welded.triangleCount, 2);
    });

    test('preserves hard normal creases unless positionOnly is set', () {
      final positions = Float32List.fromList([
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
      ]);
      final normals = Float32List.fromList([
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
        1,
        0,
        0,
        1,
        0,
        0,
        1,
        0,
        0,
      ]);
      final mesh = MeshData(
        positions: positions,
        vertexCount: 6,
        normals: normals,
      );
      expect(mesh.weld().vertexCount, 6);
      expect(mesh.weld(positionOnly: true).vertexCount, 4);
    });

    test(
      'removes degenerate triangles after welding and compacts vertices',
      () {
        final positions = Float32List.fromList([
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          1,
          0,
          0,
          0,
          0,
          0.00001,
          0,
          0,
          5,
          5,
          5,
        ]);
        final mesh = MeshData(positions: positions, vertexCount: 6);
        final welded = mesh.weld(tolerance: 1e-3, removeDegenerates: true);
        expect(welded.triangleCount, 1);
        expect(welded.vertexCount, 3);
      },
    );
  });

  group('Closed ScenePath and centripetal CatmullRomPath', () {
    test(
      'closed PolylinePath wraps parameters and strips trailing duplicate',
      () {
        final loop = PolylinePath([
          Vector3(0, 0, 0),
          Vector3(2, 0, 0),
          Vector3(2, 0, 2),
          Vector3(0, 0, 2),
          Vector3(0, 0, 0),
        ], closed: true);
        expect(loop.closed, isTrue);
        expect(loop.length, closeTo(8.0, 1e-5));
        expect(
          loop.positionAt(0.0).distanceTo(loop.positionAt(1.0)),
          closeTo(0, 1e-6),
        );
        expect(
          loop.positionAt(1.25).distanceTo(loop.positionAt(0.25)),
          closeTo(0, 1e-6),
        );
        expect(
          loop
              .positionAtDistance(10.0)
              .distanceTo(loop.positionAtDistance(2.0)),
          closeTo(0, 1e-5),
        );
        final f0 = loop.frameAt(0.0);
        final f1 = loop.frameAt(1.0);
        expect(f0.tangent.dot(f1.tangent), closeTo(1.0, 1e-5));
        expect(f0.normal.dot(f1.normal), closeTo(1.0, 1e-5));
      },
    );

    test('closed 3D CatmullRomPath closes frame holonomy twist seamlessly', () {
      // Non-planar 3D trefoil-like loop that accumulates non-zero RMF twist.
      final pts = <Vector3>[
        for (var i = 0; i < 12; i++)
          () {
            final t = 2 * math.pi * i / 12;
            return Vector3(
              math.sin(t) + 2 * math.sin(2 * t),
              math.sin(3 * t),
              math.cos(t) - 2 * math.cos(2 * t),
            );
          }(),
      ];
      final path = CatmullRomPath(pts, closed: true, alpha: 0.5);
      expect(path.closed, isTrue);
      final f0 = path.frameAt(0.0);
      final f1 = path.frameAt(1.0);
      expect(f0.position.distanceTo(f1.position), closeTo(0, 1e-5));
      expect(f0.tangent.dot(f1.tangent), closeTo(1.0, 1e-4));
      expect(f0.normal.dot(f1.normal), closeTo(1.0, 1e-4));
      expect(f0.binormal.dot(f1.binormal), closeTo(1.0, 1e-4));

      // Swept tubes over closed loops omit interior end caps.
      final tube = buildTubeArrays(
        path,
        radius: 0.1,
        radialSegments: 8,
        stations: 24,
        caps: true,
      );
      expect(tube.positions.length ~/ 3, 24 * 9);
    });
  });

  group('InstancedMesh raycasting and partial range updates', () {
    test(
      'raycastNode hits InstancedMeshComponent and reports instanceIndex',
      () {
        final quad = MeshData(
          positions: Float32List.fromList([
            -0.5,
            -0.5,
            0,
            0.5,
            -0.5,
            0,
            0.5,
            0.5,
            0,
            -0.5,
            0.5,
            0,
          ]),
          vertexCount: 4,
          texCoords: Float32List.fromList([0, 1, 1, 1, 1, 0, 0, 0]),
          indices: [0, 1, 2, 0, 2, 3],
        );
        final instanced = InstancedMesh(
          geometry: _FakeGeometry(quad),
          material: _FakeMaterial(),
        );
        // Add 100 instances along +X (exercises the lazy BVH path >= 64).
        for (var i = 0; i < 100; i++) {
          instanced.addInstance(Matrix4.translationValues(i * 2.0, 0.0, 0.0));
        }
        final root = Node(name: 'root')
          ..addComponent(InstancedMeshComponent(instanced));

        final ray = Ray.originDirection(
          Vector3(84.0, 0.0, 5.0),
          Vector3(0.0, 0.0, -1.0),
        );
        final hit = raycastNode(root, ray);
        expect(hit, isNotNull);
        expect(hit!.instanceIndex, 42);
        expect(hit.distance, closeTo(5.0, 1e-5));
        expect(hit.worldPoint.x, closeTo(84.0, 1e-5));

        // Moving an instance invalidates the lazy BVH and updates raycast hits.
        instanced.updateInstanceRange(42, 1, (index, m) {
          m.setTranslationRaw(84.0, 10.0, 0.0);
        });
        expect(raycastNode(root, ray), isNull);
      },
    );

    test(
      'updateInstanceRange coalesces dirty ranges accurately across multiple consumers',
      () {
        final quad = MeshData(
          positions: Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 1, 0]),
          vertexCount: 3,
          indices: [0, 1, 2],
        );
        final instanced = InstancedMesh(
          geometry: _FakeGeometry(quad),
          material: _FakeMaterial(),
        );
        for (var i = 0; i < 600; i++) {
          instanced.addInstance(Matrix4.identity());
        }
        // Initial full sync sees null (full upload required).
        expect(instanced.dirtyRangesSince(0), isNull);
        var consumerA = instanced.revision;
        var consumerB = instanced.revision;

        // Disjoint ranges and a third range within mergeGap of the first merge
        // into the first without dropping the second.
        instanced.updateInstanceRange(0, 10, (i, m) {
          m.setTranslationRaw(i.toDouble(), 0, 0);
        });
        instanced.updateInstanceRange(500, 10, (i, m) {
          m.setTranslationRaw(i.toDouble(), 0, 0);
        });
        instanced.updateInstanceRange(60, 10, (i, m) {
          m.setTranslationRaw(i.toDouble(), 0, 0);
        });

        final rangesA = instanced.dirtyRangesSince(consumerA);
        expect(rangesA, isNotNull);
        expect(rangesA, hasLength(2));
        expect(rangesA![0], (start: 0, end: 70));
        expect(rangesA[1], (start: 500, end: 510));
        consumerA = instanced.revision;
        expect(instanced.dirtyRangesSince(consumerA), isEmpty);

        // Second consumer sharing the same InstancedMesh still receives the update.
        final rangesB = instanced.dirtyRangesSince(consumerB);
        expect(rangesB, equals(rangesA));

        // 100 consecutive per-instance updates coalesce in the dirty log
        // without overflowing into a full repack.
        consumerA = instanced.revision;
        for (var i = 0; i < 100; i++) {
          instanced.setInstanceTransform(
            i,
            Matrix4.translationValues(i.toDouble(), 1.0, 0.0),
          );
        }
        final coalesced = instanced.dirtyRangesSince(consumerA);
        expect(coalesced, isNotNull);
        expect(coalesced, equals([(start: 0, end: 100)]));

        // Repeated per-frame disjoint updates past 64 frames keep recently
        // synced consumers on partial uploads instead of forcing a full repack.
        consumerA = instanced.revision;
        for (var frame = 0; frame < 80; frame++) {
          final idx = frame.isEven ? 400 : 10;
          instanced.setInstanceTransform(
            idx,
            Matrix4.translationValues(frame.toDouble(), 0.0, 0.0),
          );
          final frameRanges = instanced.dirtyRangesSince(consumerA);
          expect(frameRanges, isNotNull);
          expect(frameRanges, equals([(start: idx, end: idx + 1)]));
          consumerA = instanced.revision;
        }
      },
    );
  });
}
