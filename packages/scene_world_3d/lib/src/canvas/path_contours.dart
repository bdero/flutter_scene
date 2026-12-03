import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'curve_recovery.dart';
import 'package:scene_core/src/base/geometry.dart';

export 'curve_recovery.dart' show PathVerb;

/// The most segments [contoursOfPath] recovers across a path before giving
/// up; a caller's time limit usually stops it first.
const int kMaxPathSegments = 4096;

/// A contour of a path, its lines and curves as the engine's path segment
/// receivers see them.
final class PathContour {
  PathContour(this.points, this.verbs, this.weights, {required this.closed});

  /// The (x, y) pairs of the start point, then of each segment's points
  /// after its start: the end of a line, the control point and end of a
  /// quad or conic, and the two control points and end of a cubic.
  final Float64List points;

  final List<PathVerb> verbs;

  /// Each conic's weight, in order.
  final Float64List weights;

  /// Whether the contour closes back to its start, with a line when it
  /// ends elsewhere.
  final bool closed;

  /// Whether every segment is a line, so [points] is the polygon.
  late final bool isPolygon = verbs.every((v) => v == PathVerb.line);
}

/// The contours of [path], or null when a segment cannot be recovered, the
/// path has more than [kMaxPathSegments], or [watch] passes [maxMicros]
/// (checked between segments). A caller that already measured the path
/// passes its [metrics] and [bounds].
///
/// dart:ui does not expose a path's points, so they are recovered from its
/// metrics. Along a line segment the reported tangent is the segment's
/// direction, bit for bit the same at every distance, so a binary search for
/// where the tangent stops matching the segment's start finds each corner
/// exactly. A chord no shorter than the arc rules out a later segment that
/// happens to share the direction. Consecutive segments whose directions are
/// equal as floats merge, which leaves the filled region and the stroke
/// unchanged; collinear segments whose float directions differ stay apart,
/// as the engine strokes them. Along a curve the tangent turns at once, and
/// the curve is recovered by fitting (see [recoverCurve]).
///
/// A contour of zero length has no metrics, so it is missing here even
/// where a stroke would draw it as a dot; [hidesContours] notices the ones
/// that reach past the rest.
// TODO(scene-canvas-dots): notice zero-length contours inside the others'
// bounds too, which a path's bounds cannot reveal.
List<PathContour>? contoursOfPath(
  ui.Path path, {
  Iterable<ui.PathMetric>? metrics,
  Rect2D? bounds,
  Stopwatch? watch,
  int maxMicros = 0,
}) {
  final recovery = PathRecovery(path, metrics: metrics, bounds: bounds);
  if (watch != null && watch.elapsedMicroseconds > maxMicros) return null;
  return recovery.resume(watch, maxMicros) ? recovery.contours : null;
}

/// Whether [path]'s bounds reach past every point of its recovered
/// [contours], so it holds a contour its metrics skip, such as a lone point
/// a stroke draws as a dot.
bool hidesContours(ui.Path path, List<PathContour>? contours) {
  if (contours == null) return false;
  var left = double.infinity, top = double.infinity;
  var right = double.negativeInfinity, bottom = double.negativeInfinity;
  for (final c in contours) {
    final p = c.points;
    for (var i = 0; i + 1 < p.length; i += 2) {
      left = math.min(left, p[i]);
      right = math.max(right, p[i]);
      top = math.min(top, p[i + 1]);
      bottom = math.max(bottom, p[i + 1]);
    }
  }
  final b = path.getBounds();
  if (left > right) return !b.isEmpty || b.left != 0 || b.top != 0;
  const slack = 1e-4;
  return b.left < left - slack ||
      b.top < top - slack ||
      b.right > right + slack ||
      b.bottom > bottom + slack;
}

/// [contoursOfPath] a slice at a time, so a path too costly to recover in
/// one frame can spread the work over several.
final class PathRecovery {
  /// Starts recovering [path]. A caller that already measured it passes
  /// its [metrics] and [bounds].
  PathRecovery(ui.Path path, {Iterable<ui.PathMetric>? metrics, Rect2D? bounds})
    : _metrics = List.of(metrics ?? path.computeMetrics()),
      _unit = _unitOf(bounds ?? _rect2D(path.getBounds()));

