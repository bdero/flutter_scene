import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/canvas_path.dart';
import 'package:scene_3d/src/canvas/path_contours.dart';

// Five point Gauss-Legendre nodes and weights on [-1, 1].
const double _node1 = 0.5384693101056831, _node2 = 0.9061798459386640;
const double _weight0 = 0.5688888888888889;
const double _weight1 = 0.4786286704993665, _weight2 = 0.2369268850561891;

// The error allowed in a piece of a curve, as a fraction of the length of the
// curve's control polygon.
const double _tolerance = 1e-7;

// Halvings of a curve at most, which only a cusp reaches.
const int _maxDepth = 14;

// Distances this fraction of the whole apart are the same place.
const double _near = 1e-9;

/// The arc length of a path's segments, and the pieces between distances
/// along them.
///
/// Each curve divides into spans whose length quadrature finds to a fixed
/// fraction of the curve's size, so accuracy does not depend on the units.
/// Buffers are kept from one [update] to the next.
final class PathMeasure {
  /// The version of the path last measured.
  int version = -1;

  int contourCount = 0;
  // Per contour, and one past the last, the first segment, the first span
  // and the distance it starts at.
  Int32List _contourSegment = Int32List(2);
  Int32List _contourSpan = Int32List(2);
  Float64List _contourStart = Float64List(2);
  // Per contour, whether it closes, and by a line of its own.
  Uint8List _closed = Uint8List(1);
  Uint8List _closingLine = Uint8List(1);

  // Per segment, its verb, up to four points and a conic's weight.
  int _segments = 0;
  Uint8List _verbs = Uint8List(4);
  Float64List _points = Float64List(32);
  Float64List _weights = Float64List(4);

  // Per span, its segment, the parameters it runs between and the distance
  // it ends at.
  int _spans = 0;
  Int32List _spanSegment = Int32List(8);
  Float64List _spanFrom = Float64List(8);
  Float64List _spanTo = Float64List(8);
  Float64List _spanEnd = Float64List(8);

  double _distance = 0;

  // The results of [_point] and [_derivative].
  double x = 0, y = 0;
  double _dx = 0, _dy = 0;

  double get length => _distance;

  double startOf(int contour) => _contourStart[contour];
  double endOf(int contour) => _contourStart[contour + 1];

  /// Measures [contours].
  void update(List<PathContour> contours, int version) {
    this.version = version;
    contourCount = contours.length;
    if (_closed.length < contourCount) {
      final size = contourCount * 2;
      _contourSegment = Int32List(size + 1);
      _contourSpan = Int32List(size + 1);
      _contourStart = Float64List(size + 1);
      _closed = Uint8List(size);
      _closingLine = Uint8List(size);
    }
    _segments = _spans = 0;
    _distance = 0;
    for (var c = 0; c < contourCount; c++) {
      _contourSegment[c] = _segments;
      _contourSpan[c] = _spans;
      _contourStart[c] = _distance;
      _addContour(contours[c], c);
    }
    _contourSegment[contourCount] = _segments;
    _contourSpan[contourCount] = _spans;
    _contourStart[contourCount] = _distance;
  }

  void _addContour(PathContour contour, int index) {
    final p = contour.points;
    var at = 0;
    var conic = 0;
    for (final verb in contour.verbs) {
      final values = verbPoints(verb) * 2 + 2;
      final o = _newSegment(
        verb,
        verb == PathVerb.conic ? contour.weights[conic++] : 1,
      );
      for (var i = 0; i < values; i++) {
        _points[o + i] = p[at + i];
      }
      at += values - 2;
      _measureSegment(_segments - 1);
    }
    final closes = contour.closed && (p[at] != p[0] || p[at + 1] != p[1]);
    _closed[index] = contour.closed ? 1 : 0;
    _closingLine[index] = closes ? 1 : 0;
    if (!closes) return;
    final o = _newSegment(PathVerb.line, 1);
    _points[o] = p[at];
    _points[o + 1] = p[at + 1];
    _points[o + 2] = p[0];
    _points[o + 3] = p[1];
    _measureSegment(_segments - 1);
  }

