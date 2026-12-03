// The triangle strips Flutter's canvas tessellates shapes into where it does
// not draw them with distance fields, ported vertex for vertex from Impeller
// (impeller/tessellator/tessellator.cc and impeller/entity/geometry/), so the
// same samples are covered under multisampling. Strips are (x, y) pairs in
// the shape's local coordinates.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/curve_recovery.dart' show PathVerb;
import 'package:scene_world_3d/src/canvas/path_contours.dart' show PathContour;
import 'package:scene_world_3d/src/canvas/stroke_paths.dart'
    show isSquareAsFloats, quadrantDivisions;
import 'package:scene_world_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';

// Lines shorter than this have no direction (kEhCloseEnough).
const double _closeEnough = 1e-3;

// sqrt(2) / 2, the weight of a conic tracing a quarter circle.
const double _sqrt2Over2 = 0.7071067811865476;

// Tessellator::Trigs for [divisions] steps a quadrant, as (cos, sin).
(Float64List, Float64List) _trigs(int divisions) {
  final cos = Float64List(divisions + 1);
  final sin = Float64List(divisions + 1);
  final step = math.pi / 2 / divisions;
  cos[0] = 1;
  for (var i = 1; i < divisions; i++) {
    cos[i] = math.cos(i * step);
    sin[i] = math.sin(i * step);
  }
  sin[divisions] = 1;
  return (cos, sin);
}

/// The strip filling the oval in [rect] (Tessellator::FilledEllipse): a
/// filled circle when the rect is square, else both halves of the ellipse
/// zig-zagged, divided for its size in device pixels at [scale].
Float64List filledEllipseStrip(Rect2D rect, double scale) {
  final cx = (rect.left + rect.right) / 2, cy = (rect.top + rect.bottom) / 2;
  final rx = rect.width * 0.5, ry = rect.height * 0.5;
  if (isSquareAsFloats(rect)) return filledCircleStrip(cx, cy, rx, scale);
  final divisions = quadrantDivisions(
    scale * math.max(rect.width, rect.height),
  );
  final (cos, sin) = _trigs(divisions);
  final out = <double>[];
  for (var i = 0; i <= divisions; i++) {
    final ox = cos[i] * rx, oy = sin[i] * ry;
    out.addAll([cx - ox, cy + oy, cx - ox, cy - oy]);
  }
  for (var i = 0; i <= divisions; i++) {
    final ox = sin[i] * rx, oy = cos[i] * ry;
    out.addAll([cx + ox, cy + oy, cx + ox, cy - oy]);
  }
  return Float64List.fromList(out);
}

/// The strip filling a circle (Tessellator::FilledCircle and
/// GenerateFilledCircle).
Float64List filledCircleStrip(double cx, double cy, double r, double scale) {
  final divisions = quadrantDivisions(scale * r);
  final (cos, sin) = _trigs(divisions);
  final out = <double>[];
  for (var i = 0; i <= divisions; i++) {
    final ox = cos[i] * r, oy = sin[i] * r;
    out.addAll([cx - ox, cy + oy, cx - ox, cy - oy]);
  }
  for (var i = 0; i <= divisions; i++) {
    final ox = cos[i] * r, oy = sin[i] * r;
    out.addAll([cx + oy, cy + ox, cx + oy, cy - ox]);
  }
  return Float64List.fromList(out);
}

/// The strip covering a circle's stroke [halfWidth] to each side of radius
/// [r] (Tessellator::StrokedCircle): a filled circle when the stroke
/// reaches the center, else a zig-zag between the outer and inner circles.
Float64List strokedCircleStrip(
  double cx,
  double cy,
  double r,
  double halfWidth,
  double scale,
) {
  if (halfWidth <= 0) return filledCircleStrip(cx, cy, r, scale);
  if (halfWidth >= r) return filledCircleStrip(cx, cy, r + halfWidth, scale);
  final divisions = quadrantDivisions(scale * (r + halfWidth));
  final (cos, sin) = _trigs(divisions);
  final outer = r + halfWidth, inner = r - halfWidth;
  final out = <double>[];
  void quadrant(
    double Function(double c, double s) x,
    double Function(double c, double s) y,
  ) {
    for (var i = 0; i <= divisions; i++) {
      out
        ..add(cx + x(cos[i], sin[i]) * outer)
        ..add(cy + y(cos[i], sin[i]) * outer)
        ..add(cx + x(cos[i], sin[i]) * inner)
        ..add(cy + y(cos[i], sin[i]) * inner);
    }
  }

  quadrant((c, s) => -c, (c, s) => -s);
  quadrant((c, s) => s, (c, s) => -c);
  quadrant((c, s) => c, (c, s) => s);
  quadrant((c, s) => -s, (c, s) => c);
  return Float64List.fromList(out);
}