  final List<ui.PathMetric> _metrics;
  // The coordinate magnitude, which sets the float noise of the metrics.
  final double _unit;
  final List<PathContour> _contours = [];
  var _segments = 0;
  var _failed = false;
  // The metric being recovered, and its progress.
  var _index = 0;
  _Contour? _contour;

  /// Whether recovery has finished, recovering the path or not.
  bool get done => _failed || _index >= _metrics.length;

  /// The path's contours once [done], or null when a segment cannot be
  /// recovered or the path has more than [kMaxPathSegments].
  List<PathContour>? get contours => done && !_failed ? _contours : null;

  /// Recovers segments until [done] or [watch] passes [maxMicros], checked
  /// between segments, and returns [done]. Each call recovers at least one
  /// segment.
  bool resume([Stopwatch? watch, int maxMicros = 0]) {
    var first = true;
    while (!done) {
      if (!first && watch != null && watch.elapsedMicroseconds > maxMicros) {
        return false;
      }
      first = false;
      _step();
    }
    return true;
  }

  static double _unitOf(Rect2D bounds) => [
    bounds.left.abs(),
    bounds.top.abs(),
    bounds.right.abs(),
    bounds.bottom.abs(),
    bounds.width,
    bounds.height,
    1e-6,
  ].reduce(math.max);

  // Recovers the current contour's next segment, finishing the contour when
  // that ends it.
  void _step() {
    final metric = _metrics[_index];
    if (metric.length <= 0) {
      _index++;
      return;
    }
    final contour = _contour ??= _Contour(metric);
    if (++_segments > kMaxPathSegments || !_segment(contour)) {
      _failed = true;
      return;
    }
    // A curve ending a few floats short of the contour's end leaves less
    // than the distances there resolve, such as a closing line shorter
    // than a float step, which cannot be measured, so the contour ends.
    final left = metric.length - contour.a;
    if (left > (contour.exact ? 0 : _ulp(metric.length) * 4)) return;
    _contours.add(_finish(contour));
    _contour = null;
    _index++;
  }

  // Recovers [c]'s next segment; returns false when it cannot.
  bool _segment(_Contour c) {
    final metric = c.metric;
    final length = metric.length;
    final unit = _unit;
    final points = c.points;
    final vertex = c.vertex;
    if (!c.exact) c.at = metric.getTangentForOffset(c.a)!.position;
    // A start predicted by a curve can fall a little short of its end, so
    // the line's direction is read past that float noise.
    final skip = c.exact ? 1e-4 : math.max(1e-4, unit * 4e-6);
    final line = _lineEnd(metric, c.a, c.at, length, skip);
    if (line != null) {
      final (corner, tangent) = line;
      c.at = tangent.position;
      c.x = c.at.dx;
      c.y = c.at.dy;
      points
        ..add(c.x)
        ..add(c.y);
      vertex.add(true);
      c.verbs.add(PathVerb.line);
      c.a = corner;
      c.exact = true;
      return true;
    }
    final curve = recoverCurve(
      metric,
      c.a,
      c.x,
      c.y,
      exactStart: c.exact,
      unit: unit,
    );
    if (curve == null) return false;
    // A fitted curve whose points run along its chord is a line, which a
    // start predicted short of a corner can turn into a curve.
    final straight = _isStraight(curve, c.x, c.y, unit * 1e-6);
    if (straight) {
      final p = curve.points;
      points
        ..add(p[p.length - 2])
        ..add(p[p.length - 1]);
      c.verbs.add(PathVerb.line);
    } else {
      points.addAll(curve.points);
      for (var k = 2; k < curve.points.length; k += 2) {
        vertex.add(false);
      }
      c.verbs.add(curve.verb);
      if (curve.verb == PathVerb.conic) c.weights.add(curve.weight);
    }
    vertex.add(true);
    c.a = curve.end;
    c.exact = false;
    final n = points.length;
    if (c.a >= length) {
      // A curve ending the contour ends where the metric does, exactly,
      // so a contour that returns to its start meets it.
      final end = metric.getTangentForOffset(length)!.position;
      points
        ..[n - 2] = end.dx
        ..[n - 1] = end.dy;
    }
    // A fitted end within float noise of an earlier vertex is that vertex,
    // as the path was built, so a contour passing through a point twice
    // pinches there exactly.
    for (var k = 0; k < n - 2; k += 2) {
      if (vertex[k ~/ 2] &&
          (points[k] - points[n - 2]).abs() <= unit * 4e-6 &&
          (points[k + 1] - points[n - 1]).abs() <= unit * 4e-6) {
        points
          ..[n - 2] = points[k]
          ..[n - 1] = points[k + 1];
        break;
      }
    }
    // A fitted control point within float noise of its curve's start or end
    // is that point, as built. The engine strokes a curve's ends along the
    // first control point that differs from them, so noise there would turn
    // the joins.
    if (!straight) {
      final first = n - curve.points.length;
      _snapTo(points, first, c.x, c.y, unit * 4e-6);
      _snapTo(points, n - 4, points[n - 2], points[n - 1], unit * 4e-6);
    }
    c.x = points[n - 2];
    c.y = points[n - 1];
    return true;
  }