  // Adds a segment and returns where its points go.
  int _newSegment(PathVerb verb, double weight) {
    if (_segments == _verbs.length) {
      final size = _segments * 2;
      _verbs = Uint8List(size)..setAll(0, _verbs);
      _points = Float64List(size * 8)..setAll(0, _points);
      _weights = Float64List(size)..setAll(0, _weights);
    }
    _verbs[_segments] = verb.index;
    _weights[_segments] = weight;
    return _segments++ * 8;
  }

  void _measureSegment(int segment) {
    final p = _points;
    final o = segment * 8;
    var polygon = 0.0;
    final count = verbPoints(PathVerb.values[_verbs[segment]]);
    for (var i = o; i < o + count * 2; i += 2) {
      polygon += _hypot(p[i + 2] - p[i], p[i + 3] - p[i + 1]);
    }
    if (count == 1 || polygon == 0) {
      _addSpan(segment, 0, 1, polygon);
      return;
    }
    _divide(segment, 0, 1, _arc(segment, 0, 1), polygon * _tolerance, 0);
  }

  // Adds spans over [from, to], halving until each turns little and the halves'
  // lengths add up to the whole's. The sum alone can agree by chance where a
  // curve all but folds back on itself.
  void _divide(
    int segment,
    double from,
    double to,
    double whole,
    double tolerance,
    int depth,
  ) {
    final middle = (from + to) / 2;
    final left = _arc(segment, from, middle);
    final right = _arc(segment, middle, to);
    // A length that is not a number stops too.
    if (depth == _maxDepth ||
        !((left + right - whole).abs() > tolerance ||
            _turns(segment, from, to))) {
      _addSpan(segment, from, to, left + right);
      return;
    }
    _divide(segment, from, middle, left, tolerance, depth + 1);
    _divide(segment, middle, to, right, tolerance, depth + 1);
  }

  // Whether the direction at [to] is over 60 degrees from the one at [from].
  bool _turns(int segment, double from, double to) {
    _derivative(segment, from);
    final x0 = _dx, y0 = _dy;
    _derivative(segment, to);
    return _dx * x0 + _dy * y0 < 0.5 * _hypot(x0, y0) * _hypot(_dx, _dy);
  }

  void _addSpan(int segment, double from, double to, double length) {
    if (_spans == _spanEnd.length) {
      final size = _spans * 2;
      _spanSegment = Int32List(size)..setAll(0, _spanSegment);
      _spanFrom = Float64List(size)..setAll(0, _spanFrom);
      _spanTo = Float64List(size)..setAll(0, _spanTo);
      _spanEnd = Float64List(size)..setAll(0, _spanEnd);
    }
    _spanSegment[_spans] = segment;
    _spanFrom[_spans] = from;
    _spanTo[_spans] = to;
    _spanEnd[_spans++] = _distance += length;
  }

  static double _hypot(double x, double y) => math.sqrt(x * x + y * y);

  double _speed(int segment, double t) {
    _derivative(segment, t);
    return _hypot(_dx, _dy);
  }

  // The length of [segment] between two parameters.
  double _arc(int segment, double from, double to) {
    final half = (to - from) / 2, middle = (from + to) / 2;
    return half *
        (_weight0 * _speed(segment, middle) +
            _weight1 *
                (_speed(segment, middle - half * _node1) +
                    _speed(segment, middle + half * _node1)) +
            _weight2 *
                (_speed(segment, middle - half * _node2) +
                    _speed(segment, middle + half * _node2)));
  }

  // The point at [t] on [segment], into [x] and [y].
  void _point(int segment, double t) {
    final p = _points;
    final o = segment * 8;
    final u = 1 - t;
    switch (PathVerb.values[_verbs[segment]]) {
      case PathVerb.line:
        x = p[o] * u + p[o + 2] * t;
        y = p[o + 1] * u + p[o + 3] * t;
      case PathVerb.quad:
        final b0 = u * u, b1 = 2 * u * t, b2 = t * t;
        x = p[o] * b0 + p[o + 2] * b1 + p[o + 4] * b2;
        y = p[o + 1] * b0 + p[o + 3] * b1 + p[o + 5] * b2;
      case PathVerb.conic:
        final b0 = u * u, b1 = 2 * u * t * _weights[segment], b2 = t * t;
        final d = b0 + b1 + b2;
        x = (p[o] * b0 + p[o + 2] * b1 + p[o + 4] * b2) / d;
        y = (p[o + 1] * b0 + p[o + 3] * b1 + p[o + 5] * b2) / d;
      case PathVerb.cubic:
        final b0 = u * u * u, b1 = 3 * u * u * t;
        final b2 = 3 * u * t * t, b3 = t * t * t;
        x = p[o] * b0 + p[o + 2] * b1 + p[o + 4] * b2 + p[o + 6] * b3;
        y = p[o + 1] * b0 + p[o + 3] * b1 + p[o + 5] * b2 + p[o + 7] * b3;
    }
  }

