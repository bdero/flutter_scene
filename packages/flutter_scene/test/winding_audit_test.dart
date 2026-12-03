// Pure-CPU tests for triangle winding diagnostics and GeometryBuilder
// orientation helpers. No GPU context is required, so this runs on both VM
// and web test runners.

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/geometry/primitives.dart';
import 'package:scene_world_3d/src/geometry/swept_geometry.dart';
import 'package:scene_world_3d/src/geometry/winding_audit.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

List<int> _reverseIndices(List<int> indices) {
  final out = List<int>.of(indices);
  for (var i = 0; i + 2 < out.length; i += 3) {
    final tmp = out[i + 1];
    out[i + 1] = out[i + 2];
    out[i + 2] = tmp;
  }
  return out;
}

class _StubGeometry extends Geometry {
  _StubGeometry(
    this._positions, {
    Float32List? normals,
    List<int>? indices,
    bool flipped = false,
  }) : _normals = normals,
       _indexCount = indices?.length ?? 0,
       _indices = indices == null ? null : _packUint32(indices) {
    sourceWindingFlipped = flipped;
  }

  final Float32List _positions;
  final Float32List? _normals;
  final ByteData? _indices;
  final int _indexCount;

  static ByteData _packUint32(List<int> indices) {
    final list = Uint32List.fromList(indices);
    return ByteData.sublistView(list);
  }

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
    indexType: gpu.IndexType.int32,
    vertexCount: _positions.length ~/ 3,
    indexCount: _indexCount,
  );

  @override
  Float32List? get cpuNormals => _normals;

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

