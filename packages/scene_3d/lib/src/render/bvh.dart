import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/render/render_scene.dart';
import 'package:vector_math/vector_math.dart';

/// A bounding volume hierarchy over the bounded [RenderItem]s of a
/// [RenderScene].
///
/// Built from each item's world-space AABB. A render pass queries it with
/// its view frustum to collect potentially-visible items without testing
/// every item in the scene.
///
/// Nodes live in flat typed-data arrays rather than a pointer tree, so
/// build, refit, and query all stream contiguous memory. The build sorts
/// items along a Morton curve with a radix sort and splits ranges at the
/// median, which costs O(n) per level with no per-level sorting; children
/// are allocated before their parent, so [refit] is a single forward pass.
///
/// Engine-internal; rebuilt by [RenderScene] when the scene changes.
class Bvh {
  Bvh._(this._bounds, this._children, this._items, this._nodeCount);

  /// Builds a BVH over [items]. Every item must have a non-null
  /// [RenderItem.worldBounds].
  factory Bvh.build(List<RenderItem> items) {
    final n = items.length;
    if (n == 0) {
      return Bvh._(Float32List(0), Int32List(0), const [], 0);
    }

    // Quantize each item's centroid into a 30-bit Morton key.
    final centroids = Float32List(n * 3);
    var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
    var maxX = -double.infinity,
        maxY = -double.infinity,
        maxZ = -double.infinity;
    for (var i = 0; i < n; i++) {
      final b = items[i].worldBounds!;
      final cx = (b.min.x + b.max.x) * 0.5;
      final cy = (b.min.y + b.max.y) * 0.5;
      final cz = (b.min.z + b.max.z) * 0.5;
      centroids[i * 3] = cx;
      centroids[i * 3 + 1] = cy;
      centroids[i * 3 + 2] = cz;
      if (cx < minX) minX = cx;
      if (cy < minY) minY = cy;
      if (cz < minZ) minZ = cz;
      if (cx > maxX) maxX = cx;
      if (cy > maxY) maxY = cy;
      if (cz > maxZ) maxZ = cz;
    }
    final spanX = maxX - minX, spanY = maxY - minY, spanZ = maxZ - minZ;
    final scaleX = spanX > 0 ? 1023.0 / spanX : 0.0;
    final scaleY = spanY > 0 ? 1023.0 / spanY : 0.0;
    final scaleZ = spanZ > 0 ? 1023.0 / spanZ : 0.0;
    final keys = Uint32List(n);
    for (var i = 0; i < n; i++) {
      final qx = ((centroids[i * 3] - minX) * scaleX).toInt();
      final qy = ((centroids[i * 3 + 1] - minY) * scaleY).toInt();
      final qz = ((centroids[i * 3 + 2] - minZ) * scaleZ).toInt();
      keys[i] =
          _spreadBits(qx) | (_spreadBits(qy) << 1) | (_spreadBits(qz) << 2);
    }

    // Radix-sort item indices by Morton key, three 10-bit passes.
    var order = Uint32List(n);
    var scratch = Uint32List(n);
    for (var i = 0; i < n; i++) {
      order[i] = i;
    }
    final histogram = Uint32List(1024);
    for (var shift = 0; shift < 30; shift += 10) {
      histogram.fillRange(0, 1024, 0);
      for (var i = 0; i < n; i++) {
        histogram[(keys[order[i]] >> shift) & 1023]++;
      }
      var sum = 0;
      for (var bucket = 0; bucket < 1024; bucket++) {
        final count = histogram[bucket];
        histogram[bucket] = sum;
        sum += count;
      }
      for (var i = 0; i < n; i++) {
        final index = order[i];
        scratch[histogram[(keys[index] >> shift) & 1023]++] = index;
      }
      final swap = order;
      order = scratch;
      scratch = swap;
    }

    // Emit nodes over the sorted order, splitting ranges at the median.
    // Post-order allocation, so both children of a node precede it.
    final nodeCap = 2 * n - 1;
    final bounds = Float32List(nodeCap * 6);
    final children = Int32List(nodeCap * 2);
    final leafItems = List<RenderItem>.filled(n, items[0]);
    var nodeCount = 0;
    var leafCount = 0;

    int emit(int lo, int hi) {
      if (hi - lo == 1) {
        final item = items[order[lo]];
        final leaf = leafCount++;
        leafItems[leaf] = item;
        final node = nodeCount++;
        final b = item.worldBounds!;
        final o = node * 6;
        bounds[o] = b.min.x;
        bounds[o + 1] = b.min.y;
        bounds[o + 2] = b.min.z;
        bounds[o + 3] = b.max.x;
        bounds[o + 4] = b.max.y;
        bounds[o + 5] = b.max.z;
        children[node * 2] = ~leaf;
        return node;
      }
      final mid = (lo + hi) >> 1;
      final left = emit(lo, mid);
      final right = emit(mid, hi);
      final node = nodeCount++;
      final o = node * 6, l = left * 6, r = right * 6;
      for (var axis = 0; axis < 3; axis++) {
        final lMin = bounds[l + axis], rMin = bounds[r + axis];
        bounds[o + axis] = lMin < rMin ? lMin : rMin;
        final lMax = bounds[l + 3 + axis], rMax = bounds[r + 3 + axis];
        bounds[o + 3 + axis] = lMax > rMax ? lMax : rMax;
      }
      children[node * 2] = left;
      children[node * 2 + 1] = right;
      return node;
    }

    emit(0, n);
    return Bvh._(bounds, children, leafItems, nodeCount);
  }

