import 'dart:typed_data';

import 'package:scene_3d/src/render/bvh_build.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

// TODO(raycast): the tree is built on a geometry's first cast. Cooking the
// node arrays into the scene file beside the geometry would make the first
// pick in a very large scene instant, at the cost of bytes every scene
// carries. [BvhNodes] is plain typed data, so it can be written as is.
/// A bounding volume hierarchy over the triangles of one geometry, for ray
/// queries in the geometry's own space.
///
/// It only narrows which triangles a ray can touch. The caller runs the
/// exact triangle test, so a query through the tree reports what testing
/// every triangle would.
class TriangleBvh {
  TriangleBvh._(this._nodes, this.triangleCount);

  /// Builds a tree over the triangle list that [indices] (or, when null, the
  /// vertex order) forms over positions held either as three floats a vertex
  /// in [positions] or at the start of each [stride]-byte vertex in
  /// [vertices]. Returns null when a position is not finite.
  static TriangleBvh? build({
    Float32List? positions,
    ByteData? vertices,
    int? stride,
    required ByteData? indices,
    required gpu.IndexType indexType,
    required int indexCount,
    required int vertexCount,
  }) {
    assert(positions != null || (vertices != null && stride != null));
    final count = (indices != null ? indexCount : vertexCount) ~/ 3;
    final bounds = Float32List(count * 6);
    final wide = indexType == gpu.IndexType.int32;
    var sum = 0.0;
    for (var t = 0; t < count; t++) {
      var minX = double.infinity,
          minY = double.infinity,
          minZ = double.infinity;
      var maxX = -double.infinity,
          maxY = -double.infinity,
          maxZ = -double.infinity;
      for (var corner = 0; corner < 3; corner++) {
        final i = t * 3 + corner;
        final v = indices == null
            ? i
            : wide
            ? indices.getUint32(i * 4, Endian.little)
            : indices.getUint16(i * 2, Endian.little);
        final double x, y, z;
        if (positions != null) {
          x = positions[v * 3];
          y = positions[v * 3 + 1];
          z = positions[v * 3 + 2];
        } else {
          final o = v * stride!;
          x = vertices!.getFloat32(o, Endian.little);
          y = vertices.getFloat32(o + 4, Endian.little);
          z = vertices.getFloat32(o + 8, Endian.little);
        }
        if (x < minX) minX = x;
        if (y < minY) minY = y;
        if (z < minZ) minZ = z;
        if (x > maxX) maxX = x;
        if (y > maxY) maxY = y;
        if (z > maxZ) maxZ = z;
        sum += x + y + z;
      }
      final o = t * 6;
      bounds[o] = minX;
      bounds[o + 1] = minY;
      bounds[o + 2] = minZ;
      bounds[o + 3] = maxX;
      bounds[o + 4] = maxY;
      bounds[o + 5] = maxZ;
    }
    // One NaN or infinity anywhere poisons the sum.
    if (!sum.isFinite) return null;
    return TriangleBvh._(
      buildBvhNodes(count, bounds, leafSize: _leafSize),
      count,
    );
  }

  static const int _leafSize = 4;

  // How far each node box is grown for a query, as a fraction of the largest
  // coordinate in play. Far above the rounding of the slab and triangle
  // tests, so a triangle the exact test accepts is never behind a rejected
  // box.
  static const double _pad = 1e-6;

  final BvhNodes _nodes;

  /// Triangles the tree covers.
  final int triangleCount;

  // Queries are single-threaded and never nest.
  final Int32List _stack = Int32List(96);
  Int32List _candidates = Int32List(64);

  double _padFor(double ox, double oy, double oz) {
    if (_nodes.nodeCount == 0) return 0.0;
    final b = _nodes.bounds;
    final root = (_nodes.nodeCount - 1) * 6;
    var scale = ox.abs();
    if (oy.abs() > scale) scale = oy.abs();
    if (oz.abs() > scale) scale = oz.abs();
    for (var i = 0; i < 6; i++) {
      final v = b[root + i].abs();
      if (v > scale) scale = v;
    }
    return scale * _pad + 1e-30;
  }

