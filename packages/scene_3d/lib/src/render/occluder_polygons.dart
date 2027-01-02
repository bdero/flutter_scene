import 'dart:typed_data';

import 'package:scene_3d/src/geometry/geometry.dart';
import 'package:scene_3d/src/importer/constants.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// A geometry's faces as flat convex polygons, for drawing it as an
/// occluder: four floats of corner count and padding are avoided by keeping
/// every polygon at four corners, a triangle repeating its last.
final class OccluderPolygons {
  OccluderPolygons._(this.positions, this.count, this.version);

  /// Twelve floats a polygon, four corners of x, y, z in the geometry's own
  /// space. A triangle's fourth corner repeats its third.
  final Float32List positions;

  /// Polygons held.
  final int count;

  /// The geometry's data version these were read at.
  final int version;

  static final Expando<Object> _cache = Expando('occluder polygons');
  static const Object _none = Object();

  // A mesh past this is not worth drawing on the CPU every frame.
  static const int maxTriangles = 64;

  /// The polygons of [geometry], or null when it is not a small readable
  /// triangle mesh. Two triangles that share an edge and lie in one plane
  /// become one quad, so a flat face has no seam for a cell to fall in.
  static OccluderPolygons? of(Geometry geometry) {
    final held = _cache[geometry];
    final version = geometry.cpuDataVersion;
    if (held is OccluderPolygons && held.version == version) return held;
    if (identical(held, _none) && _noneVersions[geometry] == version) {
      return null;
    }
    final built = _build(geometry, version);
    if (built == null) {
      _cache[geometry] = _none;
      _noneVersions[geometry] = version;
    } else {
      _cache[geometry] = built;
    }
    return built;
  }

  static final Expando<int> _noneVersions = Expando('occluder versions');

  static OccluderPolygons? _build(Geometry geometry, int version) {
    if (geometry.primitiveType != gpu.PrimitiveType.triangle) return null;
    final data = geometry.cpuMeshData;
    final corners = data.indices != null ? data.indexCount : data.vertexCount;
    final triangles = corners ~/ 3;
    if (triangles == 0 || triangles > maxTriangles) return null;
    final soa = data.positions;
    final packed = data.vertices;
    int? stride;
    if (soa == null) {
      if (packed == null || data.vertexCount == 0) return null;
      stride = packed.lengthInBytes ~/ data.vertexCount;
      if (stride != kUnskinnedPerVertexSize &&
          stride != kSkinnedPerVertexSize) {
        return null;
      }
    }
    final indices = data.indices;
    final wide = data.indexType == gpu.IndexType.int32;
    int vertexOf(int corner) => indices == null
        ? corner
        : wide
        ? indices.getUint32(corner * 4, Endian.little)
        : indices.getUint16(corner * 2, Endian.little);
    double coordinate(int vertex, int axis) => soa != null
        ? soa[vertex * 3 + axis]
        : packed!.getFloat32(vertex * stride! + axis * 4, Endian.little);

    final out = Float32List(triangles * 12);
    var count = 0;
    void corner(int slot, int vertex) {
      final o = count * 12 + slot * 3;
      out[o] = coordinate(vertex, 0);
      out[o + 1] = coordinate(vertex, 1);
      out[o + 2] = coordinate(vertex, 2);
    }

    var t = 0;
    while (t < triangles) {
      final a = vertexOf(t * 3),
          b = vertexOf(t * 3 + 1),
          c = vertexOf(t * 3 + 2);
      var merged = false;
      if (t + 1 < triangles) {
        final next = [
          vertexOf(t * 3 + 3),
          vertexOf(t * 3 + 4),
          vertexOf(t * 3 + 5),
        ];
        final first = [a, b, c];
        final shared = [for (final v in first) next.contains(v)];
        final extra = next.where((v) => !first.contains(v)).toList();
        if (shared.where((s) => s).length == 2 && extra.length == 1) {
          // The next triangle's own corner goes between the two shared ones.
          final lone = shared.indexOf(false);
          final quad = [
            first[lone],
            first[(lone + 1) % 3],
            extra.single,
            first[(lone + 2) % 3],
          ];
          for (var i = 0; i < 4; i++) {
            corner(i, quad[i]);
          }
          if (_flatAndConvex(out, count * 12)) {
            count++;
            t += 2;
            merged = true;
          }
        }
      }
      if (merged) continue;
      corner(0, a);
      corner(1, b);
      corner(2, c);
      corner(3, c);
      count++;
      t++;
    }
    return OccluderPolygons._(out, count, version);
  }

  // Whether the four corners at [o] lie in one plane and turn the same way
  // at every corner.
  static bool _flatAndConvex(Float32List p, int o) {
    double x(int i) => p[o + (i % 4) * 3];
    double y(int i) => p[o + (i % 4) * 3 + 1];
    double z(int i) => p[o + (i % 4) * 3 + 2];
    var nx = 0.0, ny = 0.0, nz = 0.0;
    var scale = 0.0;
    for (var i = 0; i < 4; i++) {
      final ux = x(i + 1) - x(i), uy = y(i + 1) - y(i), uz = z(i + 1) - z(i);
      final vx = x(i + 2) - x(i + 1),
          vy = y(i + 2) - y(i + 1),
          vz = z(i + 2) - z(i + 1);
      final cx = uy * vz - uz * vy,
          cy = uz * vx - ux * vz,
          cz = ux * vy - uy * vx;
      final length2 = cx * cx + cy * cy + cz * cz;
      if (i == 0) {
        nx = cx;
        ny = cy;
        nz = cz;
        scale = length2;
        if (scale <= 0) return false;
        continue;
      }
      // Turning the same way, and in the same plane.
      final dot = cx * nx + cy * ny + cz * nz;
      if (dot <= 0) return false;
      if (dot * dot < length2 * scale * (1 - 1e-6)) return false;
    }
    return true;
  }
}