  // Node storage. Node i owns bounds[i*6..i*6+6) as
  // (minX, minY, minZ, maxX, maxY, maxZ). children[i*2] is the left child
  // index, or ~leafIndex for a leaf (children[i*2+1] then unused). The
  // root is the last node.
  final Float32List _bounds;
  final Int32List _children;
  final List<RenderItem> _items;
  final int _nodeCount;

  /// Items this tree was built over.
  int get itemCount => _items.length;

  /// Bumped by every [refit], so a consumer caching query results against
  /// this tree can tell its leaf bounds may have moved.
  int get revision => _revision;
  int _revision = 0;

  // Traversal stack, sized for a balanced tree far deeper than any
  // realistic item count. Queries are single-threaded and never nest (a
  // visit callback must not query the same Bvh).
  final Int32List _stack = Int32List(64);
  final Int32List _planeStack = Int32List(64);

  // Each masked plane is one bit of an int that stays small on the web.
  static const int _maxMaskedPlanes = 30;

  // Frustum planes then additional planes as (nx, ny, nz, constant) rows,
  // reloaded per query. Grows to fit the largest plane count seen.
  Float64List _planes = Float64List(24);

  /// Calls [visit] once for every item whose world AABB intersects
  /// [frustum]. Returns how many it visited; a rejected node's subtree is
  /// skipped whole, so [itemCount] minus this is the number rejected.
  ///
  /// A node wholly inside a plane keeps it from being tested below, and one
  /// inside every plane hands out its whole subtree. Planes past the first
  /// 30 are tested at every node.
  int query(
    Frustum frustum,
    void Function(RenderItem) visit, {
    List<Plane> additionalPlanes = const [],
  }) {
    if (_nodeCount == 0) return 0;
    final planeCount = 6 + additionalPlanes.length;
    if (_planes.length < planeCount * 4) {
      _planes = Float64List(planeCount * 4);
    }
    for (var i = 0; i < additionalPlanes.length; i++) {
      _loadPlane(6 + i, additionalPlanes[i]);
    }
    _loadPlane(0, frustum.plane0);
    _loadPlane(1, frustum.plane1);
    _loadPlane(2, frustum.plane2);
    _loadPlane(3, frustum.plane3);
    _loadPlane(4, frustum.plane4);
    _loadPlane(5, frustum.plane5);
    final bounds = _bounds;
    final children = _children;
    final planes = _planes;
    final stack = _stack;
    final planeStack = _planeStack;
    final maskedCount = math.min(planeCount, _maxMaskedPlanes);
    final unmaskedStart = maskedCount * 4, unmaskedEnd = planeCount * 4;
    var top = 0;
    planeStack[top] = (1 << maskedCount) - 1;
    stack[top++] = _nodeCount - 1;
    var visited = 0;
    while (top > 0) {
      final node = stack[--top];
      // The masked planes this node may still cross, one bit each. Its parent
      // lies wholly inside the others.
      var crossed = planeStack[top];
      final o = node * 6;
      final minX = bounds[o], maxX = bounds[o + 3];
      final minY = bounds[o + 1], maxY = bounds[o + 4];
      final minZ = bounds[o + 2], maxZ = bounds[o + 5];
      // Outside when the corner farthest along a plane's normal is below
      // that plane, matching Frustum.intersectsWithAabb3.
      var outside = false;
      for (var bit = 1, p = 0; bit <= crossed; bit <<= 1, p += 4) {
        if (crossed & bit == 0) continue;
        final nx = planes[p], ny = planes[p + 1], nz = planes[p + 2];
        final constant = planes[p + 3];
        if (nx * (nx < 0 ? minX : maxX) +
                ny * (ny < 0 ? minY : maxY) +
                nz * (nz < 0 ? minZ : maxZ) +
                constant <
            0) {
          outside = true;
          break;
        }
        if (nx * (nx < 0 ? maxX : minX) +
                ny * (ny < 0 ? maxY : minY) +
                nz * (nz < 0 ? maxZ : minZ) +
                constant >=
            0) {
          crossed ^= bit;
        }
      }
      for (var p = unmaskedStart; p < unmaskedEnd && !outside; p += 4) {
        final nx = planes[p], ny = planes[p + 1], nz = planes[p + 2];
        outside =
            nx * (nx < 0 ? minX : maxX) +
                ny * (ny < 0 ? minY : maxY) +
                nz * (nz < 0 ? minZ : maxZ) +
                planes[p + 3] <
            0;
      }
      if (outside) continue;
      final left = children[node * 2];
      if (left < 0) {
        visit(_items[~left]);
        visited++;
        continue;
      }
      if (crossed == 0 && unmaskedStart == unmaskedEnd) {
        // The build numbers a subtree's leaves in one run.
        var first = left;
        while (first >= 0) {
          first = children[first * 2];
        }
        var last = children[node * 2 + 1];
        while (children[last * 2] >= 0) {
          last = children[last * 2 + 1];
        }
        final firstLeaf = ~first;
        final lastLeaf = ~children[last * 2];
        for (var leaf = lastLeaf; leaf >= firstLeaf; leaf--) {
          visit(_items[leaf]);
        }
        visited += lastLeaf - firstLeaf + 1;
        continue;
      }
      planeStack[top] = crossed;
      stack[top++] = left;
      planeStack[top] = crossed;
      stack[top++] = children[node * 2 + 1];
    }
    return visited;
  }