  // The derivative at [t] on [segment], into [_dx] and [_dy].
  void _derivative(int segment, double t) {
    final p = _points;
    final o = segment * 8;
    final u = 1 - t;
    switch (PathVerb.values[_verbs[segment]]) {
      case PathVerb.line:
        _dx = p[o + 2] - p[o];
        _dy = p[o + 3] - p[o + 1];
      case PathVerb.quad:
        final b0 = 2 * u, b1 = 2 * t;
        _dx = (p[o + 2] - p[o]) * b0 + (p[o + 4] - p[o + 2]) * b1;
        _dy = (p[o + 3] - p[o + 1]) * b0 + (p[o + 5] - p[o + 3]) * b1;
      case PathVerb.conic:
        // The quotient rule, over points taken from the first one.
        final w = _weights[segment];
        final b1 = 2 * u * t * w, b2 = t * t;
        final d = u * u + b1 + b2;
        final d1 = 2 * w * (u - t), d2 = 2 * t;
        final dd = d1 + d2 - 2 * u;
        final x1 = p[o + 2] - p[o], y1 = p[o + 3] - p[o + 1];
        final x2 = p[o + 4] - p[o], y2 = p[o + 5] - p[o + 1];
        _dx = ((x1 * d1 + x2 * d2) - (x1 * b1 + x2 * b2) / d * dd) / d;
        _dy = ((y1 * d1 + y2 * d2) - (y1 * b1 + y2 * b2) / d * dd) / d;
      case PathVerb.cubic:
        final b0 = 3 * u * u, b1 = 6 * u * t, b2 = 3 * t * t;
        _dx =
            (p[o + 2] - p[o]) * b0 +
            (p[o + 4] - p[o + 2]) * b1 +
            (p[o + 6] - p[o + 4]) * b2;
        _dy =
            (p[o + 3] - p[o + 1]) * b0 +
            (p[o + 5] - p[o + 3]) * b1 +
            (p[o + 7] - p[o + 5]) * b2;
    }
  }

  // The first span in [from, to) ending past [distance], or at it when
  // [inclusive], else the last.
  int _spanAt(double distance, int from, int to, {bool inclusive = false}) {
    var low = from, high = to - 1;
    while (low < high) {
      final middle = (low + high) >> 1;
      final end = _spanEnd[middle];
      if (end > distance || (inclusive && end == distance)) {
        high = middle;
      } else {
        low = middle + 1;
      }
    }
    return low;
  }

  // The parameter on [span]'s segment at [distance] along the path.
  double _parameter(int span, double distance) {
    final start = span == 0 ? 0.0 : _spanEnd[span - 1];
    final length = _spanEnd[span] - start;
    final target = distance - start;
    final from = _spanFrom[span], to = _spanTo[span];
    if (target <= 0) return from;
    if (target >= length) return to;
    final segment = _spanSegment[span];
    var t = from + (to - from) * target / length;
    if (_verbs[segment] == PathVerb.line.index) return t;
    // Newton's method, halving the bracket when a step leaves it.
    var low = from, high = to;
    for (var i = 0; i < 24; i++) {
      final error = _arc(segment, from, t) - target;
      if (error.abs() <= length * _near) break;
      if (error > 0) {
        high = t;
      } else {
        low = t;
      }
      final next = t - error / _speed(segment, t);
      t = next > low && next < high ? next : (low + high) / 2;
    }
    return t;
  }

  /// Leaves the point at [distance], clamped to the path, in [x] and [y].
  void pointAt(double distance) {
    x = y = 0;
    if (_spans == 0) return;
    final d = distance.clamp(0.0, _distance);
    final span = _spanAt(d, 0, _spans);
    _point(_spanSegment[span], _parameter(span, d));
  }