  // Moves the last of [points], ending a segment of [verb], to (x, y), with
  // a control point that sat on it.
  static void _moveEnd(List<double> points, PathVerb verb, double x, double y) {
    final n = points.length;
    if (verb != PathVerb.line &&
        points[n - 4] == points[n - 2] &&
        points[n - 3] == points[n - 1]) {
      points
        ..[n - 4] = x
        ..[n - 3] = y;
    }
    points
      ..[n - 2] = x
      ..[n - 1] = y;
  }

  // Moves the point at [i] in [points] to (x, y) when within [tolerance].
  static void _snapTo(
    List<double> points,
    int i,
    double x,
    double y,
    double tolerance,
  ) {
    if ((points[i] - x).abs() <= tolerance &&
        (points[i + 1] - y).abs() <= tolerance) {
      points
        ..[i] = x
        ..[i + 1] = y;
    }
  }

  // [c]'s contour, its ends snapped where float noise kept them apart.
  PathContour _finish(_Contour c) {
    final metric = c.metric;
    final points = c.points;
    final verbs = c.verbs;
    final unit = _unit;
    // An open contour that ends where it began, within float noise, ends
    // there exactly, as built.
    if (!metric.isClosed && verbs.isNotEmpty) {
      final n = points.length;
      if ((points[n - 2] - points[0]).abs() <= unit * 1e-6 &&
          (points[n - 1] - points[1]).abs() <= unit * 1e-6) {
        _moveEnd(points, verbs.last, points[0], points[1]);
      }
    }
    // A closed contour ends where it began, so the closing line is implicit
    // and a curve that closes it ends exactly at the start.
    if (metric.isClosed && verbs.isNotEmpty) {
      final n = points.length;
      final near =
          (points[n - 2] - points[0]).abs() <= unit * 1e-5 &&
          (points[n - 1] - points[1]).abs() <= unit * 1e-5;
      if (near) {
        if (verbs.last == PathVerb.line) {
          points.length = n - 2;
          verbs.removeLast();
        } else {
          _moveEnd(points, verbs.last, points[0], points[1]);
        }
      }
    }
    return PathContour(
      Float64List.fromList(points),
      verbs,
      Float64List.fromList(c.weights),
      closed: metric.isClosed,
    );
  }
}

// A contour partway through recovery.
final class _Contour {
  _Contour(this.metric) : at = metric.getTangentForOffset(0)!.position {
    x = at.dx;
    y = at.dy;
    points.addAll([x, y]);
  }

  final ui.PathMetric metric;
  final List<double> points = [];
  // Per point, whether it is on the contour rather than a control point.
  final List<bool> vertex = [true];
  final List<PathVerb> verbs = [];
  final List<double> weights = [];
  // The current point.
  late double x, y;
  // Where the metric puts the current distance, which a curve's predicted
  // end need not match exactly.
  ui.Offset at;
  // The current distance, and whether the last segment ended exactly there.
  double a = 0;
  bool exact = true;
}

