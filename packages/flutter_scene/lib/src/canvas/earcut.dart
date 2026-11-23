// Triangulation of polygons with holes, ported from the triangulator credited
// in THIRD_PARTY_NOTICES.md (Polygon triangulation). Holes are joined to their
// outer ring by
// bridges to a visible vertex, which leaves one weakly simple ring, then
// ears are clipped. Where clipping stalls on a ring that is not quite
// simple, it filters degenerate points, cures local self-intersections, and
// finally splits the ring along a valid diagonal.

import 'dart:typed_data';

final class _Node {
  _Node(this.i, this.x, this.y);

  /// The vertex index in the input.
  final int i;
  final double x, y;
  late _Node prev;
  late _Node next;
  bool steiner = false;
}

/// Triangulates the polygon whose rings are the (x, y) pairs in [xy]: the
/// outer ring first, then each hole starting at the vertex index in
/// [holeStarts]. Rings close implicitly and may wind either way.
///
/// Returns the triangles as index triples into the vertices, each wound
/// counterclockwise in a y-up frame (clockwise on a y-down screen). Rings
/// should not cross each other; holes may touch the outer ring.
// TODO(text-earcut-zorder): order ear tests by a z-order curve above about
// 80 vertices, which keeps large polygons near linear.
Int32List triangulatePolygonWithHoles(
  Float64List xy, [
  List<int> holeStarts = const [],
]) {
  final vertexCount = xy.length ~/ 2;
  final outerEnd = holeStarts.isEmpty ? vertexCount : holeStarts.first;
  var outer = _linkedList(xy, 0, outerEnd, clockwise: true);
  final out = <int>[];
  if (outer == null || identical(outer.next, outer.prev)) {
    return Int32List(0);
  }
  if (holeStarts.isNotEmpty) outer = _eliminateHoles(xy, holeStarts, outer);
  // Ears are clipped only where _area is negative, which is counterclockwise
  // with y up.
  _earcut(outer, out, 0);
  return Int32List.fromList(out);
}

// A circular list of the ring [start, end), wound clockwise when
// [clockwise] in this file's frame (y up, so the sign of _area flips).
_Node? _linkedList(
  Float64List xy,
  int start,
  int end, {
  required bool clockwise,
}) {
  _Node? last;
  if (clockwise == (_signedArea(xy, start, end) > 0)) {
    for (var i = start; i < end; i++) {
      last = _insert(i, xy[i * 2], xy[i * 2 + 1], last);
    }
  } else {
    for (var i = end - 1; i >= start; i--) {
      last = _insert(i, xy[i * 2], xy[i * 2 + 1], last);
    }
  }
  if (last != null && _equals(last, last.next)) {
    _remove(last);
    last = last.next;
  }
  return last;
}

// Removes duplicate and collinear points between [start] and [end].
_Node _filterPoints(_Node start, [_Node? end]) {
  end ??= start;
  var p = start;
  bool again;
  do {
    again = false;
    if (!p.steiner && (_equals(p, p.next) || _area(p.prev, p, p.next) == 0)) {
      _remove(p);
      p = end = p.prev;
      if (identical(p, p.next)) break;
      again = true;
    } else {
      p = p.next;
    }
  } while (again || !identical(p, end));
  return end!;
}

void _earcut(_Node? ear, List<int> out, int pass) {
  if (ear == null) return;
  var current = ear;
  var stop = ear;
  while (!identical(current.prev, current.next)) {
    final prev = current.prev, next = current.next;
    if (_isEar(current)) {
      out
        ..add(prev.i)
        ..add(current.i)
        ..add(next.i);
      _remove(current);
      current = next.next;
      stop = next.next;
      continue;
    }
    current = next;
    if (identical(current, stop)) {
      // Clipping stalled: filter, then cure, then split.
      if (pass == 0) {
        _earcut(_filterPoints(current), out, 1);
      } else if (pass == 1) {
        _earcut(_cureLocalIntersections(_filterPoints(current), out), out, 2);
      } else {
        _splitEarcut(current, out);
      }
      break;
    }
  }
}

bool _isEar(_Node ear) {
  final a = ear.prev, b = ear, c = ear.next;
  if (_area(a, b, c) >= 0) return false;
  var p = ear.next.next;
  while (!identical(p, ear.prev)) {
    if (_pointInTriangle(a.x, a.y, b.x, b.y, c.x, c.y, p.x, p.y) &&
        _area(p.prev, p, p.next) >= 0) {
      return false;
    }
    p = p.next;
  }
  return true;
}

