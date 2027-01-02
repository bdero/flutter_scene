import 'dart:typed_data';

/// Flat node arrays of a bounding volume hierarchy, as [buildBvhNodes]
/// lays them out.
///
/// Node i owns `bounds[i*6..i*6+6)` as (minX, minY, minZ, maxX, maxY, maxZ).
/// `children[i*2]` is the left child index and `children[i*2+1]` the right,
/// or for a leaf `~firstSlot` and the slot count. Slot k holds source item
/// `order[k]`, and a subtree's slots are one contiguous run. Children precede
/// their parent, so the root is the last node.
class BvhNodes {
  /// Wraps already built arrays.
  BvhNodes(this.bounds, this.children, this.order, this.nodeCount);

  /// Six floats per node.
  final Float32List bounds;

  /// Two ints per node.
  final Int32List children;

  /// The source item index in each leaf slot.
  final Uint32List order;

  /// Nodes in use.
  final int nodeCount;
}

/// Builds a hierarchy over [count] items whose boxes are the rows of
/// [itemBounds] (six floats each, min then max).
///
/// Sorts the items along a Morton curve of their centroids with a radix sort,
/// then splits ranges at the median until a range holds at most [leafSize]
/// items, which costs O(n) per level with no per-level sorting.
BvhNodes buildBvhNodes(int count, Float32List itemBounds, {int leafSize = 1}) {
  assert(leafSize >= 1);
  final n = count;
  if (n == 0) {
    return BvhNodes(Float32List(0), Int32List(0), Uint32List(0), 0);
  }

  // Quantize each item's centroid into a 30-bit Morton key.
  var minX = double.infinity, minY = double.infinity, minZ = double.infinity;
  var maxX = -double.infinity, maxY = -double.infinity, maxZ = -double.infinity;
  for (var i = 0; i < n; i++) {
    final o = i * 6;
    final cx = (itemBounds[o] + itemBounds[o + 3]) * 0.5;
    final cy = (itemBounds[o + 1] + itemBounds[o + 4]) * 0.5;
    final cz = (itemBounds[o + 2] + itemBounds[o + 5]) * 0.5;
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
    final o = i * 6;
    final cx = (itemBounds[o] + itemBounds[o + 3]) * 0.5;
    final cy = (itemBounds[o + 1] + itemBounds[o + 4]) * 0.5;
    final cz = (itemBounds[o + 2] + itemBounds[o + 5]) * 0.5;
    final qx = ((cx - minX) * scaleX).toInt();
    final qy = ((cy - minY) * scaleY).toInt();
    final qz = ((cz - minZ) * scaleZ).toInt();
    keys[i] = _spreadBits(qx) | (_spreadBits(qy) << 1) | (_spreadBits(qz) << 2);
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
      final bucketCount = histogram[bucket];
      histogram[bucket] = sum;
      sum += bucketCount;
    }
    for (var i = 0; i < n; i++) {
      final index = order[i];
      scratch[histogram[(keys[index] >> shift) & 1023]++] = index;
    }
    final swap = order;
    order = scratch;
    scratch = swap;
  }
  final sorted = order;

  // Emit nodes over the sorted order, splitting ranges at the median.
  // Post-order allocation, so both children of a node precede it.
  final nodeCap = 2 * n - 1;
  final bounds = Float32List(nodeCap * 6);
  final children = Int32List(nodeCap * 2);
  var nodeCount = 0;

  int emit(int lo, int hi) {
    if (hi - lo <= leafSize) {
      final node = nodeCount++;
      final o = node * 6;
      var bMinX = double.infinity,
          bMinY = double.infinity,
          bMinZ = double.infinity;
      var bMaxX = -double.infinity,
          bMaxY = -double.infinity,
          bMaxZ = -double.infinity;
      for (var slot = lo; slot < hi; slot++) {
        final s = sorted[slot] * 6;
        if (itemBounds[s] < bMinX) bMinX = itemBounds[s];
        if (itemBounds[s + 1] < bMinY) bMinY = itemBounds[s + 1];
        if (itemBounds[s + 2] < bMinZ) bMinZ = itemBounds[s + 2];
        if (itemBounds[s + 3] > bMaxX) bMaxX = itemBounds[s + 3];
        if (itemBounds[s + 4] > bMaxY) bMaxY = itemBounds[s + 4];
        if (itemBounds[s + 5] > bMaxZ) bMaxZ = itemBounds[s + 5];
      }
      bounds[o] = bMinX;
      bounds[o + 1] = bMinY;
      bounds[o + 2] = bMinZ;
      bounds[o + 3] = bMaxX;
      bounds[o + 4] = bMaxY;
      bounds[o + 5] = bMaxZ;
      children[node * 2] = ~lo;
      children[node * 2 + 1] = hi - lo;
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
  return BvhNodes(bounds, children, sorted, nodeCount);
}

// Spreads the low 10 bits of [value] so consecutive bits land three apart
// (Morton interleave).
int _spreadBits(int value) {
  var x = value & 0x3ff;
  x = (x | (x << 16)) & 0x030000ff;
  x = (x | (x << 8)) & 0x0300f00f;
  x = (x | (x << 4)) & 0x030c30c3;
  x = (x | (x << 2)) & 0x09249249;
  return x;
}