// Where the line segment starting [a] along [metric] at [start] ends, with
// the metric's tangent there, or null when a curve starts at [a].
//
// The search keeps a distance on the segment and one past its end, both
// floats, since the metric takes distances as floats, until they are
// adjacent; the second is the first distance reading the next segment, so
// the corner is the boundary itself. Along a line the metric's positions
// are exactly linear in distance, so when the far probe lies on the next
// segment, the corner is where the two lines meet; probing a few floats
// either side of that guess brackets it, leaving a couple of halvings. A
// guess that misses (the far probe lies further on) still narrows the
// bracket, and halving takes over.
(double, ui.Tangent)? _lineEnd(
  ui.PathMetric metric,
  double a,
  ui.Offset start,
  double length,
  double skip,
) {
  // The segment's direction, sampled [skip] past its start so a start on a
  // corner reads the new segment.
  final probe = _f32(math.min(a + skip, (a + length) / 2));
  final direction = metric.getTangentForOffset(probe)!.vector;
  bool onSegment(ui.Tangent t, double b) {
    if (t.vector != direction) return false;
    return (t.position - start).distance >= (b - a) * (1 - 1e-3) - 1e-4;
  }

  ui.Tangent at(double b) => metric.getTangentForOffset(b)!;

  // A curve's tangent turns at once.
  final second = _f32(math.min(probe + skip, (probe + length) / 2));
  if (!onSegment(at(second), second)) return null;
  var hi = _f32(length);
  var far = at(hi);
  if (onSegment(far, hi)) return (length, far);
  var lo = second;
  // Narrows the bracket with a probe at [b]; returns whether it moved.
  bool probeAt(double b) {
    if (b <= lo || b >= hi) return false;
    final t = at(b);
    if (onSegment(t, b)) {
      lo = b;
    } else {
      hi = b;
      far = t;
    }
    return true;
  }

  while (_nextFloat(lo) < hi) {
    final width = hi - lo;
    // Where this segment's line meets the line through the far probe.
    final v = far.vector;
    final cross = direction.dx * v.dy - direction.dy * v.dx;
    if (cross.abs() > 1e-6) {
      final q = far.position - start;
      final guess = a + (q.dx * v.dy - q.dy * v.dx) / cross;
      if (guess > lo && guess < hi) {
        final spread = math.max(_ulp(guess) * 4, width * 1e-7);
        probeAt(_f32(guess - spread));
        probeAt(_f32(guess + spread));
      }
    }
    if (hi - lo > width / 2) probeAt(_f32((lo + hi) / 2));
    if (hi - lo >= width) break;
  }
  return hi - a < 1e-3 ? null : (hi, far);
}

// Whether [curve] from (sx, sy) runs straight along its chord, its points
// within [tolerance] of the chord and in order along it.
bool _isStraight(RecoveredCurve curve, double sx, double sy, double tolerance) {
  final c = curve.points;
  final n = c.length;
  final dx = c[n - 2] - sx, dy = c[n - 1] - sy;
  final length = math.sqrt(dx * dx + dy * dy);
  if (length <= tolerance) return false;
  var along = 0.0;
  for (var k = 0; k < n - 2; k += 2) {
    final px = c[k] - sx, py = c[k + 1] - sy;
    if ((px * dy - py * dx).abs() / length > tolerance) return false;
    final s = (px * dx + py * dy) / (length * length);
    if (s < along || s > 1) return false;
    along = s;
  }
  return true;
}

double _f32(double v) => (_f32Scratch..[0] = v)[0];
final Float32List _f32Scratch = Float32List(1);
final Int32List _f32Bits = Int32List.sublistView(_f32Scratch);

// The smallest float above [v], which must be a nonnegative float.
double _nextFloat(double v) {
  _f32Scratch[0] = v;
  _f32Bits[0] += 1;
  return _f32Scratch[0];
}

// The spacing of floats at the magnitude of [v].
double _ulp(double v) {
  final f = _f32(v.abs());
  return _nextFloat(f) - f;
}