_Node _cureLocalIntersections(_Node start, List<int> out) {
  var p = start;
  var first = start;
  do {
    final a = p.prev, b = p.next.next;
    if (!_equals(a, b) &&
        _intersects(a, p, p.next, b) &&
        _locallyInside(a, b) &&
        _locallyInside(b, a)) {
      out
        ..add(a.i)
        ..add(p.i)
        ..add(b.i);
      _remove(p);
      _remove(p.next);
      p = first = b;
    }
    p = p.next;
  } while (!identical(p, first));
  return _filterPoints(p);
}

void _splitEarcut(_Node start, List<int> out) {
  var a = start;
  do {
    var b = a.next.next;
    while (!identical(b, a.prev)) {
      if (a.i != b.i && _isValidDiagonal(a, b)) {
        var c = _splitPolygon(a, b);
        a = _filterPoints(a, a.next);
        c = _filterPoints(c, c.next);
        _earcut(a, out, 0);
        _earcut(c, out, 0);
        return;
      }
      b = b.next;
    }
    a = a.next;
  } while (!identical(a, start));
}

_Node _eliminateHoles(Float64List xy, List<int> holeStarts, _Node outer) {
  final vertexCount = xy.length ~/ 2;
  final queue = <_Node>[];
  for (var k = 0; k < holeStarts.length; k++) {
    final start = holeStarts[k];
    final end = k + 1 < holeStarts.length ? holeStarts[k + 1] : vertexCount;
    final list = _linkedList(xy, start, end, clockwise: false);
    if (list == null) continue;
    if (identical(list, list.next)) list.steiner = true;
    queue.add(_leftmost(list));
  }
  queue.sort((a, b) => a.x.compareTo(b.x));
  var result = outer;
  for (final hole in queue) {
    result = _eliminateHole(hole, result);
  }
  return result;
}

_Node _eliminateHole(_Node hole, _Node outer) {
  final bridge = _findHoleBridge(hole, outer);
  if (bridge == null) return outer;
  final reverse = _splitPolygon(bridge, hole);
  _filterPoints(reverse, reverse.next);
  return _filterPoints(bridge, bridge.next);
}

// The outer vertex the hole's leftmost point can be joined to: the nearer
// end of the first edge a ray to the left hits, or a reflex vertex inside
// the triangle that ray forms, at the least angle to it.
_Node? _findHoleBridge(_Node hole, _Node outer) {
  var p = outer;
  final hx = hole.x, hy = hole.y;
  var qx = double.negativeInfinity;
  _Node? m;
  do {
    if (hy <= p.y && hy >= p.next.y && p.next.y != p.y) {
      final x = p.x + (hy - p.y) * (p.next.x - p.x) / (p.next.y - p.y);
      if (x <= hx && x > qx) {
        qx = x;
        m = p.x < p.next.x ? p : p.next;
        if (x == hx) return m;
      }
    }
    p = p.next;
  } while (!identical(p, outer));
  if (m == null) return null;

  final stop = m;
  final mx = m.x, my = m.y;
  var tanMin = double.infinity;
  p = m;
  do {
    if (hx >= p.x &&
        p.x >= mx &&
        hx != p.x &&
        _pointInTriangle(
          hy < my ? hx : qx,
          hy,
          mx,
          my,
          hy < my ? qx : hx,
          hy,
          p.x,
          p.y,
        )) {
      final tan = (hy - p.y).abs() / (hx - p.x);
      if (_locallyInside(p, hole) &&
          (tan < tanMin ||
              (tan == tanMin &&
                  (p.x > m!.x ||
                      (p.x == m.x && _sectorContainsSector(m, p)))))) {
        m = p;
        tanMin = tan;
      }
    }
    p = p.next;
  } while (!identical(p, stop));
  return m;
}

bool _sectorContainsSector(_Node m, _Node p) =>
    _area(m.prev, m, p.prev) < 0 && _area(p.next, m, m.next) < 0;

_Node _leftmost(_Node start) {
  var p = start, leftmost = start;
  do {
    if (p.x < leftmost.x || (p.x == leftmost.x && p.y < leftmost.y)) {
      leftmost = p;
    }
    p = p.next;
  } while (!identical(p, start));
  return leftmost;
}

bool _pointInTriangle(
  double ax,
  double ay,
  double bx,
  double by,
  double cx,
  double cy,
  double px,
  double py,
) =>
    (cx - px) * (ay - py) >= (ax - px) * (cy - py) &&
    (ax - px) * (by - py) >= (bx - px) * (ay - py) &&
    (bx - px) * (cy - py) >= (cx - px) * (by - py);