  /// The smallest [leafBound] over items whose world AABB intersects
  /// [frustum], searched nearest first and pruned by a lower bound on each
  /// node: the larger of its nearest corner's planar depth along [forward]
  /// from [eye] and its distance from [eye] times [cosHalfAngle] (no point in
  /// the frustum lies farther off-axis than the frustum's corner ray). Both
  /// bounds hold for every item inside a node, so a node that cannot beat
  /// [best] is skipped whole.
  ///
  /// [leafBound] returns an item's own bound, or infinity to ignore it. The
  /// search ends as soon as the best bound reaches [floor].
  double nearestBound(
    Frustum frustum,
    Vector3 eye,
    Vector3 forward,
    double cosHalfAngle,
    double Function(RenderItem item, double best) leafBound, {
    List<Plane> additionalPlanes = const [],
    double best = double.infinity,
    double floor = double.negativeInfinity,
  }) {
    if (_nodeCount == 0) return best;
    final planeCount = 6 + additionalPlanes.length;
    if (_planes.length < planeCount * 4) {
      _planes = Float64List(planeCount * 4);
    }
    for (var i = 0; i < additionalPlanes.length; i++) {
      _loadPlane(6 + i, additionalPlanes[i]);
    }
    _loadPlane(0, frustum.plane0);
    _loadPlane(1, frustum.plane1);
    _loadPlane(2, frustum.plane2);
    _loadPlane(3, frustum.plane3);
    _loadPlane(4, frustum.plane4);
    _loadPlane(5, frustum.plane5);
    final bounds = _bounds;
    final children = _children;
    final planes = _planes;
    final rowsEnd = planeCount * 4;
    final stack = _stack;
    final ex = eye.x, ey = eye.y, ez = eye.z;
    final fx = forward.x, fy = forward.y, fz = forward.z;
    var top = 0;
    stack[top++] = _nodeCount - 1;
    while (top > 0) {
      final node = stack[--top];
      final o = node * 6;
      final lower = aabbDepthLowerBound(
        bounds[o],
        bounds[o + 1],
        bounds[o + 2],
        bounds[o + 3],
        bounds[o + 4],
        bounds[o + 5],
        ex,
        ey,
        ez,
        fx,
        fy,
        fz,
        cosHalfAngle,
      );
      if (lower >= best) continue;
      var outside = false;
      for (var p = 0; p < rowsEnd; p += 4) {
        final nx = planes[p], ny = planes[p + 1], nz = planes[p + 2];
        final px = nx < 0 ? bounds[o] : bounds[o + 3];
        final py = ny < 0 ? bounds[o + 1] : bounds[o + 4];
        final pz = nz < 0 ? bounds[o + 2] : bounds[o + 5];
        if (nx * px + ny * py + nz * pz + planes[p + 3] < 0) {
          outside = true;
          break;
        }
      }
      if (outside) continue;
      final left = children[node * 2];
      if (left < 0) {
        final bound = leafBound(_items[~left], best);
        if (bound < best) {
          best = bound;
          if (best <= floor) return best;
        }
        continue;
      }
      // Visit the nearer child first, so a tight bound prunes the other.
      final right = children[node * 2 + 1];
      final leftNear = _nodeDistance2(left * 6, ex, ey, ez);
      final rightNear = _nodeDistance2(right * 6, ex, ey, ez);
      if (leftNear <= rightNear) {
        stack[top++] = right;
        stack[top++] = left;
      } else {
        stack[top++] = left;
        stack[top++] = right;
      }
    }
    return best;
  }