/// The contours of [path] as polygons, (x, y) pairs per contour, or null
/// when a contour has a curve or cannot be recovered. When [closed] is
/// given, whether each contour closes is appended to it.
List<Float64List>? polygonsOfPath(ui.Path path, {List<bool>? closed}) {
  final contours = contoursOfPath(path);
  if (contours == null || !contours.every((c) => c.isPolygon)) return null;
  closed?.addAll([for (final c in contours) c.closed]);
  return [for (final c in contours) c.points];
}

// Wang's formula's precision: segments stay within a quarter pixel of the
// curve (impeller/geometry/wangs_formula.cc).
const double _kPrecision = 4;

/// The number of segments the engine divides a curve into under a
/// transform scaling by [scale] at most, before rounding up (Wang's
/// formula, and its analogue for conics). [c] holds the curve's points
/// from its start; [w] is a conic's weight.
double curveSubdivisions(PathVerb verb, Float64List c, double w, double scale) {
  switch (verb) {
    case PathVerb.line:
      return 1;
    case PathVerb.quad:
      final k = scale * 0.25 * _kPrecision;
      final dx = c[0] - c[2] * 2 + c[4], dy = c[1] - c[3] * 2 + c[5];
      return math.sqrt(k * math.sqrt(dx * dx + dy * dy));
    case PathVerb.cubic:
      final k = scale * 0.75 * _kPrecision;
      final ax = c[0] - c[2] * 2 + c[4], ay = c[1] - c[3] * 2 + c[5];
      final bx = c[2] - c[4] * 2 + c[6], by = c[3] - c[5] * 2 + c[7];
      final maxLengthSquared = math.max(ax * ax + ay * ay, bx * bx + by * by);
      return math.sqrt(k * math.sqrt(maxLengthSquared));
    case PathVerb.conic:
      // Zheng and Sederberg, translated to the bounding box center.
      final cx =
          (math.min(c[0], math.min(c[2], c[4])) +
              math.max(c[0], math.max(c[2], c[4]))) /
          2;
      final cy =
          (math.min(c[1], math.min(c[3], c[5])) +
              math.max(c[1], math.max(c[3], c[5]))) /
          2;
      final x0 = c[0] - cx, y0 = c[1] - cy;
      final x1 = c[2] - cx, y1 = c[3] - cy;
      final x2 = c[4] - cx, y2 = c[5] - cy;
      final maxLength = math.sqrt(
        math.max(
          x0 * x0 + y0 * y0,
          math.max(x1 * x1 + y1 * y1, x2 * x2 + y2 * y2),
        ),
      );
      final dpx = -2 * w * x1 + x0 + x2, dpy = -2 * w * y1 + y0 + y2;
      final dw = (-2 * w + 2).abs();
      final k = scale * _kPrecision;
      final rpMinus1 = math.max(0.0, maxLength * k - 1);
      final numer = math.sqrt(dpx * dpx + dpy * dpy) * k + rpMinus1 * dw;
      final denom = 4 * math.min(w, 1.0);
      return math.sqrt(numer / denom);
  }
}

/// The point at [t] on the curve whose points from its start are [c], as
/// the engine solves it, into out[0] and out[1].
void curvePoint(
  PathVerb verb,
  Float64List c,
  double w,
  double t,
  Float64List out,
) {
  final u = 1 - t;
  switch (verb) {
    case PathVerb.line:
      out[0] = c[0] * u + c[2] * t;
      out[1] = c[1] * u + c[3] * t;
    case PathVerb.quad:
      out[0] = c[0] * u * u + 2 * c[2] * u * t + c[4] * t * t;
      out[1] = c[1] * u * u + 2 * c[3] * u * t + c[5] * t * t;
    case PathVerb.conic:
      final b0 = u * u, b1 = 2 * u * t * w, b2 = t * t;
      final den = b0 + b1 + b2;
      out[0] = (c[0] * b0 + c[2] * b1 + c[4] * b2) / den;
      out[1] = (c[1] * b0 + c[3] * b1 + c[5] * b2) / den;
    case PathVerb.cubic:
      out[0] =
          c[0] * u * u * u +
          3 * c[2] * u * u * t +
          3 * c[4] * u * t * t +
          c[6] * t * t * t;
      out[1] =
          c[1] * u * u * u +
          3 * c[3] * u * u * t +
          3 * c[5] * u * t * t +
          c[7] * t * t * t;
  }
}