void main() {
  group('auditMeshWinding on built-in primitives', () {
    test('reports zero issues for all built-in primitive arrays', () {
      void check(
        String name,
        Float32List positions,
        Float32List? normals,
        List<int> indices,
      ) {
        final issues = auditMeshWinding(
          positions: positions,
          normals: normals,
          indices: indices,
        );
        expect(issues, isEmpty, reason: '$name should pass winding audit');
      }

      final path = PolylinePath([
        Vector3(0, 0, 0),
        Vector3(0, 1, 0),
        Vector3(1, 2, 0),
      ]);
      final primitives = <String, PrimitiveArrays>{
        'cuboid': buildCuboidArrays(Vector3(2, 3, 4)),
        'plane': buildPlaneArrays(
          width: 4,
          depth: 4,
          segmentsX: 2,
          segmentsZ: 2,
        ),
        'sphere': buildSphereArrays(radius: 1.5, segments: 12, rings: 8),
        'icosphere': buildIcosphereArrays(radius: 1.0, subdivisions: 2),
        'cylinder_capped': buildCylinderArrays(
          bottomRadius: 1.0,
          topRadius: 0.5,
          height: 2.0,
          radialSegments: 12,
          heightSegments: 2,
          bottomCap: true,
          topCap: true,
        ),
        'cylinder_open': buildCylinderArrays(
          bottomRadius: 1.0,
          topRadius: 1.0,
          height: 2.0,
          radialSegments: 12,
          heightSegments: 1,
          bottomCap: false,
          topCap: false,
        ),
        'capsule': buildCapsuleArrays(
          radius: 0.5,
          height: 2.0,
          radialSegments: 12,
          capRings: 4,
        ),
        'torus': buildTorusArrays(
          radius: 1.0,
          tubeRadius: 0.3,
          radialSegments: 8,
          tubularSegments: 16,
        ),
        'wedge': buildWedgeArrays(Vector3(2, 1, 3)),
        'disc': buildDiscArrays(radius: 1.0, segments: 12),
        'ring': buildRingArrays(
          innerRadius: 0.5,
          outerRadius: 1.0,
          segments: 12,
        ),
      };

      for (final entry in primitives.entries) {
        check(
          entry.key,
          entry.value.positions,
          entry.value.normals,
          entry.value.indices,
        );
      }

      final tube = buildTubeArrays(
        path,
        radius: 0.25,
        radialSegments: 8,
        stations: 8,
        caps: true,
      );
      check('tube_capped', tube.positions, tube.normals, tube.indices);

      final extrude = buildExtrudeArrays(
        path,
        profile: [
          Vector2(-0.2, -0.2),
          Vector2(0.2, -0.2),
          Vector2(0.2, 0.2),
          Vector2(-0.2, 0.2),
        ],
        stations: 8,
        caps: true,
      );
      check(
        'extrude_capped',
        extrude.positions,
        extrude.normals,
        extrude.indices,
      );

      final lathe = buildLatheMeshData(
        [Vector2(0.5, 0), Vector2(1.0, 1), Vector2(0.4, 2)],
        segments: 12,
        capStart: true,
        capEnd: true,
      );
      expect(lathe.findWindingIssues(), isEmpty);

      final roundedBox = buildRoundedBoxMeshData(
        Vector3(2, 2, 2),
        radius: 0.2,
        segments: 3,
      );
      expect(roundedBox.findWindingIssues(), isEmpty);
    });
  });

  group('auditMeshWinding defect detection', () {
    test('detects inverted UV-seamed sphere even when normals are omitted', () {
      final sphere = buildSphereArrays(radius: 1.2, segments: 14, rings: 10);
      final invertedIndices = _reverseIndices(sphere.indices);

      final issues = auditMeshWinding(
        positions: sphere.positions,
        normals: null,
        indices: invertedIndices,
      );

      expect(issues, hasLength(1));
      expect(issues.first.kind, WindingIssueKind.negativeVolume);
      expect(issues.first.signedVolume, lessThan(-6.0));
      expect(issues.first.componentCount, 1);
      expect(issues.first.describe(), contains('inside-out'));
    });

    test(
      'detects both opposing normals and negative volume on inverted box',
      () {
        final box = buildCuboidArrays(Vector3(2, 3, 4));
        final invertedIndices = _reverseIndices(box.indices);

        final issues = auditMeshWinding(
          positions: box.positions,
          normals: box.normals,
          indices: invertedIndices,
        );

        expect(
          issues.map((i) => i.kind),
          containsAll([
            WindingIssueKind.opposingNormals,
            WindingIssueKind.negativeVolume,
          ]),
        );
        final normalIssue = issues.firstWhere(
          (i) => i.kind == WindingIssueKind.opposingNormals,
        );
        expect(normalIssue.opposingTriangleCount, 12);
        expect(normalIssue.triangleCount, 12);

        final volIssue = issues.firstWhere(
          (i) => i.kind == WindingIssueKind.negativeVolume,
        );
        expect(volIssue.signedVolume, closeTo(-24.0, 1e-3));
      },
    );

    test('detects a single inverted closed solid inside a compound mesh', () {
      final good = buildCuboidArrays(Vector3(4, 4, 4));
      final bad = buildCuboidArrays(Vector3(0.5, 0.5, 0.5));
      final badInverted = _reverseIndices(bad.indices);

      // Offset the small inverted box so it is a disjoint component.
      final goodVerts = good.positions.length ~/ 3;
      final positions = Float32List(
        good.positions.length + bad.positions.length,
      );
      positions.setAll(0, good.positions);
      for (var i = 0; i < bad.positions.length; i += 3) {
        positions[good.positions.length + i] = bad.positions[i] + 10.0;
        positions[good.positions.length + i + 1] = bad.positions[i + 1];
        positions[good.positions.length + i + 2] = bad.positions[i + 2];
      }
      final indices = <int>[
        ...good.indices,
        for (final idx in badInverted) idx + goodVerts,
      ];

      final issues = auditMeshWinding(
        positions: positions,
        normals: null,
        indices: indices,
      );

      expect(issues, hasLength(1));
      expect(issues.first.kind, WindingIssueKind.negativeVolume);
      expect(issues.first.componentCount, 1);
      expect(issues.first.signedVolume, closeTo(-0.125, 1e-3));
    });

    test(
      'does not flag open shells for signed volume when normals are absent',
      () {
        final plane = buildPlaneArrays(
          width: 4,
          depth: 4,
          segmentsX: 2,
          segmentsZ: 2,
        );
        final reversedPlane = _reverseIndices(plane.indices);

        // Without authored normals, an open shell has no inside/outside volume.
        expect(
          auditMeshWinding(
            positions: plane.positions,
            normals: null,
            indices: reversedPlane,
          ),
          isEmpty,
        );

        // With authored +Y normals, reversing the open plane IS caught.
        final withNormals = auditMeshWinding(
          positions: plane.positions,
          normals: plane.normals,
          indices: reversedPlane,
        );
        expect(withNormals, hasLength(1));
        expect(withNormals.first.kind, WindingIssueKind.opposingNormals);
      },
    );

    test('bails cleanly on out-of-range indices without throwing', () {
      final positions = Float32List.fromList([0, 0, 0, 1, 0, 0, 0, 1, 0]);
      expect(
        auditMeshWinding(positions: positions, indices: [0, 1, 99]),
        isEmpty,
      );
    });

    test('MeshData.findWindingIssues delegates to the winding audit', () {
      final box = buildCuboidArrays(Vector3(1, 1, 1));
      final inverted = MeshData(
        positions: box.positions,
        vertexCount: box.positions.length ~/ 3,
        indices: _reverseIndices(box.indices),
      );
      final issues = inverted.findWindingIssues();
      expect(issues, hasLength(1));
      expect(issues.first.kind, WindingIssueKind.negativeVolume);
    });
  });

  group('GeometryBuilder orientation helpers', () {
    test('addQuad with outwardHint auto-flips reversed vertex order', () {
      final builder = GeometryBuilder(deduplicate: false);
      // Four corners on y = 0 in CW order as seen from +Y (would face -Y).
      final a = builder.addVertex(Vector3(0, 0, 0));
      final b = builder.addVertex(Vector3(1, 0, 0));
      final c = builder.addVertex(Vector3(1, 0, 1));
      final d = builder.addVertex(Vector3(0, 0, 1));
      builder.addQuad(a, b, c, d, outwardHint: Vector3(0, 1, 0));

      expect(builder.triangleCount, 2);

      // Generated normals packed into the interleaved buffer should face +Y.
      final bytes = builder.packVertices();
      final floats = ByteData.sublistView(bytes);
      for (var v = 0; v < 4; v++) {
        final nx = floats.getFloat32(v * 72 + 12, Endian.little);
        final ny = floats.getFloat32(v * 72 + 16, Endian.little);
        final nz = floats.getFloat32(v * 72 + 20, Endian.little);
        expect(nx, closeTo(0.0, 1e-5));
        expect(ny, closeTo(1.0, 1e-5));
        expect(nz, closeTo(0.0, 1e-5));
      }
      expect(builder.findWindingIssues(), isEmpty);
    });

    test('addQuad keeps already-CCW vertex order untouched', () {
      final builder = GeometryBuilder(deduplicate: false)
        ..normal(Vector3(0, 1, 0));
      final a = builder.addVertex(Vector3(0, 0, 0));
      final b = builder.addVertex(Vector3(0, 0, 1));
      final c = builder.addVertex(Vector3(1, 0, 1));
      final d = builder.addVertex(Vector3(1, 0, 0));
      builder.addQuad(a, b, c, d, outwardHint: Vector3(0, 1, 0));

      expect(builder.triangleCount, 2);
      expect(builder.findWindingIssues(), isEmpty);
    });

    test('addQuad throws RangeError on out-of-range indices', () {
      final builder = GeometryBuilder()
        ..addVertex(Vector3(0, 0, 0))
        ..addVertex(Vector3(1, 0, 0))
        ..addVertex(Vector3(1, 0, 1));
      expect(() => builder.addQuad(0, 1, 2, 3), throwsRangeError);
    });

    test('addTriangle with outwardHint auto-flips reversed triangles', () {
      final builder = GeometryBuilder(deduplicate: false)
        ..normal(Vector3(0, 1, 0));
      final a = builder.addVertex(Vector3(0, 0, 0));
      final b = builder.addVertex(Vector3(1, 0, 0));
      final c = builder.addVertex(Vector3(0, 0, 1));
      // (a, b, c) faces -Y; hint +Y flips it to (a, c, b).
      builder.addTriangle(a, b, c, outwardHint: Vector3(0, 1, 0));

      expect(builder.findWindingIssues(), isEmpty);
    });

    test('GeometryBuilder.findWindingIssues flags an inverted closed box', () {
      final builder = GeometryBuilder(deduplicate: false);
      final box = buildCuboidArrays(Vector3(2, 2, 2));
      for (var i = 0; i < box.positions.length; i += 3) {
        builder.addVertex(
          Vector3(box.positions[i], box.positions[i + 1], box.positions[i + 2]),
        );
      }
      final inverted = _reverseIndices(box.indices);
      for (var i = 0; i < inverted.length; i += 3) {
        builder.addTriangle(inverted[i], inverted[i + 1], inverted[i + 2]);
      }

      final issues = builder.findWindingIssues();
      expect(issues, hasLength(1));
      expect(issues.first.kind, WindingIssueKind.negativeVolume);
    });
  });

  group('findInvertedMeshes scene audit', () {
    test(
      'reports single-sided inverted nodes and skips double-sided/flipped',
      () {
        final box = buildCuboidArrays(Vector3(2, 2, 2));
        final invertedIndices = _reverseIndices(box.indices);

        final badNode = Node(name: 'inverted_wall');
        final badGeom = _StubGeometry(box.positions, indices: invertedIndices);
        final singleSided = _StubMaterial();

        final doubleSidedNode = Node(name: 'foliage');
        final doubleSidedMat = _StubMaterial()..doubleSided = true;

        final cwSourceNode = Node(name: 'intentional_cw');
        final cwSourceGeom = _StubGeometry(
          box.positions,
          indices: invertedIndices,
          flipped: true,
        );

        final items = <RenderItem>[
          RenderItem(geometry: badGeom, material: singleSided)
            ..visible = true
            ..sourceNode = badNode,
          RenderItem(geometry: badGeom, material: doubleSidedMat)
            ..visible = true
            ..sourceNode = doubleSidedNode,
          RenderItem(geometry: cwSourceGeom, material: singleSided)
            ..visible = true
            ..sourceNode = cwSourceNode,
        ];

        final issues = findInvertedMeshes(items);
        expect(issues, hasLength(1));
        expect(issues.first.node, badNode);
        expect(issues.first.kind, WindingIssueKind.negativeVolume);
        expect(issues.first.describe(), contains('inverted_wall'));
      },
    );

    test(
      'describeWindingIssues formats warnings and returns null when clean',
      () {
        expect(describeWindingIssues(const []), isNull);
        final report = describeWindingIssues([
          const WindingIssue(
            kind: WindingIssueKind.negativeVolume,
            triangleCount: 12,
            signedVolume: -8.0,
          ),
        ]);
        expect(report, isNotNull);
        expect(report, contains('counter-clockwise'));
        expect(report, contains('outwardHint'));
        expect(report, contains('findInvertedMeshes'));
      },
    );

    test('Scene.findInvertedMeshes returns empty for an empty scene', () {
      final scene = Scene();
      expect(scene.findInvertedMeshes(), isEmpty);
    }, skip: !gpuAvailable());
  });
}
