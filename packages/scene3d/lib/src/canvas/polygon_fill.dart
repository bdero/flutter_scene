// The region a set of polygon rings fills under a fill rule, resolved into
// simple rings: every edge is split where it meets another, edges that
// cancel are dropped, an edge is kept only where the filled state differs on
// its two sides, and kept edges are traced into rings with the filled side
// on their left.

import 'dart:math' as math;
import 'dart:typed_data';

import 'earcut.dart' show triangulatePolygonWithHoles;
import 'polygons.dart' show triangulateSimplePolygon;

/// A polygon with holes: an outer ring and the rings cut out of it, as
/// (x, y) pairs. In a y-up frame the outer ring runs counterclockwise and
/// holes clockwise.
typedef RingPolygon = ({Float64List outer, List<Float64List> holes});

/// The boundary of the region [rings] fill under the nonzero rule, or the
/// even-odd rule with [evenOdd], as simple rings that neither cross nor
/// overlap, grouped into polygons with holes.
///
/// Rings may cross themselves and each other, overlap, touch and wind
/// either way. Points closer than [epsilon] (by default a millionth of the
/// rings' extent) merge. Crossings are found by a sweep along x, so costs
/// grow with the edges whose x ranges overlap.
List<RingPolygon> resolveFill(
  List<Float64List> rings, {
  bool evenOdd = false,
  double? epsilon,
}) {
  final graph = _Graph(rings, epsilon);
  if (graph.isEmpty) return const [];
  graph.split();
  final traced = graph.trace(evenOdd);
  return groupRings(traced);
}

/// [rings] that neither cross nor overlap, grouped into polygons: each
/// counterclockwise ring (positive area, y up) is an outer, and each
/// clockwise ring a hole of the smallest outer containing it.
List<RingPolygon> groupRings(List<Float64List> rings) {
  final areas = [for (final r in rings) signedRingArea(r)];
  final outers = <int>[];
  for (var i = 0; i < rings.length; i++) {
    if (areas[i] > 0) outers.add(i);
  }
  final holes = {for (final i in outers) i: <Float64List>[]};
  for (var i = 0; i < rings.length; i++) {
    if (areas[i] >= 0) continue;
    final (x, y) = _pointInside(rings[i], areas[i]);
    int? owner;
    for (final o in outers) {
      if (owner != null && areas[o] >= areas[owner]) continue;
      if (_windingAt(rings[o], x, y) != 0) owner = o;
    }
    if (owner != null) holes[owner]!.add(rings[i]);
  }
  return [for (final o in outers) (outer: rings[o], holes: holes[o]!)];
}

/// The signed area of [ring], positive when it runs counterclockwise with
/// y up.
double signedRingArea(Float64List ring) {
  var sum = 0.0;
  final n = ring.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    sum += ring[j * 2] * ring[i * 2 + 1] - ring[i * 2] * ring[j * 2 + 1];
  }
  return sum / 2;
}

// A point just inside [ring], beside the middle of its longest edge.
(double, double) _pointInside(Float64List ring, double area) {
  final n = ring.length ~/ 2;
  var best = 0;
  var bestLength = -1.0;
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    final dx = ring[j * 2] - ring[i * 2],
        dy = ring[j * 2 + 1] - ring[i * 2 + 1];
    final length = dx * dx + dy * dy;
    if (length > bestLength) {
      bestLength = length;
      best = i;
    }
  }
  final j = (best + 1) % n;
  final dx = ring[j * 2] - ring[best * 2];
  final dy = ring[j * 2 + 1] - ring[best * 2 + 1];
  final sign = area > 0 ? 1.0 : -1.0;
  const nudge = 1e-4;
  return (
    (ring[best * 2] + ring[j * 2]) / 2 - dy * nudge * sign,
    (ring[best * 2 + 1] + ring[j * 2 + 1]) / 2 + dx * nudge * sign,
  );
}

// The nonzero winding number of [ring] at (x, y).
int _windingAt(Float64List ring, double x, double y) {
  final n = ring.length ~/ 2;
  var winding = 0;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    final x0 = ring[j * 2], y0 = ring[j * 2 + 1];
    final x1 = ring[i * 2], y1 = ring[i * 2 + 1];
    if (y0 <= y) {
      if (y1 > y && (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0) > 0) winding++;
    } else if (y1 <= y && (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0) < 0) {
      winding--;
    }
  }
  return winding;
}

