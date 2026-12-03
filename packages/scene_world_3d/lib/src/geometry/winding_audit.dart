import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/geometry/geometry.dart';
import 'package:scene_world_3d/src/importer/constants.dart'
    show kSkinnedPerVertexSize, kUnskinnedPerVertexSize;
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/node_path.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';

/// The kind of triangle-winding defect reported by [WindingIssue].
/// {@category Geometry}
enum WindingIssueKind {
  /// Non-degenerate triangles whose geometric face normal opposes the mesh's
  /// authored vertex normals.
  opposingNormals,

  /// One or more closed, watertight triangle components whose signed volume is
  /// negative, indicating clockwise (inside-out) winding.
  negativeVolume,
}

/// A triangle-winding defect found in a mesh or scene node.
/// {@category Geometry}
class WindingIssue {
  const WindingIssue({
    required this.kind,
    required this.triangleCount,
    this.node,
    this.opposingTriangleCount = 0,
    this.signedVolume,
    this.componentCount = 1,
  });

  /// The node owning the mesh, or null when auditing standalone mesh data.
  final Node? node;

  /// Which winding check flagged this mesh.
  final WindingIssueKind kind;

  /// Non-degenerate triangles checked in the mesh or affected components.
  final int triangleCount;

  /// Non-degenerate triangles whose geometric normal opposed the authored
  /// vertex normals. Zero for [WindingIssueKind.negativeVolume].
  final int opposingTriangleCount;

  /// Summed signed volume of the inverted closed components, or null for
  /// [WindingIssueKind.opposingNormals].
  final double? signedVolume;

  /// Number of closed watertight components with negative signed volume.
  final int componentCount;

  /// One-line summary naming the node (when known), defect, and fix.
  String describe() {
    final subject = node == null ? 'Mesh' : "'${debugNodePath(node!)}'";
    switch (kind) {
      case WindingIssueKind.opposingNormals:
        return '$subject has $opposingTriangleCount/$triangleCount triangles '
            'wound opposite to authored normals. Reverse triangle index order '
            'so front faces wind counter-clockwise around outward normals.';
      case WindingIssueKind.negativeVolume:
        final solids = componentCount == 1
            ? 'a closed solid'
            : '$componentCount closed solids';
        final volume = signedVolume!.toStringAsFixed(4);
        return '$subject has $solids ($triangleCount triangles, signed volume '
            '$volume) wound clockwise (inside-out). Reverse triangle index '
            'order so front faces wind counter-clockwise.';
    }
  }
}

/// Denser meshes are skipped so debug audits never stall on large imports.
const int _kMaxTrianglesPerMesh = 20000;

/// Grid resolution for welding UV seams and per-face vertex splits during the
/// watertight manifold check. `(_kWeldGrid + 1)^3` stays well below 2^53 so
/// integer position keys remain exact on web (dart2js).
const int _kWeldGrid = 16384;
const int _kWeldStride = _kWeldGrid + 1;

/// Audits triangle arrays for winding defects.
///
/// Pass [normals] only when vertex normals were authored; generated normals
/// always match the triangle winding by construction. When [expectClockwise]
/// is true (for geometry with `sourceWindingFlipped`), the expected sign is
/// inverted.
@internal
List<WindingIssue> auditMeshWinding({
  required Float32List positions,
  Float32List? normals,
  List<int>? indices,
  bool expectClockwise = false,
  Node? node,
}) {
  final vertexCount = positions.length ~/ 3;
  if (vertexCount < 3) return const [];
  final indexCount = indices?.length ?? vertexCount;
  final triangleCount = indexCount ~/ 3;
  if (triangleCount == 0 || triangleCount > _kMaxTrianglesPerMesh) {
    return const [];
  }

  return _auditIndexedTriangles(
    positions: positions,
    vertexCount: vertexCount,
    normals: normals != null && normals.length >= vertexCount * 3
        ? normals
        : null,
    triangleCount: triangleCount,
    indexAt: indices == null ? (i) => i : (i) => indices[i],
    expectClockwise: expectClockwise,
    node: node,
  );
}

