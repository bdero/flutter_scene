import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:vector_math/vector_math.dart' show Vector2;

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
/// skipped. A polygon that passes through one point twice, pinching it into
/// loops that neither cross nor nest, is triangulated loop by loop, since
/// every fill rule fills such loops alike. The triangles do not overlap, so
/// a translucent fill blends each covered point once.
Int32List? triangulateSimplePolygon(Float64List xy) {
  final ring = _cleanRing(xy);
  if (ring.length < 3) return Int32List(0);
  if (ring.length > kMaxPolygonVertices) return null;
  final triangles = <int>[];
  if (!_triangulateRing(xy, ring, triangles, 0)) return null;
  return Int32List.fromList(triangles);
}

// Appends [ring]'s triangles to [out], returning false when it cannot.
bool _triangulateRing(
  Float64List xy,
  List<int> ring,
  List<int> out,
  int depth,
) {
  final n = ring.length;
  if (n < 3) return true;
  final pinch = _findPinch(xy, ring);
  if (pinch != null) {
    if (depth > 16) return false;
    final (i, j) = pinch;
    final a = _dropCollinear(xy, ring.sublist(i, j));
    final b = _dropCollinear(xy, [...ring.sublist(j), ...ring.sublist(0, i)]);
    if (!_loopsApart(xy, a, b, ring[i])) return false;
    return _triangulateRing(xy, a, out, depth + 1) &&
        _triangulateRing(xy, b, out, depth + 1);
  }
  if (!_isSimple(xy, ring)) return false;

  var area = 0.0;
  for (var i = 0; i < n; i++) {
    final a = ring[i] * 2, b = ring[(i + 1) % n] * 2;
    area += xy[a] * xy[b + 1] - xy[b] * xy[a + 1];
  }
  if (area == 0) return true;
  // Ears are convex with respect to the polygon's own orientation.
  final orientation = area > 0 ? 1.0 : -1.0;

  final remaining = List<int>.of(ring);
  var guard = 0;
  var i = 0;
  while (remaining.length > 3) {
    if (guard++ > remaining.length * remaining.length + 8) return false;
    final m = remaining.length;
    final prev = remaining[(i + m - 1) % m];
    final curr = remaining[i % m];
    final next = remaining[(i + 1) % m];
    if (_isEar(xy, remaining, prev, curr, next, orientation)) {
      out
        ..add(prev)
        ..add(curr)
        ..add(next);
      remaining.removeAt(i % m);
      guard = 0;
      if (i >= remaining.length) i = 0;
    } else {
      i = (i + 1) % m;
    }
  }
  out.addAll(remaining);
  return true;
}

bool _samePoint(Float64List xy, int a, int b) =>
    xy[a * 2] == xy[b * 2] && xy[a * 2 + 1] == xy[b * 2 + 1];

// Ring positions i < j holding the same point, or null.
(int, int)? _findPinch(Float64List xy, List<int> ring) {
  for (var i = 0; i < ring.length; i++) {
    for (var j = i + 2; j < ring.length; j++) {
      if (i == 0 && j == ring.length - 1) continue;
      if (_samePoint(xy, ring[i], ring[j])) return (i, j);
    }
  }
  return null;
}

// Whether loops [a] and [b], which share only the pinch point [pinch],
// neither cross nor nest.
bool _loopsApart(Float64List xy, List<int> a, List<int> b, int pinch) {
  bool atPinch(int v) => _samePoint(xy, v, pinch);
  for (var i = 0; i < a.length; i++) {
    final a0 = a[i], a1 = a[(i + 1) % a.length];
    for (var j = 0; j < b.length; j++) {
      final b0 = b[j], b1 = b[(j + 1) % b.length];
      // Edges meeting at the pinch touch there by construction.
      if ((atPinch(a0) || atPinch(a1)) && (atPinch(b0) || atPinch(b1))) {
        continue;
      }
      if (_segmentsIntersect(xy, a0, a1, b0, b1)) return false;
    }
  }
  bool inside(List<int> loop, int v) {
    final px = xy[v * 2], py = xy[v * 2 + 1];
    var crossings = false;
    for (var k = 0; k < loop.length; k++) {
      final p = loop[k] * 2, q = loop[(k + 1) % loop.length] * 2;
      final y0 = xy[p + 1], y1 = xy[q + 1];
      if ((y0 > py) == (y1 > py)) continue;
      final x = xy[p] + (py - y0) / (y1 - y0) * (xy[q] - xy[p]);
      if (px < x) crossings = !crossings;
    }
    return crossings;
  }

  final bOff = b.firstWhere((v) => !atPinch(v), orElse: () => -1);
  final aOff = a.firstWhere((v) => !atPinch(v), orElse: () => -1);
  if (bOff >= 0 && inside(a, bOff)) return false;
  if (aOff >= 0 && inside(b, aOff)) return false;
  return true;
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
  return _dropCollinear(xy, ring);
}

// [ring] with collinear vertices removed until none remain.
List<int> _dropCollinear(Float64List xy, List<int> ring) {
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

/// The rect a single contour traces, corners in either order with
/// collinear points merged, as DlPath::IsRect finds it, or null. Recovered
/// corners carry float noise, so edges count as axis-aligned within a
/// small tolerance. Flutter's display list draws such a path as a rect.
Rect2D? rectOfPolygons(List<Float64List> contours) {
  if (contours.length != 1) return null;
  final c = contours.single;
  if (c.length != 8) return null;
  bool near(double a, double b) =>
      (a - b).abs() <= 1e-4 * math.max(1.0, math.max(a.abs(), b.abs()));
  // Edge i runs from corner i to corner i + 1; edges alternate between
  // horizontal and vertical, starting with either.
  final firstHorizontal = near(c[1], c[3]);
  for (var i = 0; i < 4; i++) {
    final x0 = c[i * 2], y0 = c[i * 2 + 1];
    final x1 = c[(i * 2 + 2) % 8], y1 = c[(i * 2 + 3) % 8];
    final horizontal = firstHorizontal == i.isEven;
    if (horizontal
        ? !near(y0, y1) || near(x0, x1)
        : !near(x0, x1) || near(y0, y1)) {
      return null;
    }
  }
  return Rect2D.fromLTRB(
    math.min(math.min(c[0], c[2]), math.min(c[4], c[6])),
    math.min(math.min(c[1], c[3]), math.min(c[5], c[7])),
    math.max(math.max(c[0], c[2]), math.max(c[4], c[6])),
    math.max(math.max(c[1], c[3]), math.max(c[5], c[7])),
  );
}

/// The line a single two-point contour traces, which DlPath::IsLine finds,
/// or null. Flutter's display list draws such a path as a line.
(Vector2, Vector2)? lineOfPolygons(List<Float64List> contours) {
  if (contours.length != 1 || contours.single.length != 4) return null;
  final c = contours.single;
  return (Vector2(c[0], c[1]), Vector2(c[2], c[3]));
}