final class _Graph {
  _Graph(List<Float64List> rings, double? epsilon) {
    var minX = double.infinity, minY = double.infinity;
    var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
    for (final r in rings) {
      for (var k = 0; k < r.length; k += 2) {
        minX = math.min(minX, r[k]);
        maxX = math.max(maxX, r[k]);
        minY = math.min(minY, r[k + 1]);
        maxY = math.max(maxY, r[k + 1]);
      }
    }
    final extent = math.max(maxX - minX, maxY - minY);
    eps = epsilon ?? (extent.isFinite && extent > 0 ? extent * 1e-6 : 1e-9);
    for (final r in rings) {
      final n = r.length ~/ 2;
      if (n < 3) continue;
      for (var i = 0; i < n; i++) {
        final j = (i + 1) % n;
        final a = _vertex(r[i * 2], r[i * 2 + 1]);
        final b = _vertex(r[j * 2], r[j * 2 + 1]);
        if (a != b) _segments.add(_Segment(a, b));
      }
    }
  }

  late final double eps;
  final List<double> _x = [];
  final List<double> _y = [];
  final Map<(int, int), List<int>> _grid = {};
  final List<_Segment> _segments = [];

  bool get isEmpty => _segments.isEmpty;

  // The index of the vertex within eps of (x, y), added when none is.
  int _vertex(double x, double y) {
    final cx = (x / eps).floor(), cy = (y / eps).floor();
    for (var gx = cx - 1; gx <= cx + 1; gx++) {
      for (var gy = cy - 1; gy <= cy + 1; gy++) {
        final cell = _grid[(gx, gy)];
        if (cell == null) continue;
        for (final v in cell) {
          if ((_x[v] - x).abs() <= eps && (_y[v] - y).abs() <= eps) return v;
        }
      }
    }
    _x.add(x);
    _y.add(y);
    final v = _x.length - 1;
    _grid.putIfAbsent((cx, cy), () => []).add(v);
    return v;
  }

  // Splits every segment at the points where others cross or touch it,
  // including the ends of collinear overlaps.
  void split() {
    final n = _segments.length;
    final cuts = List.generate(n, (_) => <(double, int)>[]);
    // Sweep along x: a segment meets only those still active, whose x
    // range reaches its start.
    double minX(int i) => math.min(_x[_segments[i].a], _x[_segments[i].b]);
    double maxX(int i) => math.max(_x[_segments[i].a], _x[_segments[i].b]);
    // Ties sweep in input order, so a ring splits the same whatever is
    // swept beside it.
    final order = List.generate(n, (i) => i)
      ..sort((p, q) {
        final byX = minX(p).compareTo(minX(q));
        return byX != 0 ? byX : p.compareTo(q);
      });
    final active = <int>[];
    for (final i in order) {
      final s = _segments[i];
      final ax = _x[s.a], ay = _y[s.a], bx = _x[s.b], by = _y[s.b];
      final sMinX = math.min(ax, bx) - eps;
      final sMinY = math.min(ay, by) - eps, sMaxY = math.max(ay, by) + eps;
      active.removeWhere((j) => maxX(j) < sMinX);
      for (final j in active) {
        final t = _segments[j];
        final cx = _x[t.a], cy = _y[t.a], dx = _x[t.b], dy = _y[t.b];
        if (math.max(cy, dy) < sMinY || math.min(cy, dy) > sMaxY) continue;
        _intersect(i, j, ax, ay, bx, by, cx, cy, dx, dy, cuts);
      }
      active.add(i);
    }
    final pieces = <_Segment>[];
    for (var i = 0; i < _segments.length; i++) {
      final s = _segments[i];
      final c = cuts[i]..sort((p, q) => p.$1.compareTo(q.$1));
      var from = s.a;
      for (final (_, v) in c) {
        if (v == from || v == s.b) continue;
        pieces.add(_Segment(from, v));
        from = v;
      }
      if (from != s.b) pieces.add(_Segment(from, s.b));
    }
    _segments
      ..clear()
      ..addAll(pieces);
  }