/// Audits every single-sided drawn mesh in [items] for winding defects.
@internal
List<WindingIssue> findInvertedMeshes(Iterable<RenderItem> items) {
  final cache = Map<Geometry, List<WindingIssue>>.identity();
  final results = <WindingIssue>[];

  for (final item in items) {
    if (!item.drawsColor || item.material.drawsNothing) continue;
    // Double-sided or intentionally front-culled materials do not rely on
    // outward CCW culling.
    if (item.material.renderCullMode != gpu.CullMode.backFace) continue;
    final geometry = item.geometry;
    if (geometry.primitiveType != gpu.PrimitiveType.triangle) continue;

    final cached = cache.putIfAbsent(geometry, () => _auditGeometry(geometry));
    if (cached.isEmpty) continue;

    final node = item.sourceNode is Node ? item.sourceNode as Node : null;
    for (final issue in cached) {
      results.add(
        WindingIssue(
          node: node,
          kind: issue.kind,
          triangleCount: issue.triangleCount,
          opposingTriangleCount: issue.opposingTriangleCount,
          signedVolume: issue.signedVolume,
          componentCount: issue.componentCount,
        ),
      );
    }
  }
  return results;
}

/// Formats [issues] for the debug console, or returns null when empty.
@internal
String? describeWindingIssues(List<WindingIssue> issues) {
  if (issues.isEmpty) return null;
  final lines = <String>[
    'flutter_scene: inverted triangle winding detected (front faces wind '
        'counter-clockwise).',
    for (final issue in issues) '  ${issue.describe()}',
    '  Use GeometryBuilder.addQuad(..., outwardHint: ...) to orient quads '
        'safely, or Scene.findInvertedMeshes() to audit a whole scene.',
  ];
  return lines.join('\n');
}

List<WindingIssue> _auditGeometry(Geometry geometry) {
  final data = geometry.cpuMeshData;
  final vertexCount = data.vertexCount;
  if (vertexCount < 3) return const [];
  final indices = data.indices;
  final count = indices == null ? vertexCount : data.indexCount;
  final triangleCount = count ~/ 3;
  if (triangleCount == 0 || triangleCount > _kMaxTrianglesPerMesh) {
    return const [];
  }

  Float32List? positions = data.positions;
  Float32List? normals = geometry.cpuNormals;

  if (positions == null) {
    final vertices = data.vertices;
    if (vertices == null) return const [];
    final stride = vertices.lengthInBytes ~/ vertexCount;
    if (stride != kUnskinnedPerVertexSize && stride != kSkinnedPerVertexSize) {
      return const [];
    }
    final extractedPositions = Float32List(vertexCount * 3);
    final extractedNormals = Float32List(vertexCount * 3);
    for (var v = 0; v < vertexCount; v++) {
      final o = v * stride;
      extractedPositions[v * 3] = vertices.getFloat32(o, Endian.little);
      extractedPositions[v * 3 + 1] = vertices.getFloat32(o + 4, Endian.little);
      extractedPositions[v * 3 + 2] = vertices.getFloat32(o + 8, Endian.little);
      extractedNormals[v * 3] = vertices.getFloat32(o + 12, Endian.little);
      extractedNormals[v * 3 + 1] = vertices.getFloat32(o + 16, Endian.little);
      extractedNormals[v * 3 + 2] = vertices.getFloat32(o + 20, Endian.little);
    }
    positions = extractedPositions;
    normals = extractedNormals;
  }

  int indexAt(int i) {
    if (indices == null) return i;
    return data.indexType == gpu.IndexType.int16
        ? indices.getUint16(i * 2, Endian.little)
        : indices.getUint32(i * 4, Endian.little);
  }

  return _auditIndexedTriangles(
    positions: positions,
    vertexCount: vertexCount,
    normals: normals != null && normals.length >= vertexCount * 3
        ? normals
        : null,
    triangleCount: triangleCount,
    indexAt: indexAt,
    expectClockwise: geometry.sourceWindingFlipped,
  );
}