  /// Leaves the unit tangent at [distance], clamped to the path, in [x] and
  /// [y].
  void tangentAt(double distance) {
    x = 1;
    y = 0;
    if (_spans == 0) return;
    final d = distance.clamp(0.0, _distance);
    final span = _spanAt(d, 0, _spans);
    final segment = _spanSegment[span];
    final t = _parameter(span, d);
    final o = segment * 8;
    var reach = 0.0;
    for (var i = 2; i < 8; i++) {
      if (i >> 1 > verbPoints(PathVerb.values[_verbs[segment]])) break;
      reach = math.max(reach, (_points[o + i] - _points[o + (i & 1)]).abs());
    }
    _derivative(segment, t);
    var dx = _dx, dy = _dy;
    if (_hypot(dx, dy) <= reach * 1e-6) {
      // The curve pauses here (a control point on its end, or a cusp), so
      // take the direction it leaves in, or at the end arrives in.
      final back = t > 0.5;
      _point(segment, back ? t - 1e-4 : t);
      final ax = x, ay = y;
      _point(segment, back ? t : t + 1e-4);
      dx = x - ax;
      dy = y - ay;
    }
    final length = _hypot(dx, dy);
    x = length > 0 ? dx / length : 1;
    y = length > 0 ? dy / length : 0;
  }

  /// Appends the path from [start] to [end], wrapping when [start] is the
  /// greater.
  void trim(CanvasPath out, double start, double end) {
    if (!_distance.isFinite || _distance == 0) return;
    final from = start.clamp(0.0, _distance);
    final to = end.clamp(0.0, _distance);
    if (from <= to) {
      _trimForward(out, from, to);
      return;
    }
    // One closed contour carries on through its start.
    if (contourCount == 1 && _closed[0] == 1) {
      final near = _distance * _near;
      final tail = _distance - from > near;
      if (tail) _piece(out, 0, from, _distance);
      if (to > near) _piece(out, 0, 0, to, join: tail);
      return;
    }
    _trimForward(out, from, _distance);
    _trimForward(out, 0, to);
  }

  void _trimForward(CanvasPath out, double from, double to) {
    final near = _distance * _near;
    if (to - from <= near) return;
    for (var c = 0; c < contourCount; c++) {
      final start = startOf(c), end = endOf(c);
      if (from <= start + near && to >= end - near) {
        _whole(out, c);
        continue;
      }
      final a = math.max(from, start), b = math.min(to, end);
      if (b - a > near) _piece(out, c, a, b);
    }
  }

  /// Appends the dashes of the pattern [dashes], [period] long in all, that
  /// starts [phase] into itself on every contour.
  void dash(CanvasPath out, List<double> dashes, double period, double phase) {
    if (!_distance.isFinite) return;
    // The dash or gap under each contour's start and how much is left of it.
    // Even places in the pattern are dashes.
    var first = 0;
    var skipped = phase % period;
    while (skipped > 0 && skipped >= dashes[first % dashes.length]) {
      skipped -= dashes[first++ % dashes.length];
    }
    final left = dashes[first % dashes.length] - skipped;
    for (var c = 0; c < contourCount; c++) {
      final start = startOf(c);
      final length = endOf(c) - start;
      if (length == 0) {
        if (first.isEven) _whole(out, c);
        continue;
      }
      if (length / period > 1e6) {
        _whole(out, c);
        continue;
      }
      _dashContour(out, c, dashes, first, left);
    }
  }

  void _dashContour(
    CanvasPath out,
    int contour,
    List<double> dashes,
    int first,
    double left,
  ) {
    final start = startOf(contour), end = endOf(contour);
    final near = (end - start) * _near;
    if (first.isEven && start + left >= end - near) {
      _whole(out, contour);
      return;
    }
    // A dash over a closed contour's start waits to join the last one.
    final held = first.isEven && _closed[contour] == 1;
    if (first.isEven && !held) _piece(out, contour, start, start + left);
    var at = start + left;
    var joined = false;
    for (var i = first + 1; at < end - near; i++) {
      final dash = dashes[i % dashes.length];
      if (i.isEven) {
        joined = held && at + dash >= end - near;
        _piece(out, contour, at, joined ? end : math.min(at + dash, end));
      }
      at += dash;
    }
    if (held) _piece(out, contour, start, start + left, join: joined);
  }

  // Appends all of [contour], closed if it is.
  void _whole(CanvasPath out, int contour) {
    final first = _contourSegment[contour];
    final last = _contourSegment[contour + 1] - _closingLine[contour];
    out.moveTo(_points[first * 8], _points[first * 8 + 1]);
    for (var s = first; s < last; s++) {
      _part(out, s, 0, 1);
    }
    if (_closed[contour] == 1) out.close();
  }