  double _nodeDistance2(int o, double x, double y, double z) {
    final b = _bounds;
    final dx = x < b[o] ? b[o] - x : (x > b[o + 3] ? x - b[o + 3] : 0.0);
    final dy = y < b[o + 1]
        ? b[o + 1] - y
        : (y > b[o + 4] ? y - b[o + 4] : 0.0);
    final dz = z < b[o + 2]
        ? b[o + 2] - z
        : (z > b[o + 5] ? z - b[o + 5] : 0.0);
    return dx * dx + dy * dy + dz * dz;
  }

  void _loadPlane(int index, Plane plane) {
    final o = index * 4;
    _planes[o] = plane.normal.x;
    _planes[o + 1] = plane.normal.y;
    _planes[o + 2] = plane.normal.z;
    _planes[o + 3] = plane.constant;
  }

  /// Calls [visit] once for every item whose world AABB intersects [box].
  ///
  /// Used to scatter a light's influence volume onto the items it can reach,
  /// so each item collects only the lights near it.
  void queryAabb(Aabb3 box, void Function(RenderItem) visit) {
    if (_nodeCount == 0) return;
    final minX = box.min.x, minY = box.min.y, minZ = box.min.z;
    final maxX = box.max.x, maxY = box.max.y, maxZ = box.max.z;
    final bounds = _bounds;
    final children = _children;
    final stack = _stack;
    var top = 0;
    stack[top++] = _nodeCount - 1;
    while (top > 0) {
      final node = stack[--top];
      final o = node * 6;
      if (bounds[o] > maxX ||
          bounds[o + 1] > maxY ||
          bounds[o + 2] > maxZ ||
          bounds[o + 3] < minX ||
          bounds[o + 4] < minY ||
          bounds[o + 5] < minZ) {
        continue;
      }
      final left = children[node * 2];
      if (left < 0) {
        visit(_items[~left]);
        continue;
      }
      stack[top++] = left;
      stack[top++] = children[node * 2 + 1];
    }
  }