/// The strip filling a rounded rect with the same [rx] by [ry] radii at
/// every corner (Tessellator::FilledRoundRect), or its oval when the radii
/// fill it both ways.
Float64List filledRoundRectStrip(
  Rect2D rect,
  double rx,
  double ry,
  double scale,
) {
  if (!(rx * 2 < rect.width || ry * 2 < rect.height)) {
    return filledEllipseStrip(rect, scale);
  }
  final divisions = quadrantDivisions(scale * math.max(rx, ry));
  final (cos, sin) = _trigs(divisions);
  final left = rect.left + rx, top = rect.top + ry;
  final right = rect.right - rx, bottom = rect.bottom - ry;
  final out = <double>[];
  for (var i = 0; i <= divisions; i++) {
    final ox = cos[i] * rx, oy = sin[i] * ry;
    out.addAll([left - ox, bottom + oy, left - ox, top - oy]);
  }
  for (var i = 0; i <= divisions; i++) {
    final ox = sin[i] * rx, oy = cos[i] * ry;
    out.addAll([right + ox, bottom + oy, right + ox, top - oy]);
  }
  return Float64List.fromList(out);
}

/// The strip stroking [rect]'s outline [halfWidth] to each side with
/// [join] (StrokeRectGeometry), divided for round joins at [scale].
Float64List strokedRectStrip(
  Rect2D rect,
  double halfWidth,
  StrokeJoin2D join,
  double scale,
) {
  final hsw = halfWidth;
  final left = rect.left, top = rect.top;
  final right = rect.right, bottom = rect.bottom;
  final filled = 2 * hsw >= math.min(rect.width, rect.height);
  final out = <double>[];
  void v(double x, double y) => out
    ..add(x)
    ..add(y);
  switch (join) {
    case StrokeJoin2D.round:
      final (cos, sin) = _trigs(quadrantDivisions(hsw * scale));
      for (var i = 0; i < cos.length; i++) {
        v(left - sin[i] * hsw, top - cos[i] * hsw);
        v(right + sin[i] * hsw, top - cos[i] * hsw);
      }
      if (!filled) {
        v(left - hsw, top + hsw);
        v(right + hsw, top + hsw);
        v(right - hsw, top + hsw);
        v(right + hsw, bottom - hsw);
        v(right - hsw, bottom - hsw);
        v(right - hsw, bottom - hsw);
        v(left + hsw, top + hsw);
        v(left + hsw, top + hsw);
        v(left - hsw, top + hsw);
        v(left + hsw, bottom - hsw);
        v(left - hsw, bottom - hsw);
        v(right + hsw, bottom - hsw);
      }
      for (var i = 0; i < cos.length; i++) {
        v(left - cos[i] * hsw, bottom + sin[i] * hsw);
        v(right + cos[i] * hsw, bottom + sin[i] * hsw);
      }
    case StrokeJoin2D.bevel:
      if (filled) {
        v(left, top - hsw);
        v(right, top - hsw);
        v(left - hsw, top);
        v(right + hsw, top);
        v(left - hsw, bottom);
        v(right + hsw, bottom);
        v(left, bottom + hsw);
        v(right, bottom + hsw);
      } else {
        v(left - hsw, top);
        v(left + hsw, top + hsw);
        v(left, top - hsw);
        v(right - hsw, top + hsw);
        v(right, top - hsw);
        v(right - hsw, top + hsw);
        v(right + hsw, top);
        v(right - hsw, bottom - hsw);
        v(right + hsw, bottom);
        v(right - hsw, bottom - hsw);
        v(right, bottom + hsw);
        v(left + hsw, bottom - hsw);
        v(left, bottom + hsw);
        v(left + hsw, bottom - hsw);
        v(left - hsw, bottom);
        v(left + hsw, top + hsw);
        v(left - hsw, top);
      }
    case StrokeJoin2D.miter:
      if (filled) {
        v(left - hsw, top - hsw);
        v(right + hsw, top - hsw);
        v(left - hsw, bottom + hsw);
        v(right + hsw, bottom + hsw);
      } else {
        v(left - hsw, top - hsw);
        v(left + hsw, top + hsw);
        v(right + hsw, top - hsw);
        v(right - hsw, top + hsw);
        v(right + hsw, bottom + hsw);
        v(right - hsw, bottom - hsw);
        v(left - hsw, bottom + hsw);
        v(left + hsw, bottom - hsw);
        v(left - hsw, top - hsw);
        v(left + hsw, top + hsw);
      }
  }
  return Float64List.fromList(out);
}

