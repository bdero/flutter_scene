import 'dart:typed_data';

/// The most vertices a polygon may have for [triangulateSimplePolygon]. The
/// simplicity check and the ear search are quadratic, so larger polygons
/// fall back.
const int kMaxPolygonVertices = 256;

/// Triangulates the simple polygon whose vertices are the (x, y) pairs in
/// [xy], closed implicitly, by ear clipping.
///
/// Returns the triangles as index triples into the vertices, an empty list
/// when the polygon covers no area, or null when it is not simple (its
/// edges cross or touch away from shared vertices), has too many vertices,
/// or no ear can be found. Consecutive duplicate and collinear vertices are
/// skipped. The triangles do not overlap, so a translucent fill blends each
/// covered point once.
Int32List? triangulateSimplePolygon(Float64List xy) {
  final ring = _cleanRing(xy);
  final n = ring.length;
  if (n < 3) return Int32List(0);
  if (n > kMaxPolygonVertices) return null;
  if (!_isSimple(xy, ring)) return null;

  var area = 0.0;
  for (var i = 0; i < n; i++) {
    final a = ring[i] * 2, b = ring[(i + 1) % n] * 2;
    area += xy[a] * xy[b + 1] - xy[b] * xy[a + 1];
  }
  if (area == 0) return Int32List(0);
  // Ears are convex with respect to the polygon's own orientation.
  final orientation = area > 0 ? 1.0 : -1.0;

  final remaining = List<int>.of(ring);
  final triangles = Int32List((n - 2) * 3);
  var written = 0;
  var guard = 0;
  var i = 0;
  while (remaining.length > 3) {
    if (guard++ > remaining.length * remaining.length + 8) return null;
    final m = remaining.length;
    final prev = remaining[(i + m - 1) % m];
    final curr = remaining[i % m];
    final next = remaining[(i + 1) % m];
    if (_isEar(xy, remaining, prev, curr, next, orientation)) {
      triangles[written++] = prev;
      triangles[written++] = curr;
      triangles[written++] = next;
      remaining.removeAt(i % m);
      guard = 0;
      if (i >= remaining.length) i = 0;
    } else {
      i = (i + 1) % m;
    }
  }
  triangles[written++] = remaining[0];
  triangles[written++] = remaining[1];
  triangles[written++] = remaining[2];
  return Int32List.sublistView(triangles, 0, written);
}

double _cross(Float64List xy, int a, int b, int c) {
  final ax = xy[a * 2], ay = xy[a * 2 + 1];
  return (xy[b * 2] - ax) * (xy[c * 2 + 1] - ay) -
      (xy[b * 2 + 1] - ay) * (xy[c * 2] - ax);
}

// The vertex indices with consecutive duplicates removed, then collinear
// vertices removed until none remain.
List<int> _cleanRing(Float64List xy) {
  bool same(int a, int b) =>
      xy[a * 2] == xy[b * 2] && xy[a * 2 + 1] == xy[b * 2 + 1];
  final ring = <int>[];
  for (var i = 0; i < xy.length ~/ 2; i++) {
    if (ring.isEmpty || !same(ring.last, i)) ring.add(i);
  }
  while (ring.length > 1 && same(ring.first, ring.last)) {
    ring.removeLast();
  }
  var changed = true;
  while (changed && ring.length >= 3) {
    changed = false;
    for (var k = 0; k < ring.length && ring.length >= 3; k++) {
      final prev = ring[(k + ring.length - 1) % ring.length];
      final next = ring[(k + 1) % ring.length];
      if (_cross(xy, prev, ring[k], next) == 0) {
        ring.removeAt(k);
        changed = true;
        k--;
      }
    }
  }
  return ring;
}

bool _onSegment(Float64List xy, int a, int b, int p) {
  final px = xy[p * 2], py = xy[p * 2 + 1];
  final ax = xy[a * 2], ay = xy[a * 2 + 1];
  final bx = xy[b * 2], by = xy[b * 2 + 1];
  return px >= (ax < bx ? ax : bx) &&
      px <= (ax > bx ? ax : bx) &&
      py >= (ay < by ? ay : by) &&
      py <= (ay > by ? ay : by);
}

// Whether segments ab and cd intersect, touching included.
bool _segmentsIntersect(Float64List xy, int a, int b, int c, int d) {
  final d1 = _cross(xy, c, d, a);
  final d2 = _cross(xy, c, d, b);
  final d3 = _cross(xy, a, b, c);
  final d4 = _cross(xy, a, b, d);
  if (((d1 > 0 && d2 < 0) || (d1 < 0 && d2 > 0)) &&
      ((d3 > 0 && d4 < 0) || (d3 < 0 && d4 > 0))) {
    return true;
  }
  return (d1 == 0 && _onSegment(xy, c, d, a)) ||
      (d2 == 0 && _onSegment(xy, c, d, b)) ||
      (d3 == 0 && _onSegment(xy, a, b, c)) ||
      (d4 == 0 && _onSegment(xy, a, b, d));
}

bool _isSimple(Float64List xy, List<int> ring) {
  final n = ring.length;
  for (var i = 0; i < n; i++) {
    final a = ring[i], b = ring[(i + 1) % n];
    for (var j = i + 1; j < n; j++) {
      // Adjacent edges share a vertex by construction.
      if (j == i + 1 || (i == 0 && j == n - 1)) continue;
      final c = ring[j], d = ring[(j + 1) % n];
      if (_segmentsIntersect(xy, a, b, c, d)) return false;
    }
  }
  // A vertex repeated away from its neighbors pinches the polygon.
  for (var i = 0; i < n; i++) {
    for (var j = i + 1; j < n; j++) {
      final a = ring[i], b = ring[j];
      if (xy[a * 2] == xy[b * 2] && xy[a * 2 + 1] == xy[b * 2 + 1]) {
        return false;
      }
    }
  }
  return true;
}

bool _isEar(
  Float64List xy,
  List<int> remaining,
  int prev,
  int curr,
  int next,
  double orientation,
) {
  if (_cross(xy, prev, curr, next) * orientation <= 0) return false;
  for (final p in remaining) {
    if (p == prev || p == curr || p == next) continue;
    // Inside or on the candidate triangle disqualifies it.
    final c1 = _cross(xy, prev, curr, p) * orientation;
    final c2 = _cross(xy, curr, next, p) * orientation;
    final c3 = _cross(xy, next, prev, p) * orientation;
    if (c1 >= 0 && c2 >= 0 && c3 >= 0) return false;
  }
  return true;
}