/// The number of (x, y) pairs a segment adds after its start.
int verbPoints(PathVerb verb) => switch (verb) {
  PathVerb.line => 1,
  PathVerb.quad || PathVerb.conic => 2,
  PathVerb.cubic => 3,
};

/// The polygon the engine fills for [contour] under a transform scaling by
/// [scale] at most (PathTessellator::PathToFilledVertices): each curve is
/// divided at even steps of its parameter, as [curveSubdivisions] counts.
/// The polygon closes implicitly.
Float64List flattenContour(PathContour contour, double scale) {
  if (contour.isPolygon) return contour.points;
  final points = contour.points;
  final out = <double>[points[0], points[1]];
  final at = Float64List(2);
  var i = 2;
  var conic = 0;
  for (final verb in contour.verbs) {
    final n = verbPoints(verb) * 2;
    if (verb != PathVerb.line) {
      final c = Float64List.sublistView(points, i - 2, i + n);
      final w = verb == PathVerb.conic ? contour.weights[conic++] : 1.0;
      final count = curveSubdivisions(verb, c, w, scale).ceil();
      for (var k = 1; k < count; k++) {
        curvePoint(verb, c, w, k / count, at);
        out
          ..add(at[0])
          ..add(at[1]);
      }
    }
    out
      ..add(points[i + n - 2])
      ..add(points[i + n - 1]);
    i += n;
  }
  return Float64List.fromList(out);
}

/// The oval a single contour traces, as SkPath::isOval finds one added by
/// addOval, or null: four quarter conics around an axis-aligned rect.
/// Flutter's display list draws such a path as an oval.
// TODO(scene-canvas-curves): this matches by shape, so an oval built from
// arcs also draws as one, where the engine draws it as a path.
Rect2D? ovalOfContours(List<PathContour> contours) {
  if (contours.length != 1) return null;
  final c = contours.single;
  if (!c.closed || c.verbs.length != 4) return null;
  if (c.verbs.any((v) => v != PathVerb.conic)) return null;
  final shape = _RoundedShape.of(c);
  if (shape == null) return null;
  // Every corner's radii reach the middle of its sides.
  final rect = shape.rect;
  for (var k = 0; k < 4; k++) {
    if (!shape.near(shape.radiiX[k], rect.width / 2) ||
        !shape.near(shape.radiiY[k], rect.height / 2)) {
      return null;
    }
  }
  return rect;
}

/// The rounded rect a single contour traces, as SkPath::isRRect finds one
/// added by addRRect, or null: a quarter conic at each corner of an
/// axis-aligned rect, joined by lines along its sides. Flutter's display
/// list draws such a path as a rounded rect.
// TODO(scene-canvas-curves): this matches by shape, so a rounded rect built
// from arcs also draws as one, where the engine draws it as a path.
ui.RRect? roundRectOfContours(List<PathContour> contours) {
  if (contours.length != 1) return null;
  final c = contours.single;
  if (!c.closed) return null;
  final conics = c.verbs.where((v) => v == PathVerb.conic).length;
  if (conics != 4 || c.verbs.length > 8) return null;
  if (c.verbs.any((v) => v != PathVerb.conic && v != PathVerb.line)) {
    return null;
  }
  final shape = _RoundedShape.of(c);
  if (shape == null) return null;
  // Radii built equal come back a little apart, and the engine draws a
  // rounded rect with unequal corners another way, so radii within float
  // noise of each other take their mean.
  final radii = [...shape.radiiX, ...shape.radiiY];
  final order = List.generate(radii.length, (i) => i)
    ..sort((a, b) => radii[a].compareTo(radii[b]));
  for (var first = 0; first < order.length;) {
    var last = first + 1;
    while (last < order.length &&
        radii[order[last]] - radii[order[first]] <= shape.tolerance) {
      last++;
    }
    var sum = 0.0;
    for (var k = first; k < last; k++) {
      sum += radii[order[k]];
    }
    for (var k = first; k < last; k++) {
      radii[order[k]] = sum / (last - first);
    }
    first = last;
  }
  final r = shape.rect;
  return ui.RRect.fromLTRBAndCorners(
    r.left,
    r.top,
    r.right,
    r.bottom,
    topLeft: ui.Radius.elliptical(radii[0], radii[4]),
    topRight: ui.Radius.elliptical(radii[1], radii[5]),
    bottomRight: ui.Radius.elliptical(radii[2], radii[6]),
    bottomLeft: ui.Radius.elliptical(radii[3], radii[7]),
  );
}