/// The strip covering a line from ([x0], [y0]) to ([x1], [y1]) with
/// [halfWidth] to each side and [cap] (LineGeometry): a quad, extended by
/// the half width for square caps, or round-capped ends
/// (Tessellator::RoundCapLine), divided at [scale]. Empty when the line
/// encloses nothing.
Float64List lineStrip(
  double x0,
  double y0,
  double x1,
  double y1,
  double halfWidth,
  StrokeCap2D cap,
  double scale,
) {
  if (halfWidth < _closeEnough) return Float64List(0);
  final dx = x1 - x0, dy = y1 - y0;
  final length = math.sqrt(dx * dx + dy * dy);
  if (cap == StrokeCap2D.round) {
    if (length <= _closeEnough) {
      return filledCircleStrip(x0, y0, halfWidth, scale);
    }
    final (cos, sin) = _trigs(quadrantDivisions(scale * halfWidth));
    final ax = dx * halfWidth / length, ay = dy * halfWidth / length;
    final px = -ay, py = ax;
    final out = <double>[];
    // GenerateStartRoundCap at p0, then GenerateEndRoundCap at p1, with
    // `along` turned from `across` as there.
    final sAlongX = py, sAlongY = -px;
    for (var i = 0; i < cos.length; i++) {
      final rax = sAlongX * cos[i], ray = sAlongY * cos[i];
      final rcx = px * sin[i], rcy = py * sin[i];
      out.addAll([
        x0 - rax + rcx,
        y0 - ray + rcy,
        x0 - rax - rcx,
        y0 - ray - rcy,
      ]);
    }
    for (var i = 0; i < cos.length; i++) {
      final rax = sAlongX * sin[i], ray = sAlongY * sin[i];
      final rcx = px * cos[i], rcy = py * cos[i];
      out.addAll([
        x1 + rax + rcx,
        y1 + ray + rcy,
        x1 + rax - rcx,
        y1 + ray - rcy,
      ]);
    }
    return Float64List.fromList(out);
  }
  final square = cap == StrokeCap2D.square;
  double ax, ay;
  if (length < _closeEnough) {
    if (!square) return Float64List(0);
    (ax, ay) = (halfWidth, 0.0);
  } else {
    ax = dx * halfWidth / length;
    ay = dy * halfWidth / length;
  }
  final cx = ay, cy = -ax;
  final ex = square ? ax : 0.0, ey = square ? ay : 0.0;
  return Float64List.fromList([
    x0 - cx - ex, y0 - cy - ey, //
    x1 - cx + ex, y1 - cy + ey, //
    x0 + cx - ex, y0 + cy - ey, //
    x1 + cx + ex, y1 + cy + ey, //
  ]);
}

/// The closed contour of the oval in [rect] as Flutter's canvas builds it
/// (EllipsePathSource): four conics from the left middle, clockwise.
PathContour ellipseContour(Rect2D rect) {
  final l = rect.left, t = rect.top, r = rect.right, b = rect.bottom;
  final cx = (l + r) / 2, cy = (t + b) / 2;
  return PathContour(
    Float64List.fromList([
      l, cy, //
      l, t, cx, t, //
      r, t, r, cy, //
      r, b, cx, b, //
      l, b, l, cy, //
    ]),
    const [PathVerb.conic, PathVerb.conic, PathVerb.conic, PathVerb.conic],
    Float64List.fromList([_sqrt2Over2, _sqrt2Over2, _sqrt2Over2, _sqrt2Over2]),
    closed: true,
  );
}

/// The closed contour of [rrect] as Flutter's canvas builds it
/// (RoundRect::Dispatch): from the top left corner's end, a line and a
/// quarter conic per side.
PathContour roundRectContour(ui.RRect rrect) {
  final l = rrect.left, t = rrect.top, r = rrect.right, b = rrect.bottom;
  final points = <double>[l + rrect.tlRadiusX, t];
  final verbs = <PathVerb>[];
  void line(double x, double y) {
    verbs.add(PathVerb.line);
    points.addAll([x, y]);
  }

  void conic(double cx, double cy, double x, double y) {
    verbs.add(PathVerb.conic);
    points.addAll([cx, cy, x, y]);
  }

  line(r - rrect.trRadiusX, t);
  conic(r, t, r, t + rrect.trRadiusY);
  line(r, b - rrect.brRadiusY);
  conic(r, b, r - rrect.brRadiusX, b);
  line(l + rrect.blRadiusX, b);
  conic(l, b, l, b - rrect.blRadiusY);
  line(l, t + rrect.tlRadiusY);
  conic(l, t, l + rrect.tlRadiusX, t);
  return PathContour(
    Float64List.fromList(points),
    verbs,
    Float64List.fromList([_sqrt2Over2, _sqrt2Over2, _sqrt2Over2, _sqrt2Over2]),
    closed: true,
  );
}