  void _intersect(
    int i,
    int j,
    double ax,
    double ay,
    double bx,
    double by,
    double cx,
    double cy,
    double dx,
    double dy,
    List<List<(double, int)>> cuts,
  ) {
    final rx = bx - ax, ry = by - ay, sx = dx - cx, sy = dy - cy;
    final denom = rx * sy - ry * sx;
    final rLength = math.sqrt(rx * rx + ry * ry);
    final sLength = math.sqrt(sx * sx + sy * sy);
    // Distance of each end from the other line, to tell collinear pairs.
    double distance(
      double px,
      double py,
      double ox,
      double oy,
      double ux,
      double uy,
      double length,
    ) => ((px - ox) * uy - (py - oy) * ux).abs() / length;
    final collinear =
        distance(cx, cy, ax, ay, rx, ry, rLength) <= eps &&
        distance(dx, dy, ax, ay, rx, ry, rLength) <= eps;
    if (collinear) {
      // Each segment splits at the other's ends that lie inside it.
      void project(
        int seg,
        double ox,
        double oy,
        double ux,
        double uy,
        double length,
        double px,
        double py,
      ) {
        final t = ((px - ox) * ux + (py - oy) * uy) / (length * length);
        if (t * length > eps && (1 - t) * length > eps) {
          cuts[seg].add((t, _vertex(px, py)));
        }
      }

      project(i, ax, ay, rx, ry, rLength, cx, cy);
      project(i, ax, ay, rx, ry, rLength, dx, dy);
      project(j, cx, cy, sx, sy, sLength, ax, ay);
      project(j, cx, cy, sx, sy, sLength, bx, by);
      return;
    }
    if (denom == 0) return;
    final t = ((cx - ax) * sy - (cy - ay) * sx) / denom;
    final u = ((cx - ax) * ry - (cy - ay) * rx) / denom;
    final tEps = eps / rLength, uEps = eps / sLength;
    if (t < -tEps || t > 1 + tEps || u < -uEps || u > 1 + uEps) return;
    final v = _vertex(ax + rx * t, ay + ry * t);
    if (t * rLength > eps && (1 - t) * rLength > eps) cuts[i].add((t, v));
    if (u * sLength > eps && (1 - u) * sLength > eps) cuts[j].add((u, v));
  }

  // The kept edges traced into rings, the filled side on their left.
  List<Float64List> trace(bool evenOdd) {
    // Net multiplicity per undirected edge, counted from a to b.
    final net = <(int, int), int>{};
    for (final s in _segments) {
      if (s.a == s.b) continue;
      final key = s.a < s.b ? (s.a, s.b) : (s.b, s.a);
      net[key] = (net[key] ?? 0) + (s.a < s.b ? 1 : -1);
    }
    bool filled(int w) => evenOdd ? w.isOdd : w != 0;
    final out = <int, List<int>>{};
    for (final entry in net.entries) {
      final w = entry.value;
      if (w == 0) continue;
      final (a, b) = entry.key;
      // The winding just left of a to b, measured at its middle.
      final ax = _x[a], ay = _y[a], bx = _x[b], by = _y[b];
      final length = math.sqrt((bx - ax) * (bx - ax) + (by - ay) * (by - ay));
      final offset = math.min(eps, length * 1e-3) / length;
      final px = (ax + bx) / 2 - (by - ay) * offset;
      final py = (ay + by) / 2 + (bx - ax) * offset;
      final left = _winding(px, py);
      final right = left - w;
      final leftFilled = filled(left), rightFilled = filled(right);
      if (leftFilled == rightFilled) continue;
      if (leftFilled) {
        out.putIfAbsent(a, () => []).add(b);
      } else {
        out.putIfAbsent(b, () => []).add(a);
      }
    }

    final rings = <Float64List>[];
    while (out.isNotEmpty) {
      final start = out.keys.first;
      final ring = <int>[start];
      var previous = start;
      var current = out[start]!.removeLast();
      if (out[start]!.isEmpty) out.remove(start);
      var guard = 0;
      while (current != start && guard++ < 1 << 20) {
        ring.add(current);
        final choices = out[current];
        if (choices == null || choices.isEmpty) break;
        // Turn as far right as the region allows: the first outgoing edge
        // clockwise from the way back keeps the filled side on the left.
        final back = math.atan2(
          _y[previous] - _y[current],
          _x[previous] - _x[current],
        );
        var bestIndex = 0;
        var bestTurn = double.infinity;
        for (var k = 0; k < choices.length; k++) {
          final c = choices[k];
          final angle = math.atan2(_y[c] - _y[current], _x[c] - _x[current]);
          var turn = back - angle;
          while (turn <= 0) {
            turn += 2 * math.pi;
          }
          while (turn > 2 * math.pi) {
            turn -= 2 * math.pi;
          }
          if (turn < bestTurn) {
            bestTurn = turn;
            bestIndex = k;
          }
        }
        final next = choices.removeAt(bestIndex);
        if (choices.isEmpty) out.remove(current);
        previous = current;
        current = next;
      }
      if (current != start || ring.length < 3) continue;
      final xy = Float64List(ring.length * 2);
      for (var k = 0; k < ring.length; k++) {
        xy[k * 2] = _x[ring[k]];
        xy[k * 2 + 1] = _y[ring[k]];
      }
      rings.add(xy);
    }
    return rings;
  }

  // The nonzero winding of every segment at (x, y).
  // Segments by the horizontal bands their y ranges reach, so a winding
  // query tests only those that can cross its y.
  List<List<_Segment>>? _bands;
  double _bandTop = 0, _bandScale = 0;