  // Appends [contour] between two distances along the path, a point when they
  // are equal. With [join] it carries on from [out]'s last point.
  void _piece(
    CanvasPath out,
    int contour,
    double from,
    double to, {
    bool join = false,
  }) {
    final low = _contourSpan[contour], high = _contourSpan[contour + 1];
    final a = _spanAt(from, low, high);
    final first = _spanSegment[a];
    final t0 = _parameter(a, from);
    if (!join) {
      _point(first, t0);
      out.moveTo(x, y);
      if (to <= from) out.lineTo(x, y);
    }
    if (to <= from) return;
    final b = math.max(a, _spanAt(to, low, high, inclusive: true));
    final last = _spanSegment[b];
    final t1 = _parameter(b, to);
    for (var s = first; s <= last; s++) {
      final start = s == first ? t0 : 0.0, end = s == last ? t1 : 1.0;
      if (start < end) _part(out, s, start, end);
    }
  }

  // Appends [segment] between two parameters as a curve of its own kind,
  // whose control points are the blossom's values at the two.
  void _part(CanvasPath out, int segment, double a, double b) {
    final p = _points;
    final o = segment * 8;
    final whole = a == 0 && b == 1;
    final a1 = 1 - a, b1 = 1 - b;
    switch (PathVerb.values[_verbs[segment]]) {
      case PathVerb.line:
        if (whole) {
          out.lineTo(p[o + 2], p[o + 3]);
          return;
        }
        _point(segment, b);
        out.lineTo(x, y);
      case PathVerb.quad:
        if (whole) {
          out.quadraticBezierTo(p[o + 2], p[o + 3], p[o + 4], p[o + 5]);
          return;
        }
        final c0 = a1 * b1, c1 = a1 * b + a * b1, c2 = a * b;
        _point(segment, b);
        out.quadraticBezierTo(
          p[o] * c0 + p[o + 2] * c1 + p[o + 4] * c2,
          p[o + 1] * c0 + p[o + 3] * c1 + p[o + 5] * c2,
          x,
          y,
        );
      case PathVerb.conic:
        final w = _weights[segment];
        if (whole) {
          out.conicTo(p[o + 2], p[o + 3], p[o + 4], p[o + 5], w);
          return;
        }
        // In homogeneous coordinates, scaled to end weights of one.
        final c0 = a1 * b1, c1 = (a1 * b + a * b1) * w, c2 = a * b;
        final d = c0 + c1 + c2;
        final da = a1 * a1 + 2 * a1 * a * w + a * a;
        final db = b1 * b1 + 2 * b1 * b * w + b * b;
        _point(segment, b);
        out.conicTo(
          (p[o] * c0 + p[o + 2] * c1 + p[o + 4] * c2) / d,
          (p[o + 1] * c0 + p[o + 3] * c1 + p[o + 5] * c2) / d,
          x,
          y,
          d / math.sqrt(da * db),
        );
      case PathVerb.cubic:
        if (whole) {
          out.cubicTo(
            p[o + 2],
            p[o + 3],
            p[o + 4],
            p[o + 5],
            p[o + 6],
            p[o + 7],
          );
          return;
        }
        final c0 = a1 * a1 * b1, c1 = a1 * a1 * b + 2 * a1 * a * b1;
        final c2 = 2 * a1 * a * b + a * a * b1, c3 = a * a * b;
        final d0 = a1 * b1 * b1, d1 = 2 * a1 * b1 * b + a * b1 * b1;
        final d2 = a1 * b * b + 2 * a * b1 * b, d3 = a * b * b;
        _point(segment, b);
        out.cubicTo(
          p[o] * c0 + p[o + 2] * c1 + p[o + 4] * c2 + p[o + 6] * c3,
          p[o + 1] * c0 + p[o + 3] * c1 + p[o + 5] * c2 + p[o + 7] * c3,
          p[o] * d0 + p[o + 2] * d1 + p[o + 4] * d2 + p[o + 6] * d3,
          p[o + 1] * d0 + p[o + 3] * d1 + p[o + 5] * d2 + p[o + 7] * d3,
          x,
          y,
        );
    }
  }
}