bool _isValidDiagonal(_Node a, _Node b) =>
    a.next.i != b.i &&
    a.prev.i != b.i &&
    !_intersectsPolygon(a, b) &&
    ((_locallyInside(a, b) &&
            _locallyInside(b, a) &&
            _middleInside(a, b) &&
            (_area(a.prev, a, b.prev) != 0 || _area(a, b.prev, b) != 0)) ||
        (_equals(a, b) &&
            _area(a.prev, a, a.next) > 0 &&
            _area(b.prev, b, b.next) > 0));

double _area(_Node p, _Node q, _Node r) =>
    (q.y - p.y) * (r.x - q.x) - (q.x - p.x) * (r.y - q.y);

bool _equals(_Node a, _Node b) => a.x == b.x && a.y == b.y;

int _sign(double v) => v > 0 ? 1 : (v < 0 ? -1 : 0);

bool _intersects(_Node p1, _Node q1, _Node p2, _Node q2) {
  final o1 = _sign(_area(p1, q1, p2));
  final o2 = _sign(_area(p1, q1, q2));
  final o3 = _sign(_area(p2, q2, p1));
  final o4 = _sign(_area(p2, q2, q1));
  if (o1 != o2 && o3 != o4) return true;
  if (o1 == 0 && _onSegment(p1, p2, q1)) return true;
  if (o2 == 0 && _onSegment(p1, q2, q1)) return true;
  if (o3 == 0 && _onSegment(p2, p1, q2)) return true;
  if (o4 == 0 && _onSegment(p2, q1, q2)) return true;
  return false;
}

bool _onSegment(_Node p, _Node q, _Node r) =>
    q.x <= (p.x > r.x ? p.x : r.x) &&
    q.x >= (p.x < r.x ? p.x : r.x) &&
    q.y <= (p.y > r.y ? p.y : r.y) &&
    q.y >= (p.y < r.y ? p.y : r.y);

bool _intersectsPolygon(_Node a, _Node b) {
  var p = a;
  do {
    if (p.i != a.i &&
        p.next.i != a.i &&
        p.i != b.i &&
        p.next.i != b.i &&
        _intersects(p, p.next, a, b)) {
      return true;
    }
    p = p.next;
  } while (!identical(p, a));
  return false;
}

bool _locallyInside(_Node a, _Node b) => _area(a.prev, a, a.next) < 0
    ? _area(a, b, a.next) >= 0 && _area(a, a.prev, b) >= 0
    : _area(a, b, a.prev) < 0 || _area(a, a.next, b) < 0;

bool _middleInside(_Node a, _Node b) {
  var p = a;
  var inside = false;
  final px = (a.x + b.x) / 2, py = (a.y + b.y) / 2;
  do {
    if ((p.y > py) != (p.next.y > py) &&
        p.next.y != p.y &&
        px < (p.next.x - p.x) * (py - p.y) / (p.next.y - p.y) + p.x) {
      inside = !inside;
    }
    p = p.next;
  } while (!identical(p, a));
  return inside;
}

// Joins a and b with a diagonal, splitting the ring in two; returns the
// copy of b that starts the second ring.
_Node _splitPolygon(_Node a, _Node b) {
  final a2 = _Node(a.i, a.x, a.y), b2 = _Node(b.i, b.x, b.y);
  final an = a.next, bp = b.prev;
  a.next = b;
  b.prev = a;
  a2.next = an;
  an.prev = a2;
  b2.next = a2;
  a2.prev = b2;
  bp.next = b2;
  b2.prev = bp;
  return b2;
}

_Node _insert(int i, double x, double y, _Node? last) {
  final p = _Node(i, x, y);
  if (last == null) {
    p
      ..prev = p
      ..next = p;
  } else {
    p
      ..next = last.next
      ..prev = last;
    last.next.prev = p;
    last.next = p;
  }
  return p;
}

void _remove(_Node p) {
  p.next.prev = p.prev;
  p.prev.next = p.next;
}

double _signedArea(Float64List xy, int start, int end) {
  var sum = 0.0;
  var j = end - 1;
  for (var i = start; i < end; i++) {
    sum += (xy[j * 2] - xy[i * 2]) * (xy[i * 2 + 1] + xy[j * 2 + 1]);
    j = i;
  }
  return sum;
}