  List<_Segment> _segmentsAt(double y) {
    var bands = _bands;
    if (bands == null) {
      var top = double.infinity, bottom = double.negativeInfinity;
      for (final s in _segments) {
        top = math.min(top, math.min(_y[s.a], _y[s.b]));
        bottom = math.max(bottom, math.max(_y[s.a], _y[s.b]));
      }
      final count = math.max(1, math.sqrt(_segments.length).ceil());
      bands = _bands = List.generate(count, (_) => <_Segment>[]);
      _bandTop = top;
      _bandScale = bottom > top ? count / (bottom - top) : 0;
      int band(double v) =>
          ((v - _bandTop) * _bandScale).floor().clamp(0, count - 1);
      for (final s in _segments) {
        final a = band(math.min(_y[s.a], _y[s.b]));
        final b = band(math.max(_y[s.a], _y[s.b]));
        for (var i = a; i <= b; i++) {
          bands[i].add(s);
        }
      }
    }
    final i = ((y - _bandTop) * _bandScale).floor();
    return i < 0 || i >= bands.length ? const [] : bands[i];
  }

  int _winding(double x, double y) {
    var winding = 0;
    for (final s in _segmentsAt(y)) {
      final x0 = _x[s.a], y0 = _y[s.a], x1 = _x[s.b], y1 = _y[s.b];
      if (y0 <= y) {
        if (y1 > y && (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0) > 0) {
          winding++;
        }
      } else if (y1 <= y && (x1 - x0) * (y - y0) - (x - x0) * (y1 - y0) < 0) {
        winding--;
      }
    }
    return winding;
  }
}

final class _Segment {
  _Segment(this.a, this.b);
  final int a, b;
}

/// The triangles filling [polygons] (flattened contours, as (x, y) pairs)
/// under the even-odd rule when [evenOdd], else non-zero: as they are when
/// their bounds do not overlap, else resolved into rings with holes first.
/// Each triangle list indexes the vertex list beside it, and [rings] gives
/// where each vertex list's rings start; resolved rings keep the filled side
/// on their left (y up), as [resolved] says. Null when the fill cannot be
/// triangulated, or would resolve more than [maxResolvedVertices].
({
  List<Float64List> vertices,
  List<Int32List> triangles,
  List<List<int>> rings,
  bool resolved,
})?
fillTriangles(
  List<Float64List> polygons, {
  required bool evenOdd,
  int maxResolvedVertices = 8192,
}) {
  if (_boundsDisjoint(polygons)) {
    final triangles = <Int32List>[];
    for (final polygon in polygons) {
      final t = triangulateSimplePolygon(polygon);
      if (t == null) break;
      triangles.add(t);
    }
    if (triangles.length == polygons.length) {
      return (
        vertices: polygons,
        triangles: triangles,
        rings: [
          for (final _ in polygons) const [0],
        ],
        resolved: false,
      );
    }
  }
  var count = 0;
  for (final polygon in polygons) {
    count += polygon.length ~/ 2;
  }
  if (count > maxResolvedVertices) return null;
  final rings = <Float64List>[];
  final triangles = <Int32List>[];
  final starts = <List<int>>[];
  for (final p in resolveFill(polygons, evenOdd: evenOdd)) {
    final xy = Float64List(
      p.outer.length + p.holes.fold(0, (n, h) => n + h.length),
    )..setAll(0, p.outer);
    final holes = <int>[];
    var o = p.outer.length;
    for (final hole in p.holes) {
      holes.add(o ~/ 2);
      xy.setAll(o, hole);
      o += hole.length;
    }
    rings.add(xy);
    starts.add([0, ...holes]);
    triangles.add(triangulatePolygonWithHoles(xy, holes));
  }
  return (vertices: rings, triangles: triangles, rings: starts, resolved: true);
}

// Whether the polygons' bounding boxes are pairwise disjoint, so their fills
// cannot overlap whatever the fill type.
// TODO(scene-canvas-paths): test the polygons themselves, since contours
// whose boxes overlap need not overlap and resolving them costs more.
bool _boundsDisjoint(List<Float64List> polygons) {
  if (polygons.length < 2) return true;
  final boxes = [
    for (final c in polygons)
      () {
        var l = double.infinity, t = double.infinity;
        var r = double.negativeInfinity, b = double.negativeInfinity;
        for (var i = 0; i + 1 < c.length; i += 2) {
          l = math.min(l, c[i]);
          r = math.max(r, c[i]);
          t = math.min(t, c[i + 1]);
          b = math.max(b, c[i + 1]);
        }
        return (l, t, r, b);
      }(),
  ];
  for (var i = 0; i < boxes.length; i++) {
    for (var j = i + 1; j < boxes.length; j++) {
      final (l1, t1, r1, b1) = boxes[i];
      final (l2, t2, r2, b2) = boxes[j];
      if (l1 < r2 && l2 < r1 && t1 < b2 && t2 < b1) return false;
    }
  }
  return true;
}