  // The ray parameter at which it enters node [o]'s padded box, or infinity
  // when it misses the box within [0, limit].
  double _entry(
    int o,
    double pad,
    double ox,
    double oy,
    double oz,
    double ix,
    double iy,
    double iz,
    double limit,
  ) {
    final b = _nodes.bounds;
    var tMin = 0.0;
    var tMax = limit;
    // A zero direction component gives an infinite reciprocal, and the
    // products below then sort an origin inside the slab to (-inf, +inf) and
    // one outside to an empty range. Zero times infinity is NaN, which only
    // arises on a padded face and is read as inside.
    var t1 = (b[o] - pad - ox) * ix;
    var t2 = (b[o + 3] + pad - ox) * ix;
    if (t1 != t1) t1 = double.negativeInfinity;
    if (t2 != t2) t2 = double.infinity;
    if (t1 > t2) {
      final s = t1;
      t1 = t2;
      t2 = s;
    }
    if (t1 > tMin) tMin = t1;
    if (t2 < tMax) tMax = t2;
    if (tMin > tMax) return double.infinity;
    t1 = (b[o + 1] - pad - oy) * iy;
    t2 = (b[o + 4] + pad - oy) * iy;
    if (t1 != t1) t1 = double.negativeInfinity;
    if (t2 != t2) t2 = double.infinity;
    if (t1 > t2) {
      final s = t1;
      t1 = t2;
      t2 = s;
    }
    if (t1 > tMin) tMin = t1;
    if (t2 < tMax) tMax = t2;
    if (tMin > tMax) return double.infinity;
    t1 = (b[o + 2] - pad - oz) * iz;
    t2 = (b[o + 5] + pad - oz) * iz;
    if (t1 != t1) t1 = double.negativeInfinity;
    if (t2 != t2) t2 = double.infinity;
    if (t1 > t2) {
      final s = t1;
      t1 = t2;
      t2 = s;
    }
    if (t1 > tMin) tMin = t1;
    if (t2 < tMax) tMax = t2;
    if (tMin > tMax) return double.infinity;
    return tMin;
  }

  /// Calls [visit], in ascending triangle order, for every triangle whose
  /// leaf box the ray from (`ox`, `oy`, `oz`) along (`dx`, `dy`, `dz`)
  /// touches within parameter [limit].
  void visitCandidates(
    double ox,
    double oy,
    double oz,
    double dx,
    double dy,
    double dz,
    double limit,
    void Function(int triangle) visit,
  ) {
    final nodeCount = _nodes.nodeCount;
    if (nodeCount == 0) return;
    final pad = _padFor(ox, oy, oz);
    final ix = 1.0 / dx, iy = 1.0 / dy, iz = 1.0 / dz;
    final children = _nodes.children;
    final order = _nodes.order;
    final stack = _stack;
    var found = 0;
    var top = 0;
    stack[top++] = nodeCount - 1;
    while (top > 0) {
      final node = stack[--top];
      if (_entry(node * 6, pad, ox, oy, oz, ix, iy, iz, limit) ==
          double.infinity) {
        continue;
      }
      final left = children[node * 2];
      if (left >= 0) {
        stack[top++] = left;
        stack[top++] = children[node * 2 + 1];
        continue;
      }
      final first = ~left;
      final end = first + children[node * 2 + 1];
      if (found + (end - first) > _candidates.length) {
        final grown = Int32List(_candidates.length * 2);
        grown.setRange(0, found, _candidates);
        _candidates = grown;
      }
      for (var slot = first; slot < end; slot++) {
        _candidates[found++] = order[slot];
      }
    }
    final candidates = _candidates;
    if (found > 1) Int32List.sublistView(candidates, 0, found).sort();
    for (var i = 0; i < found; i++) {
      visit(candidates[i]);
    }
  }

  /// Walks the tree nearest box first, calling [visit] for each triangle in
  /// a leaf the ray touches within the current limit. [visit] returns the
  /// limit to use from then on, which a caller shrinks as it finds hits so
  /// boxes past the nearest hit are skipped.
  void visitNearestFirst(
    double ox,
    double oy,
    double oz,
    double dx,
    double dy,
    double dz,
    double limit,
    double Function(int triangle, double limit) visit,
  ) {
    final nodeCount = _nodes.nodeCount;
    if (nodeCount == 0) return;
    final pad = _padFor(ox, oy, oz);
    final ix = 1.0 / dx, iy = 1.0 / dy, iz = 1.0 / dz;
    final children = _nodes.children;
    final order = _nodes.order;
    final stack = _stack;
    var top = 0;
    stack[top++] = nodeCount - 1;
    while (top > 0) {
      final node = stack[--top];
      final left = children[node * 2];
      if (left < 0) {
        // The box was tested when pushed, but the limit may have shrunk.
        if (_entry(node * 6, pad, ox, oy, oz, ix, iy, iz, limit) ==
            double.infinity) {
          continue;
        }
        final first = ~left;
        final end = first + children[node * 2 + 1];
        for (var slot = first; slot < end; slot++) {
          limit = visit(order[slot], limit);
        }
        continue;
      }
      final right = children[node * 2 + 1];
      final leftEntry = _entry(left * 6, pad, ox, oy, oz, ix, iy, iz, limit);
      final rightEntry = _entry(right * 6, pad, ox, oy, oz, ix, iy, iz, limit);
      // Push the farther child first, so the nearer one is popped next.
      if (leftEntry <= rightEntry) {
        if (rightEntry != double.infinity) stack[top++] = right;
        if (leftEntry != double.infinity) stack[top++] = left;
      } else {
        if (leftEntry != double.infinity) stack[top++] = left;
        stack[top++] = right;
      }
    }
  }
}