  /// Recomputes every node's AABB from the leaves' current
  /// [RenderItem.worldBounds] without changing the tree topology.
  ///
  /// Valid only while the item set and each leaf's item are unchanged
  /// since the build; a moved item is fine, an added or removed one
  /// needs a rebuild. Cheaper than a rebuild (O(n), no sort), but tree
  /// quality degrades as items drift from their build-time grouping.
  void refit() {
    _revision++;
    final bounds = _bounds;
    final children = _children;
    // Children precede parents, so one forward pass refreshes everything.
    for (var node = 0; node < _nodeCount; node++) {
      final o = node * 6;
      final left = children[node * 2];
      if (left < 0) {
        final b = _items[~left].worldBounds!;
        bounds[o] = b.min.x;
        bounds[o + 1] = b.min.y;
        bounds[o + 2] = b.min.z;
        bounds[o + 3] = b.max.x;
        bounds[o + 4] = b.max.y;
        bounds[o + 5] = b.max.z;
        continue;
      }
      final l = left * 6, r = children[node * 2 + 1] * 6;
      for (var axis = 0; axis < 3; axis++) {
        final lMin = bounds[l + axis], rMin = bounds[r + axis];
        bounds[o + axis] = lMin < rMin ? lMin : rMin;
        final lMax = bounds[l + 3 + axis], rMax = bounds[r + 3 + axis];
        bounds[o + 3 + axis] = lMax > rMax ? lMax : rMax;
      }
    }
  }

  // Spreads the low 10 bits of [value] so consecutive bits land three
  // apart (Morton interleave).
  static int _spreadBits(int value) {
    var x = value & 0x3ff;
    x = (x | (x << 16)) & 0x030000ff;
    x = (x | (x << 8)) & 0x0300f00f;
    x = (x | (x << 4)) & 0x030c30c3;
    x = (x | (x << 2)) & 0x09249249;
    return x;
  }
}

/// A lower bound on the planar view depth, along unit [fx], [fy], [fz] from
/// the eye at [ex], [ey], [ez], of any point of the AABB `(minX..maxZ)` that
/// lies inside a perspective frustum whose corner ray makes an angle with
/// forward of cosine [cosHalfAngle]. Zero or negative when the box reaches
/// the eye's plane.
double aabbDepthLowerBound(
  double minX,
  double minY,
  double minZ,
  double maxX,
  double maxY,
  double maxZ,
  double ex,
  double ey,
  double ez,
  double fx,
  double fy,
  double fz,
  double cosHalfAngle,
) {
  // Planar depth is linear, so its minimum over the box is at the corner
  // farthest against forward.
  final cornerX = fx < 0 ? maxX : minX;
  final cornerY = fy < 0 ? maxY : minY;
  final cornerZ = fz < 0 ? maxZ : minZ;
  final planar =
      (cornerX - ex) * fx + (cornerY - ey) * fy + (cornerZ - ez) * fz;
  final dx = ex < minX ? minX - ex : (ex > maxX ? ex - maxX : 0.0);
  final dy = ey < minY ? minY - ey : (ey > maxY ? ey - maxY : 0.0);
  final dz = ez < minZ ? minZ - ez : (ez > maxZ ? ez - maxZ : 0.0);
  final radial = math.sqrt(dx * dx + dy * dy + dz * dz) * cosHalfAngle;
  return planar > radial ? planar : radial;
}
