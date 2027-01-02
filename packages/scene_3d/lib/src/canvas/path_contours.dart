import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';

/// The kinds of segment in a contour, as the engine's path segment
/// receivers see them.
enum PathVerb { line, quad, conic, cubic }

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

// How far, in device pixels, a fill may stray from a curve it draws as its
// chord, a quarter of the flattening tolerance.
const double _kChordTolerance = 0.25 / _kPrecision;

/// Whether a fill can draw a quad or cubic as its chord under a transform
/// scaling by [scale] at most, the curve staying within a sixteenth of a
/// device pixel of it. [c] holds the curve's points from its start.
///
/// Control points that project onto the chord keep the curve from passing
/// its ends, and a curve leaves its chord by at most 3/4 of the taller
/// control point's height for a cubic, half the control point's for a quad.
// TODO(canvas-flat-curves): conics, which stay under their control point's
// height for a weight of zero or more.
bool curveFillsAsChord(PathVerb verb, Float64List c, double scale) {
  final int last;
  final double reach;
  switch (verb) {
    case PathVerb.quad:
      last = 4;
      reach = 2;
    case PathVerb.cubic:
      last = 6;
      reach = 4 / 3;
    case PathVerb.line || PathVerb.conic:
      return false;
  }
  final x0 = c[0], y0 = c[1];
  final cx = c[last] - x0, cy = c[last + 1] - y0;
  final lengthSquared = cx * cx + cy * cy;
  var height = 0.0;
  for (var k = 2; k < last; k += 2) {
    final dx = c[k] - x0, dy = c[k + 1] - y0;
    final along = dx * cx + dy * cy;
    if (!(along >= 0 && along <= lengthSquared)) return false;
    final cross = (cx * dy - cy * dx).abs();
    if (cross > height) height = cross;
  }
  final limit = reach * _kChordTolerance;
  final scaled = height * scale;
  return scaled * scaled < limit * limit * lengthSquared;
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
/// divided at even steps of its parameter, as [curveSubdivisions] counts,
/// except that a curve [curveFillsAsChord] passes is one segment. The
/// polygon closes implicitly.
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
      var count = curveSubdivisions(verb, c, w, scale).ceil();
      if (count > 1 && curveFillsAsChord(verb, c, scale)) count = 1;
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
RRect2D? roundRectOfContours(List<PathContour> contours) {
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
  return RRect2D.fromLTRBAndCorners(
    r.left,
    r.top,
    r.right,
    r.bottom,
    tlRadiusX: radii[0],
    tlRadiusY: radii[4],
    trRadiusX: radii[1],
    trRadiusY: radii[5],
    brRadiusX: radii[2],
    brRadiusY: radii[6],
    blRadiusX: radii[3],
    blRadiusY: radii[7],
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