List<WindingIssue> _auditIndexedTriangles({
  required Float32List positions,
  required int vertexCount,
  required Float32List? normals,
  required int triangleCount,
  required int Function(int) indexAt,
  required bool expectClockwise,
  Node? node,
}) {
  final sign = expectClockwise ? -1.0 : 1.0;

  // Pass 1: validate indices, measure mesh bounds, and compare geometric
  // normals against authored normals when present.
  var minX = double.infinity;
  var minY = double.infinity;
  var minZ = double.infinity;
  var maxX = double.negativeInfinity;
  var maxY = double.negativeInfinity;
  var maxZ = double.negativeInfinity;
  var allFinite = true;

  var checkedWithNormals = 0;
  var opposingNormalsCount = 0;
  var stronglyOpposingCount = 0;

  for (var t = 0; t < triangleCount; t++) {
    final i0 = indexAt(t * 3);
    final i1 = indexAt(t * 3 + 1);
    final i2 = indexAt(t * 3 + 2);
    if (i0 < 0 ||
        i0 >= vertexCount ||
        i1 < 0 ||
        i1 >= vertexCount ||
        i2 < 0 ||
        i2 >= vertexCount) {
      // Bail silently on out-of-range indices rather than throwing from a
      // debug diagnostic.
      return const [];
    }

    final o0 = i0 * 3;
    final o1 = i1 * 3;
    final o2 = i2 * 3;
    final x0 = positions[o0];
    final y0 = positions[o0 + 1];
    final z0 = positions[o0 + 2];
    final x1 = positions[o1];
    final y1 = positions[o1 + 1];
    final z1 = positions[o1 + 2];
    final x2 = positions[o2];
    final y2 = positions[o2 + 1];
    final z2 = positions[o2 + 2];

    if (!(x0.isFinite &&
        y0.isFinite &&
        z0.isFinite &&
        x1.isFinite &&
        y1.isFinite &&
        z1.isFinite &&
        x2.isFinite &&
        y2.isFinite &&
        z2.isFinite)) {
      allFinite = false;
      continue;
    }

    if (x0 < minX) minX = x0;
    if (y0 < minY) minY = y0;
    if (z0 < minZ) minZ = z0;
    if (x0 > maxX) maxX = x0;
    if (y0 > maxY) maxY = y0;
    if (z0 > maxZ) maxZ = z0;
    if (x1 < minX) minX = x1;
    if (y1 < minY) minY = y1;
    if (z1 < minZ) minZ = z1;
    if (x1 > maxX) maxX = x1;
    if (y1 > maxY) maxY = y1;
    if (z1 > maxZ) maxZ = z1;
    if (x2 < minX) minX = x2;
    if (y2 < minY) minY = y2;
    if (z2 < minZ) minZ = z2;
    if (x2 > maxX) maxX = x2;
    if (y2 > maxY) maxY = y2;
    if (z2 > maxZ) maxZ = z2;

    if (normals != null) {
      final ex = x1 - x0;
      final ey = y1 - y0;
      final ez = z1 - z0;
      final fx = x2 - x0;
      final fy = y2 - y0;
      final fz = z2 - z0;
      final gx = ey * fz - ez * fy;
      final gy = ez * fx - ex * fz;
      final gz = ex * fy - ey * fx;
      final gLen2 = gx * gx + gy * gy + gz * gz;
      if (!(gLen2 > 1e-12)) continue;

      final nx = normals[o0] + normals[o1] + normals[o2];
      final ny = normals[o0 + 1] + normals[o1 + 1] + normals[o2 + 1];
      final nz = normals[o0 + 2] + normals[o1 + 2] + normals[o2 + 2];
      final nLen2 = nx * nx + ny * ny + nz * nz;
      if (!(nLen2 > 1e-12)) continue;

      checkedWithNormals++;
      final dot = (gx * nx + gy * ny + gz * nz) * sign;
      final scale = math.sqrt(gLen2 * nLen2);
      if (dot < -0.1 * scale) {
        opposingNormalsCount++;
        if (dot < -0.5 * scale) {
          stronglyOpposingCount++;
        }
      }
    }
  }

  final issues = <WindingIssue>[];
  if (checkedWithNormals > 0 &&
      (opposingNormalsCount / checkedWithNormals > 0.05 ||
          stronglyOpposingCount >= 2 ||
          (stronglyOpposingCount >= 1 && checkedWithNormals <= 4))) {
    issues.add(
      WindingIssue(
        node: node,
        kind: WindingIssueKind.opposingNormals,
        triangleCount: checkedWithNormals,
        opposingTriangleCount: opposingNormalsCount,
      ),
    );
  }

  // Pass 2: check closed watertight components for negative signed volume.
  final extentX = maxX - minX;
  final extentY = maxY - minY;
  final extentZ = maxZ - minZ;
  final maxExtent = math.max(extentX, math.max(extentY, extentZ));
  if (!allFinite || !(maxExtent > 1e-7) || triangleCount < 4) {
    return issues;
  }

  final invExtent = _kWeldGrid / maxExtent;
  final posKeyToWeld = <int, int>{};
  final vertexToWeld = Int32List(vertexCount);
  vertexToWeld.fillRange(0, vertexCount, -1);
  var weldedCount = 0;

  int weldVertex(int v) {
    final existing = vertexToWeld[v];
    if (existing >= 0) return existing;
    final o = v * 3;
    final qx = ((positions[o] - minX) * invExtent).round();
    final qy = ((positions[o + 1] - minY) * invExtent).round();
    final qz = ((positions[o + 2] - minZ) * invExtent).round();
    final key = (qx * _kWeldStride + qy) * _kWeldStride + qz;
    var id = posKeyToWeld[key];
    if (id == null) {
      id = weldedCount++;
      posKeyToWeld[key] = id;
    }
    vertexToWeld[v] = id;
    return id;
  }

  final triA = Int32List(triangleCount);
  final triB = Int32List(triangleCount);
  final triC = Int32List(triangleCount);
  final triWa = Int32List(triangleCount);
  final triWb = Int32List(triangleCount);
  final triWc = Int32List(triangleCount);
  var validCount = 0;

  for (var t = 0; t < triangleCount; t++) {
    final i0 = indexAt(t * 3);
    final i1 = indexAt(t * 3 + 1);
    final i2 = indexAt(t * 3 + 2);
    final wa = weldVertex(i0);
    final wb = weldVertex(i1);
    final wc = weldVertex(i2);
    // Collapsed pole/seam triangles become degenerate after welding and do not
    // contribute boundary edges or volume.
    if (wa == wb || wb == wc || wc == wa) continue;
    triA[validCount] = i0;
    triB[validCount] = i1;
    triC[validCount] = i2;
    triWa[validCount] = wa;
    triWb[validCount] = wb;
    triWc[validCount] = wc;
    validCount++;
  }

  if (validCount < 4) return issues;

  final parent = Int32List(validCount);
  for (var i = 0; i < validCount; i++) {
    parent[i] = i;
  }

  int find(int x) {
    while (parent[x] != x) {
      parent[x] = parent[parent[x]];
      x = parent[x];
    }
    return x;
  }

  void union(int a, int b) {
    final ra = find(a);
    final rb = find(b);
    if (ra != rb) parent[rb] = ra;
  }

  final edgeStride = weldedCount + 1;
  final edgeFirstTri = <int, int>{};
  final edgeCount = <int, int>{};
  final edgeDirSum = <int, int>{};

  void addEdge(int u, int v, int t) {
    final lo = u < v ? u : v;
    final hi = u < v ? v : u;
    final dir = u < v ? 1 : -1;
    final key = lo * edgeStride + hi;
    final first = edgeFirstTri[key];
    if (first == null) {
      edgeFirstTri[key] = t;
      edgeCount[key] = 1;
      edgeDirSum[key] = dir;
    } else {
      union(first, t);
      edgeCount[key] = edgeCount[key]! + 1;
      edgeDirSum[key] = edgeDirSum[key]! + dir;
    }
  }

  for (var t = 0; t < validCount; t++) {
    final wa = triWa[t];
    final wb = triWb[t];
    final wc = triWc[t];
    addEdge(wa, wb, t);
    addEdge(wb, wc, t);
    addEdge(wc, wa, t);
  }

  // A closed, consistently oriented solid has every undirected edge shared by
  // exactly two triangles with opposing traversal directions.
  final componentWatertight = List<bool>.filled(validCount, true);
  for (final entry in edgeCount.entries) {
    if (entry.value != 2 || edgeDirSum[entry.key] != 0) {
      componentWatertight[find(edgeFirstTri[entry.key]!)] = false;
    }
  }

  // Accumulate signed volume and bounding extent per watertight component,
  // shifted by each component's first vertex for precision far from the origin.
  final compTriCount = <int, int>{};
  final compVol6 = <int, double>{};
  final compMinX = <int, double>{};
  final compMinY = <int, double>{};
  final compMinZ = <int, double>{};
  final compMaxX = <int, double>{};
  final compMaxY = <int, double>{};
  final compMaxZ = <int, double>{};

  for (var t = 0; t < validCount; t++) {
    final root = find(t);
    if (!componentWatertight[root]) continue;

    final rootOriginOffset = triA[root] * 3;
    final ox = positions[rootOriginOffset];
    final oy = positions[rootOriginOffset + 1];
    final oz = positions[rootOriginOffset + 2];

    final o0 = triA[t] * 3;
    final o1 = triB[t] * 3;
    final o2 = triC[t] * 3;
    final x0 = positions[o0] - ox;
    final y0 = positions[o0 + 1] - oy;
    final z0 = positions[o0 + 2] - oz;
    final x1 = positions[o1] - ox;
    final y1 = positions[o1 + 1] - oy;
    final z1 = positions[o1 + 2] - oz;
    final x2 = positions[o2] - ox;
    final y2 = positions[o2 + 1] - oy;
    final z2 = positions[o2 + 2] - oz;

    final cx = y1 * z2 - z1 * y2;
    final cy = z1 * x2 - x1 * z2;
    final cz = x1 * y2 - y1 * x2;
    final vol6 = x0 * cx + y0 * cy + z0 * cz;

    compTriCount[root] = (compTriCount[root] ?? 0) + 1;
    compVol6[root] = (compVol6[root] ?? 0.0) + vol6;

    final loX = math.min(x0, math.min(x1, x2));
    final loY = math.min(y0, math.min(y1, y2));
    final loZ = math.min(z0, math.min(z1, z2));
    final hiX = math.max(x0, math.max(x1, x2));
    final hiY = math.max(y0, math.max(y1, y2));
    final hiZ = math.max(z0, math.max(z1, z2));

    compMinX[root] = math.min(compMinX[root] ?? loX, loX);
    compMinY[root] = math.min(compMinY[root] ?? loY, loY);
    compMinZ[root] = math.min(compMinZ[root] ?? loZ, loZ);
    compMaxX[root] = math.max(compMaxX[root] ?? hiX, hiX);
    compMaxY[root] = math.max(compMaxY[root] ?? hiY, hiY);
    compMaxZ[root] = math.max(compMaxZ[root] ?? hiZ, hiZ);
  }

  var invertedComponents = 0;
  var invertedTriangles = 0;
  var invertedVolume = 0.0;

  for (final entry in compTriCount.entries) {
    final root = entry.key;
    final count = entry.value;
    if (count < 4) continue;
    final cExtent = math.max(
      compMaxX[root]! - compMinX[root]!,
      math.max(
        compMaxY[root]! - compMinY[root]!,
        compMaxZ[root]! - compMinZ[root]!,
      ),
    );
    if (!(cExtent > 1e-7)) continue;
    final volume = compVol6[root]! / 6.0;
    final threshold = 1e-6 * cExtent * cExtent * cExtent;
    if (volume * sign < -threshold) {
      invertedComponents++;
      invertedTriangles += count;
      invertedVolume += volume;
    }
  }

  if (invertedComponents > 0) {
    issues.add(
      WindingIssue(
        node: node,
        kind: WindingIssueKind.negativeVolume,
        triangleCount: invertedTriangles,
        signedVolume: invertedVolume,
        componentCount: invertedComponents,
      ),
    );
  }

  return issues;
}