// A contour of quarter conics at the corners of an axis-aligned rect and
// lines along its sides.
final class _RoundedShape {
  _RoundedShape(this.rect, this.tolerance);

  final Rect2D rect;
  final double tolerance;
  // Per corner, clockwise from the top left.
  final Float64List radiiX = Float64List(4);
  final Float64List radiiY = Float64List(4);

  bool near(double a, double b) => (a - b).abs() <= tolerance;

  static _RoundedShape? of(PathContour c) {
    final p = c.points;
    var l = double.infinity, t = double.infinity;
    var r = double.negativeInfinity, b = double.negativeInfinity;
    for (var i = 0; i < p.length; i += 2) {
      l = math.min(l, p[i]);
      r = math.max(r, p[i]);
      t = math.min(t, p[i + 1]);
      b = math.max(b, p[i + 1]);
    }
    final unit = [
      l.abs(),
      t.abs(),
      r.abs(),
      b.abs(),
      r - l,
      b - t,
    ].reduce(math.max);
    final shape = _RoundedShape(Rect2D.fromLTRB(l, t, r, b), unit * 1e-5);
    if (r - l <= shape.tolerance || b - t <= shape.tolerance) return null;
    final seen = List.filled(4, false);
    var i = 2;
    var conic = 0;
    for (final verb in c.verbs) {
      final sx = p[i - 2], sy = p[i - 1];
      if (verb == PathVerb.line) {
        final ex = p[i], ey = p[i + 1];
        // Along a side.
        final vertical =
            shape.near(sx, ex) && (shape.near(sx, l) || shape.near(sx, r));
        final horizontal =
            shape.near(sy, ey) && (shape.near(sy, t) || shape.near(sy, b));
        if (!vertical && !horizontal) return null;
        i += 2;
        continue;
      }
      if (!shape.near(c.weights[conic++], math.sqrt1_2)) return null;
      final cx = p[i], cy = p[i + 1], ex = p[i + 2], ey = p[i + 3];
      final left = shape.near(cx, l), right = shape.near(cx, r);
      final top = shape.near(cy, t), bottom = shape.near(cy, b);
      if (left == right || top == bottom) return null;
      final corner = top ? (left ? 0 : 1) : (right ? 2 : 3);
      if (seen[corner]) return null;
      seen[corner] = true;
      // One end on the corner's vertical side, the other on its
      // horizontal side.
      final double ax, ay;
      if (shape.near(sx, cx) && shape.near(ey, cy)) {
        ax = ex;
        ay = sy;
      } else if (shape.near(sy, cy) && shape.near(ex, cx)) {
        ax = sx;
        ay = ey;
      } else {
        return null;
      }
      shape.radiiX[corner] = (ax - cx).abs();
      shape.radiiY[corner] = (ay - cy).abs();
      i += 4;
    }
    return seen.every((s) => s) ? shape : null;
  }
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
(ui.Offset, ui.Offset)? lineOfPolygons(List<Float64List> contours) {
  if (contours.length != 1 || contours.single.length != 4) return null;
  final c = contours.single;
  return (ui.Offset(c[0], c[1]), ui.Offset(c[2], c[3]));
}

Rect2D _rect2D(ui.Rect rect) =>
    Rect2D.fromLTRB(rect.left, rect.top, rect.right, rect.bottom);
