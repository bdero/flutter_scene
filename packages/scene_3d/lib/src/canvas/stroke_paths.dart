import 'dart:math' as math;
import 'dart:typed_data';

import 'path_contours.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';

/// The thinnest stroke, in device pixels, that Flutter's canvas draws at
/// full alpha. Thinner strokes widen to it and fade instead.
const double kMinStrokePixels = 1.0;

/// The alpha factor Flutter's canvas applies to a stroke [width] wide (in
/// local units) under a transform scaling by [scale] at most
/// (Geometry::ComputeStrokeAlphaCoverage). Hairlines (zero width) draw at
/// full alpha.
double strokeAlphaCoverage(double width, double scale) {
  final scaled = scale * width;
  if (scaled == 0 || scaled >= kMinStrokePixels) return 1;
  return (scaled * 2).clamp(0.0, 1.0);
}

/// The number of segments Impeller approximates a quarter circle of
/// [pixelRadius] device pixels with (ComputeQuadrantDivisions), keeping
/// the polygon within a tenth of a pixel of the circle. Below 1024 pixels
/// the engine looks the count up for the radius rounded up.
int quadrantDivisions(double pixelRadius) {
  if (pixelRadius <= 0) return 1;
  final index = pixelRadius.ceil();
  // The engine's tolerance is the float 0.1f.
  const tolerance = 0.10000000149011612;
  final k = index < 1024 ? 0.1 / index : tolerance / pixelRadius;
  return (math.pi / 4 / math.acos(1 - k)).ceil();
}

// The float the engine computes where its arithmetic picks steps: each
// operation on floats is the double result rounded once.
final Float32List _float = Float32List(1);
double _f(double v) {
  _float[0] = v;
  return _float[0];
}

/// Whether [rect] is square once its edges narrow to the floats Flutter's
/// canvas holds them as, which decides whether it draws a circle or an
/// oval. A rect square in doubles may not be.
bool isSquareAsFloats(Rect2D rect) =>
    _f(_f(rect.right) - _f(rect.left)) == _f(_f(rect.bottom) - _f(rect.top));

const double _piF = 3.1415927410125732; // kPi as a float
const double _halfPiF = 1.5707963705062866; // kPiOver2 as a float

// Matrix::CosSin of [degrees], exact at quadrant rotations.
(double, double) _cosSin(double degrees) {
  final radians = _f(_f(degrees * _piF) / 180);
  final sin = _f(math.sin(radians));
  if (sin.abs() == 1) return (0, sin);
  final cos = _f(math.cos(radians));
  if (cos.abs() == 1) return (cos, 0);
  return (cos, sin);
}

// Tessellator::Trigs for [divisions] steps a quadrant.
(Float64List, Float64List) _trigs(int divisions) {
  final cos = Float64List(divisions + 1);
  final sin = Float64List(divisions + 1);
  final scale = _halfPiF / divisions;
  cos[0] = 1;
  for (var i = 1; i < divisions; i++) {
    final radians = _f(i * scale);
    cos[i] = _f(math.cos(radians));
    sin[i] = _f(math.sin(radians));
  }
  sin[divisions] = 1;
  return (cos, sin);
}

/// An arc as Flutter's canvas holds one (Impeller's Arc): angles in degrees,
/// the sweep made positive and kept below two turns.
final class CanvasArc {
  /// The arc of the oval in [oval] from [startDegrees] through
  /// [sweepDegrees], closed through the center when [useCenter].
  CanvasArc(this.oval, double startDegrees, double sweepDegrees, this.useCenter)
    : start = _start(oval, startDegrees, sweepDegrees),
      sweep = _sweep(oval, startDegrees, sweepDegrees);

  /// The arc drawn by `Canvas.drawArc` with these radian angles, converted
  /// as the engine converts them.
  factory CanvasArc.fromRadians(
    Rect2D oval,
    double startAngle,
    double sweepAngle,
    bool useCenter,
  ) => CanvasArc(
    oval,
    _f(_f(_f(startAngle) * 180) / _piF),
    _f(_f(_f(sweepAngle) * 180) / _piF),
    useCenter,
  );

  /// The oval's bounds.
  final Rect2D oval;

  /// Whether the arc closes through the oval's center.
  final bool useCenter;

  /// The start angle in degrees.
  final double start;

  /// The sweep in degrees, from 0 to below 720.
  final double sweep;

  static bool _finite(Rect2D r) =>
      r.left.isFinite &&
      r.top.isFinite &&
      r.right.isFinite &&
      r.bottom.isFinite;

  static double _start(Rect2D oval, double start, double sweep) {
    if (!_finite(oval) || !start.isFinite) return 0;
    if (!sweep.isFinite) return start;
    return sweep < 0 ? _f(start + sweep) : start;
  }

  static double _sweep(Rect2D oval, double start, double sweep) {
    if (!_finite(oval) || !start.isFinite || !sweep.isFinite) return 0;
    sweep = sweep.abs();
    if (sweep > 360) sweep = _f(360 + sweep % 360);
    return sweep;
  }

  /// Whether the arc goes all the way round.
  bool get isFullCircle => sweep >= 360;

  /// Whether the oval is a circle.
  bool get isCircle => isSquareAsFloats(oval);
}

// Arc::Iteration: the start and end directions and the trig index ranges,
// each with its quadrant's axis, between them.
typedef _ArcIteration = ({
  double startX,
  double startY,
  double endX,
  double endY,
  List<(double, double, int, int)> quadrants,
});

const List<(double, double)> _quadrantAxes = [(1, 0), (0, 1), (-1, 0), (0, -1)];

// Arc::ComputeIterations, with a sweep of a turn or more simplified to the
// full circle when [simplify360].
_ArcIteration? _arcIterations(
  CanvasArc arc,
  int steps, {
  bool simplify360 = true,
}) {
  if (arc.sweep == 0) return null;
  if (simplify360 && arc.sweep >= 360) {
    return (
      startX: 1,
      startY: 0,
      endX: 1,
      endY: 0,
      quadrants: [
        (1, 0, 1, steps),
        (0, 1, 0, steps),
        (-1, 0, 0, steps),
        (0, -1, 0, steps),
      ],
    );
  }
  var start = arc.start.remainder(360);
  if (start < 0) start = _f(start + 360);
  final end = _f(start + arc.sweep);
  final (sx, sy) = _cosSin(start);
  final (ex, ey) = _cosSin(end);
  final nudge = _f(_f(90 / steps) * _f(0.1));
  final from = _f(start + nudge), to = _f(end - nudge);
  if (from >= to) {
    return (startX: sx, startY: sy, endX: ex, endY: ey, quadrants: []);
  }
  var quadrant = (_f(from / 90)).floor();
  final endQuadrant = (_f(to / 90)).floor();
  int nextStep(double angle, int quadrant) =>
      (_f(_f(_f(angle / 90) - quadrant) * steps)).ceil();
  final quadrants = <(double, double, int, int)>[];
  final (ax, ay) = _quadrantAxes[quadrant & 3];
  final first = nextStep(from, quadrant);
  if (steps > first) quadrants.add((ax, ay, first, steps));
  while (quadrant < endQuadrant) {
    final (qx, qy) = _quadrantAxes[(++quadrant) % 4];
    quadrants.add((qx, qy, 0, steps));
  }
  if (quadrants.isNotEmpty) {
    final (lx, ly, lStart, _) = quadrants.last;
    final lEnd = nextStep(to, quadrant);
    if (lEnd <= lStart) {
      quadrants.removeLast();
    } else {
      quadrants[quadrants.length - 1] = (lx, ly, lStart, lEnd);
    }
  }
  return (startX: sx, startY: sy, endX: ex, endY: ey, quadrants: quadrants);
}

/// The triangle strip filling [arc] as Flutter's canvas fills one
/// (Tessellator::FilledArc and GenerateFilledArcStrip), divided for the
/// oval's size in device pixels at [scale]: a fan from the center, or from
/// the chord's middle when the arc does not close through the center.
Float64List filledArcStrip(CanvasArc arc, {required double scale}) {
  final o = arc.oval;
  final steps = quadrantDivisions(_f(scale * math.max(o.width, o.height)));
  final iteration = _arcIterations(arc, steps);
  if (iteration == null) return Float64List(0);
  final (cos, sin) = _trigs(steps);
  final cx = (o.left + o.right) / 2, cy = (o.top + o.bottom) / 2;
  final rx = o.width * 0.5, ry = o.height * 0.5;
  final out = <double>[];
  final double ox, oy;
  if (arc.useCenter) {
    (ox, oy) = (cx, cy);
  } else {
    ox = cx + (iteration.startX + iteration.endX) * 0.5 * rx;
    oy = cy + (iteration.startY + iteration.endY) * 0.5 * ry;
  }
  out.addAll([cx + iteration.startX * rx, cy + iteration.startY * ry]);
  for (final (ax, ay, from, to) in iteration.quadrants) {
    for (var j = from; j < to; j++) {
      out
        ..add(ox)
        ..add(oy)
        ..add(cx + (ax * cos[j] - ay * sin[j]) * rx)
        ..add(cy + (ax * sin[j] + ay * cos[j]) * ry);
    }
  }
  out.addAll([ox, oy, cx + iteration.endX * rx, cy + iteration.endY * ry]);
  return Float64List.fromList(out);
}

/// The triangle strip stroking a circular [arc] that does not close through
/// its center, as Flutter's canvas strokes one (Tessellator::StrokedArc and
/// GenerateStrokedArc), [halfWidth] to each side, with its caps.
Float64List strokedArcStrip(
  CanvasArc arc, {
  required double halfWidth,
  required StrokeCap2D cap,
  required double scale,
}) {
  final o = arc.oval;
  final steps = quadrantDivisions(
    _f(scale * _f(math.max(o.width, o.height) + halfWidth)),
  );
  final iteration = _arcIterations(arc, steps);
  if (iteration == null) return Float64List(0);
  final (cos, sin) = _trigs(steps);
  final cx = (o.left + o.right) / 2, cy = (o.top + o.bottom) / 2;
  final bx = o.width * 0.5, by = o.height * 0.5;
  final ix = math.max(bx - halfWidth, 0.0), iy = math.max(by - halfWidth, 0.0);
  final ux = bx + halfWidth, uy = by + halfWidth;
  final out = <double>[];
  void add(double x, double y) => out
    ..add(x)
    ..add(y);
  final (capCos, capSin) = cap == StrokeCap2D.round
      ? _trigs(quadrantDivisions(scale * halfWidth))
      : (Float64List(0), Float64List(0));

  final sx = iteration.startX, sy = iteration.startY;
  switch (cap) {
    case StrokeCap2D.butt:
      add(cx + sx * ix, cy + sy * iy);
      add(cx + sx * ux, cy + sy * uy);
    case StrokeCap2D.round:
      // GenerateStartRoundCap.
      final px = cx + sx * bx, py = cy + sy * by;
      final perpX = -sx * halfWidth, perpY = -sy * halfWidth;
      final alongX = perpY, alongY = -perpX;
      for (var i = 0; i < capCos.length; i++) {
        final ax = alongX * capCos[i], ay = alongY * capCos[i];
        final qx = perpX * capSin[i], qy = perpY * capSin[i];
        add(px - ax + qx, py - ay + qy);
        add(px - ax - qx, py - ay - qy);
      }
    case StrokeCap2D.square:
      final offX = sy * halfWidth, offY = -sx * halfWidth;
      add(cx + sx * ix + offX, cy + sy * iy + offY);
      add(cx + sx * ux + offX, cy + sy * uy + offY);
      add(cx + sx * ix, cy + sy * iy);
      add(cx + sx * ux, cy + sy * uy);
  }
  for (final (ax, ay, from, to) in iteration.quadrants) {
    for (var j = from; j < to; j++) {
      final tx = ax * cos[j] - ay * sin[j], ty = ax * sin[j] + ay * cos[j];
      add(cx + tx * ix, cy + ty * iy);
      add(cx + tx * ux, cy + ty * uy);
    }
  }
  final ex = iteration.endX, ey = iteration.endY;
  switch (cap) {
    case StrokeCap2D.butt:
      add(cx + ex * ix, cy + ey * iy);
      add(cx + ex * ux, cy + ey * uy);
    case StrokeCap2D.round:
      // GenerateEndRoundCap.
      final px = cx + ex * bx, py = cy + ey * by;
      final perpX = -ex * halfWidth, perpY = -ey * halfWidth;
      final alongX = perpY, alongY = -perpX;
      for (var i = 0; i < capCos.length; i++) {
        final ax = alongX * capSin[i], ay = alongY * capSin[i];
        final qx = perpX * capCos[i], qy = perpY * capCos[i];
        add(px + ax + qx, py + ay + qy);
        add(px + ax - qx, py + ay - qy);
      }
    case StrokeCap2D.square:
      final offX = -ey * halfWidth, offY = ex * halfWidth;
      add(cx + ex * ix, cy + ey * iy);
      add(cx + ex * ux, cy + ey * uy);
      add(cx + ex * ix + offX, cy + ey * iy + offY);
      add(cx + ex * ux + offX, cy + ey * uy + offY);
  }
  return Float64List.fromList(out);
}

/// The triangle strip stroking [arc] as Flutter's canvas strokes an
/// elliptical arc or one closed through its center (ArcStrokeGeometry): the
/// path stroker fed the arc's points, offset along the circle's normals, then
/// the lines to and from the center. [width] must already be widened to at
/// least one device pixel.
Float64List strokeArc(
  CanvasArc arc, {
  required double width,
  required StrokeJoin2D join,
  required StrokeCap2D cap,
  required double miterLimit,
  required double scale,
}) {
  final stroker = _Stroker(width / 2, join, cap, miterLimit, scale)..arc(arc);
  return Float64List.sublistView(stroker._out, 0, stroker._length);
}

/// Whether a circular [arc] stroked [width] wide with [cap] overlaps its
/// own caps, so a translucent stroke must blend each sample once
/// (ArcGeometry::CapsOverlap).
bool arcCapsOverlap(CanvasArc arc, double width, StrokeCap2D cap) {
  if (cap == StrokeCap2D.butt || arc.sweep <= 180) return false;
  final radius = arc.oval.width * 0.5;
  final sweep = _f(_f(arc.sweep * _piF) / 180);
  if (cap == StrokeCap2D.square) {
    final half = width * 0.5;
    final inner = radius - half;
    final endX = math.cos(sweep) * inner;
    final capX =
        endX + math.cos(_f(_f(_f(arc.sweep + 90) * _piF) / 180)) * half;
    return capX > inner;
  }
  final dx = math.cos(sweep) * radius - radius, dy = math.sin(sweep) * radius;
  return dx * dx + dy * dy < width * width;
}

/// The triangle strip covering dots of radius [r] at [points] (x then y for
/// each), vertex for
/// vertex as Flutter's canvas draws a point field (Impeller's
/// PointFieldGeometry): a [round] dot is a filled circle divided for its
/// size in device pixels at [scale] (Tessellator::GenerateFilledCircle), a
/// square one a quad, and consecutive dots are bridged by degenerate
/// triangles.
Float64List dotStrip(
  Float64List points,
  double r, {
  required bool round,
  required double scale,
}) {
  final circle = <double>[];
  if (round) {
    final divisions = quadrantDivisions(scale * r);
    final step = math.pi / 2 / divisions;
    final cos = Float64List(divisions + 1);
    final sin = Float64List(divisions + 1);
    cos[0] = 1;
    for (var i = 1; i < divisions; i++) {
      cos[i] = math.cos(i * step);
      sin[i] = math.sin(i * step);
    }
    sin[divisions] = 1;
    for (var i = 0; i <= divisions; i++) {
      final ox = cos[i] * r, oy = sin[i] * r;
      circle.addAll([-ox, oy, -ox, -oy]);
    }
    for (var i = 0; i <= divisions; i++) {
      final ox = cos[i] * r, oy = sin[i] * r;
      circle.addAll([oy, ox, oy, -ox]);
    }
  } else {
    circle.addAll([-r, -r, r, -r, -r, r, r, r]);
  }
  final perDot = circle.length;
  final count = points.length ~/ 2;
  final out = Float64List(count * (perDot + 4) - 4);
  var o = 0;
  for (var p = 0; p < count; p++) {
    final x = points[p * 2], y = points[p * 2 + 1];
    if (p > 0) {
      // The last vertex again, then this dot's first, joining the strips.
      out[o] = out[o - 2];
      out[o + 1] = out[o - 1];
      out[o + 2] = x + circle[0];
      out[o + 3] = y + circle[1];
      o += 4;
    }
    for (var i = 0; i < perDot; i += 2) {
      out[o++] = x + circle[i];
      out[o++] = y + circle[i + 1];
    }
  }
  return out;
}

/// The outline of a stroke [strokeContours] lays down: the edges along its
/// sides, around its caps and around the outside of its joins.
///
/// Edges that follow one another share a point. On the inside of a join the
/// two sides cross within the stroke, so there each ends at a point of its
/// own.
final class StrokeOutline {
  /// The (x, y) of each point.
  final List<double> points = [];

  /// The two points of each edge.
  final List<int> edges = [];

  /// The (x, y) of each edge's unit normal, pointing out of the stroke.
  final List<double> normals = [];

  int _point(double x, double y) {
    points
      ..add(x)
      ..add(y);
    return points.length ~/ 2 - 1;
  }

  // The point at (x, y): [last] when that is where it is, or a new one.
  int _pointAfter(int last, double x, double y) =>
      points[last * 2] == x && points[last * 2 + 1] == y ? last : _point(x, y);

  // An edge between points [a] and [b], its normal facing away from
  // (fromX, fromY). Nothing when the two are at one place.
  void _edge(int a, int b, double fromX, double fromY) {
    final ax = points[a * 2], ay = points[a * 2 + 1];
    final ex = points[b * 2] - ax, ey = points[b * 2 + 1] - ay;
    final length = math.sqrt(ex * ex + ey * ey);
    if (length == 0) return;
    var nx = ey / length, ny = -ex / length;
    if ((ax + ex / 2 - fromX) * nx + (ay + ey / 2 - fromY) * ny < 0) {
      nx = -nx;
      ny = -ny;
    }
    edges
      ..add(a)
      ..add(b);
    normals
      ..add(nx)
      ..add(ny);
  }

  // Makes every edge that ends at point [from] end at [to].
  void _merge(int from, int to) {
    if (from == to) return;
    for (var i = 0; i < edges.length; i++) {
      if (edges[i] == from) edges[i] = to;
    }
  }
}

/// The triangle strip covering the stroked outline of [contours],
/// generated the way Flutter's canvas strokes a path (Impeller's
/// StrokePathSegmentReceiver in entity/geometry/stroke_path_geometry.cc),
/// vertex for vertex, so the same samples are covered under multisampling.
///
/// A contour that is a single point draws a dot, as a zero-length path
/// segment does. [scale] is the largest basis length of the device
/// transform, which sets how finely curves, round joins and caps are
/// divided and which joins are too small to draw. [width] must already be
/// widened to at least one device pixel.
///
/// The strip overlaps itself at joins and caps, so a translucent stroke
/// must cover each sample once, as Flutter's canvas does with its depth
/// test. Consecutive contours are bridged by degenerate triangles.
///
/// [outline], when given, takes the stroke's outline.
Float64List strokeContours(
  List<PathContour> contours, {
  required double width,
  required StrokeJoin2D join,
  required StrokeCap2D cap,
  required double miterLimit,
  required double scale,
  StrokeOutline? outline,
}) {
  final stroker = _Stroker(width / 2, join, cap, miterLimit, scale)
    .._outline = outline;
  for (final contour in contours) {
    stroker.contour(contour);
  }
  return Float64List.sublistView(stroker._out, 0, stroker._length);
}

/// [strokeContours] for polylines: each of [contours] holds a polyline's
/// (x, y) pairs, and [closed] says per contour whether it closes back to
/// its start.
Float64List strokePolylines(
  List<Float64List> contours,
  List<bool> closed, {
  required double width,
  required StrokeJoin2D join,
  required StrokeCap2D cap,
  required double miterLimit,
  required double scale,
}) => strokeContours(
  [
    for (var c = 0; c < contours.length; c++)
      PathContour(
        contours[c],
        List.filled(contours[c].length ~/ 2 - 1, PathVerb.line),
        Float64List(0),
        closed: closed[c],
      ),
  ],
  width: width,
  join: join,
  cap: cap,
  miterLimit: miterLimit,
  scale: scale,
);

final class _Stroker {
  _Stroker(this._half, this._join, this._cap, double miterLimit, this._scale)
    : _maxJoinCosine = _maximumJoinCosine(_scale, _half),
      _minMiterCosine = _minimumMiterCosine(miterLimit) {
    final divisions = quadrantDivisions(_scale * _half);
    final step = math.pi / 2 / divisions;
    _cos = Float64List(divisions + 1);
    _sin = Float64List(divisions + 1);
    _cos[0] = 1;
    for (var i = 1; i < divisions; i++) {
      _cos[i] = math.cos(i * step);
      _sin[i] = math.sin(i * step);
    }
    _sin[divisions] = 1;
  }

  final double _half;
  final double _scale;
  final StrokeJoin2D _join;
  final StrokeCap2D _cap;
  final double _maxJoinCosine;
  final double _minMiterCosine;
  late final Float64List _cos;
  late final Float64List _sin;

  Float64List _out = Float64List(256);
  int _length = 0;

  // Where the outline goes, with its points at the plus and minus corners
  // of the latest pair and of the contour's opening pair.
  StrokeOutline? _outline;
  int _plus = -1, _minus = -1, _firstPlus = -1, _firstMinus = -1;

  // Starts the outline's two sides at the pair at (x, y) offset by
  // (ox, oy).
  void _openSides(double x, double y, double ox, double oy) {
    final o = _outline;
    if (o == null) return;
    _firstPlus = _plus = o._point(x + ox, y + oy);
    _firstMinus = _minus = o._point(x - ox, y - oy);
  }

  // Runs the outline's two sides on to the pair at (x, y) offset by
  // (ox, oy).
  void _advanceSides(double x, double y, double ox, double oy) {
    final o = _outline;
    if (o == null) return;
    final p = o.points;
    final fromX = (p[_plus * 2] + p[_minus * 2]) / 2;
    final fromY = (p[_plus * 2 + 1] + p[_minus * 2 + 1]) / 2;
    final plus = o._pointAfter(_plus, x + ox, y + oy);
    final minus = o._pointAfter(_minus, x - ox, y - oy);
    o
      .._edge(_plus, plus, fromX, fromY)
      .._edge(_minus, minus, fromX, fromY);
    _plus = plus;
    _minus = minus;
  }

  // The outline of a cap at (x, y) on the latest pair, as [_addCap] draws
  // it.
  void _capOutline(
    StrokeCap2D cap,
    double x,
    double y,
    double ox,
    double oy,
    bool start,
  ) {
    final o = _outline;
    if (o == null) return;
    // Along the direction the cap reaches in.
    final ax = start ? -oy : oy, ay = start ? ox : -ox;
    // Behind the pair, which every edge of the cap faces away from.
    final fromX = x - ax, fromY = y - ay;
    switch (cap) {
      case StrokeCap2D.butt:
        o._edge(_plus, _minus, fromX, fromY);
      case StrokeCap2D.round:
        var plus = _plus, minus = _minus;
        for (var i = 1; i < _cos.length - 1; i++) {
          final cx = x + ax * _sin[i], cy = y + ay * _sin[i];
          final nextPlus = o._point(cx + ox * _cos[i], cy + oy * _cos[i]);
          final nextMinus = o._point(cx - ox * _cos[i], cy - oy * _cos[i]);
          o
            .._edge(plus, nextPlus, fromX, fromY)
            .._edge(minus, nextMinus, fromX, fromY);
          plus = nextPlus;
          minus = nextMinus;
        }
        final tip = o._point(x + ax, y + ay);
        o
          .._edge(plus, tip, fromX, fromY)
          .._edge(minus, tip, fromX, fromY);
      case StrokeCap2D.square:
        final plus = o._point(x + ax + ox, y + ay + oy);
        final minus = o._point(x + ax - ox, y + ay - oy);
        o
          .._edge(_plus, plus, fromX, fromY)
          .._edge(_minus, minus, fromX, fromY)
          .._edge(plus, minus, fromX, fromY);
    }
  }

  // Perpendiculars point 90 degrees clockwise (y down) from the direction
  // of travel, stored as a unit direction; their length is always _half.
  double _originPx = 0, _originPy = 0;
  double _lastPx = 0, _lastPy = 0;
  double _lastX = 0, _lastY = 0;
  bool _hasPriorContour = false;
  bool _hasPriorSegment = false;
  bool _needsCap = false;

  // Half of the allowed distance between the ends of the perpendiculars.
  static const double _joinPixelThreshold = 0.25;

  // The cosine of the turn below which a join is worth drawing: the ends of
  // the two perpendiculars are more than half a pixel apart.
  static double _maximumJoinCosine(double scale, double half) {
    final hypotenuse = scale * half;
    if (hypotenuse <= _joinPixelThreshold) return -1.1;
    final bisector = math.sqrt(
      hypotenuse * hypotenuse - _joinPixelThreshold * _joinPixelThreshold,
    );
    final halfCosine = bisector / hypotenuse;
    return 2 * halfCosine * halfCosine - 1;
  }

  // The cosine of the turn below which a miter exceeds the limit.
  static double _minimumMiterCosine(double miterLimit) {
    if (miterLimit <= 1) return 1.1;
    final halfCosine = 1 / miterLimit;
    return 2 * halfCosine * halfCosine - 1;
  }

  void _vertex(double x, double y) {
    if (_length + 2 > _out.length) {
      final next = Float64List(_out.length * 2);
      next.setRange(0, _length, _out);
      _out = next;
    }
    _out[_length++] = x;
    _out[_length++] = y;
  }

  // The point plus and minus the offset.
  void _pair(double x, double y, double ox, double oy) {
    _vertex(x + ox, y + oy);
    _vertex(x - ox, y - oy);
  }

  void contour(PathContour contour) {
    final p = contour.points;
    if (p.isEmpty) return;
    final x0 = p[0], y0 = p[1];
    _begin(x0, y0, contour.closed);
    var cx = x0, cy = y0;
    var i = 2;
    var conic = 0;
    for (final verb in contour.verbs) {
      final n = verbPoints(verb) * 2;
      final x = p[i + n - 2], y = p[i + n - 1];
      final w = verb == PathVerb.conic ? contour.weights[conic++] : 1.0;
      // The engine's path pruner turns a curve whose control point sits on
      // an end, or a conic of weight zero, into a line.
      final asLine =
          verb == PathVerb.line ||
          (verb != PathVerb.cubic &&
              ((p[i] == cx && p[i + 1] == cy) ||
                  (p[i] == x && p[i + 1] == y) ||
                  w == 0));
      if (asLine) {
        if (x != cx || y != cy) _line(cx, cy, x, y);
      } else if (verb == PathVerb.conic && w == 1) {
        _curve(PathVerb.quad, Float64List.sublistView(p, i - 2, i + n), 1);
      } else {
        _curve(verb, Float64List.sublistView(p, i - 2, i + n), w);
      }
      cx = x;
      cy = y;
      i += n;
    }
    // A closed contour returns to its start.
    if (contour.closed && (cx != x0 || cy != y0)) _line(cx, cy, x0, y0);
    _end(x0, y0, contour.closed);
  }

  // ArcStrokeGeometry::Dispatch with StrokePathSegmentReceiver::RecordArc.
  void arc(CanvasArc arc) {
    final o = arc.oval;
    final cx = (o.left + o.right) / 2, cy = (o.top + o.bottom) / 2;
    final rx = o.width * 0.5, ry = o.height * 0.5;
    final steps = quadrantDivisions(_scale * math.max(rx, ry));
    final it = _arcIterations(arc, steps, simplify360: false);
    if (it == null) return;
    final sx = cx + it.startX * rx, sy = cy + it.startY * ry;
    _begin(sx, sy, arc.useCenter);
    // Perpendiculars point at the center, along the circle's normal even
    // for an oval.
    var ppx = -it.startX, ppy = -it.startY;
    _handlePreviousJoin(ppx, ppy);
    final (cos, sin) = _trigs(steps);
    for (final (ax, ay, from, to) in it.quadrants) {
      for (var j = from; j < to; j++) {
        final dx = ax * cos[j] - ay * sin[j], dy = ax * sin[j] + ay * cos[j];
        _curveSegment(ppx, ppy, cx + dx * rx, cy + dy * ry, -dx, -dy);
        ppx = -dx;
        ppy = -dy;
      }
    }
    final ex = cx + it.endX * rx, ey = cy + it.endY * ry;
    _curveSegment(ppx, ppy, ex, ey, -it.endX, -it.endY);
    _lastPx = -it.endX;
    _lastPy = -it.endY;
    _lastX = ex;
    _lastY = ey;
    if (arc.useCenter) {
      _line(ex, ey, cx, cy);
      _line(cx, cy, sx, sy);
    }
    _end(sx, sy, arc.useCenter);
  }

  void _begin(double x, double y, bool willBeClosed) {
    if (_hasPriorContour) {
      _vertex(_lastX, _lastY);
      _vertex(_lastX, _lastY);
      _vertex(x, y);
      _vertex(x, y);
    }
    _hasPriorContour = true;
    _hasPriorSegment = false;
    _needsCap = !willBeClosed;
    _lastX = x;
    _lastY = y;
  }

  void _line(double x1, double y1, double x2, double y2) {
    if (x1 == x2 && y1 == y2) return;
    var dx = x2 - x1, dy = y2 - y1;
    final length = math.sqrt(dx * dx + dy * dy);
    dx /= length;
    dy /= length;
    // The perpendicular of direction (dx, dy).
    final px = -dy, py = dx;
    _handlePreviousJoin(px, py);
    _pair(x2, y2, px * _half, py * _half);
    _advanceSides(x2, y2, px * _half, py * _half);
    _lastPx = px;
    _lastPy = py;
    _lastX = x2;
    _lastY = y2;
  }

  // A curve, whose points from its start are [c], divided by Wang's
  // formula at the scale magnified by half the stroke width (wide strokes
  // magnify the outer edge's curvature), with round joins between pieces
  // that turn by more than a round join's first step. Its opening and
  // closing perpendiculars follow the curve's own end tangents.
  void _curve(PathVerb verb, Float64List c, double w) {
    final last = c.length - 2;
    final x0 = c[0], y0 = c[1], x1 = c[last], y1 = c[last + 1];
    // The first control point that leaves the start, and the last that
    // leaves the end.
    var sdx = 0.0, sdy = 0.0, edx = 0.0, edy = 0.0;
    for (var k = 2; k <= last; k += 2) {
      sdx = c[k] - x0;
      sdy = c[k + 1] - y0;
      if (sdx != 0 || sdy != 0) break;
    }
    for (var k = last - 2; k >= 0; k -= 2) {
      edx = x1 - c[k];
      edy = y1 - c[k + 1];
      if (edx != 0 || edy != 0) break;
    }
    if ((sdx == 0 && sdy == 0) || (edx == 0 && edy == 0)) return;
    final sl = math.sqrt(sdx * sdx + sdy * sdy);
    final el = math.sqrt(edx * edx + edy * edy);
    final spx = -sdy / sl, spy = sdx / sl;
    final epx = -edy / el, epy = edx / el;
    _handlePreviousJoin(spx, spy);

    final count = curveSubdivisions(
      verb,
      c,
      w,
      _scale * math.max(1.0, _half),
    ).ceil();
    final at = Float64List(2);
    var prevX = x0, prevY = y0;
    var ppx = spx, ppy = spy;
    for (var i = 1; i < count; i++) {
      curvePoint(verb, c, w, i / count, at);
      var dx = at[0] - prevX, dy = at[1] - prevY;
      final length = math.sqrt(dx * dx + dy * dy);
      if (length == 0) {
        dx = 1;
        dy = 0;
      } else {
        dx /= length;
        dy /= length;
      }
      _curveSegment(ppx, ppy, at[0], at[1], -dy, dx);
      prevX = at[0];
      prevY = at[1];
      ppx = -dy;
      ppy = dx;
    }
    _curveSegment(ppx, ppy, x1, y1, epx, epy);
    _lastPx = epx;
    _lastPy = epy;
    _lastX = x1;
    _lastY = y1;
  }

  void _curveSegment(
    double oldX,
    double oldY,
    double x,
    double y,
    double newX,
    double newY,
  ) {
    if (oldX * newX + oldY * newY < _cos[1]) {
      _pair(x, y, oldX * _half, oldY * _half);
      _advanceSides(x, y, oldX * _half, oldY * _half);
      _addJoin(StrokeJoin2D.round, x, y, oldX, oldY, newX, newY);
    }
    _pair(x, y, newX * _half, newY * _half);
    _advanceSides(x, y, newX * _half, newY * _half);
  }

  void _end(double x, double y, bool withClose) {
    if (!_hasPriorSegment) {
      // A contour without length draws a cap box; a butt cap would draw
      // nothing, so it squares by convention.
      final cap = _cap == StrokeCap2D.butt ? StrokeCap2D.square : _cap;
      final ox = -_half, oy = 0.0;
      _addCap(cap, x, y, ox, oy, true);
      if (cap == StrokeCap2D.round) _pair(x, y, ox, oy);
      _addCap(cap, x, y, ox, oy, false);
      _openSides(x, y, ox, oy);
      _capOutline(cap, x, y, ox, oy, true);
      _capOutline(cap, x, y, ox, oy, false);
    } else if (withClose) {
      _addJoin(
        _join,
        x,
        y,
        _lastPx,
        _lastPy,
        _originPx,
        _originPy,
        closing: true,
      );
      _lastPx = _originPx;
      _lastPy = _originPy;
      _lastX = x;
      _lastY = y;
    } else {
      _addCap(_cap, _lastX, _lastY, _lastPx * _half, _lastPy * _half, false);
      _capOutline(
        _cap,
        _lastX,
        _lastY,
        _lastPx * _half,
        _lastPy * _half,
        false,
      );
    }
    _hasPriorSegment = false;
  }

  void _handlePreviousJoin(double px, double py) {
    if (_hasPriorSegment) {
      _addJoin(_join, _lastX, _lastY, _lastPx, _lastPy, px, py);
      return;
    }
    _hasPriorSegment = true;
    final ox = px * _half, oy = py * _half;
    if (_needsCap) _addCap(_cap, _lastX, _lastY, ox, oy, true);
    _pair(_lastX, _lastY, ox, oy);
    _openSides(_lastX, _lastY, ox, oy);
    if (_needsCap) _capOutline(_cap, _lastX, _lastY, ox, oy, true);
    _originPx = px;
    _originPy = py;
  }

  // A cap at a contour's end point (x, y). (ox, oy) is the perpendicular
  // at full half width. A starting cap comes before the first segment's
  // opening pair, which the caller appends; an ending cap follows the last
  // segment's closing pair.
  void _addCap(
    StrokeCap2D cap,
    double x,
    double y,
    double ox,
    double oy,
    bool start,
  ) {
    switch (cap) {
      case StrokeCap2D.butt:
        break;
      case StrokeCap2D.round:
        // Along the direction of travel.
        final ax = oy, ay = -ox;
        final last = _cos.length - 1;
        if (start) {
          _vertex(x - ax, y - ay);
          for (var i = last - 1; i > 0; i--) {
            _pair(
              x - ax * _sin[i],
              y - ay * _sin[i],
              ox * _cos[i],
              oy * _cos[i],
            );
          }
        } else {
          for (var i = 1; i < last; i++) {
            _pair(
              x + ax * _sin[i],
              y + ay * _sin[i],
              ox * _cos[i],
              oy * _cos[i],
            );
          }
          _vertex(x + ax, y + ay);
        }
      case StrokeCap2D.square:
        final ax = oy, ay = -ox;
        if (start) {
          _pair(x - ax, y - ay, ox, oy);
        } else {
          _pair(x + ax, y + ay, ox, oy);
        }
    }
  }

  // A join at (x, y) from the old perpendicular direction to the new one,
  // ending with the new segment's opening pair. [closing] joins a closed
  // contour's end back to its opening pair.
  void _addJoin(
    StrokeJoin2D join,
    double x,
    double y,
    double oldX,
    double oldY,
    double newX,
    double newY, {
    bool closing = false,
  }) {
    final cosine = oldX * newX + oldY * newY;
    final o = _outline;
    // Perpendiculars closer than the threshold need no join, nor even the
    // new segment's opening pair.
    if (cosine >= _maxJoinCosine) {
      if (o != null && closing) {
        // The sides run on into the opening pair, which is at most half a
        // pixel off.
        final p = o.points;
        for (final (last, first) in [
          (_plus, _firstPlus),
          (_minus, _firstMinus),
        ]) {
          if (p[last * 2] == p[first * 2] &&
              p[last * 2 + 1] == p[first * 2 + 1]) {
            o._merge(last, first);
          } else {
            o._edge(last, first, x, y);
          }
        }
      }
      return;
    }
    final half = _half;
    // The outline's points at the new pair, and the side the join is
    // outside of. Inside it the old side and the new each end where they
    // are, since they cross within the stroke.
    var plus = _firstPlus, minus = _firstMinus;
    if (o != null && !closing) {
      plus = o._point(x + newX * half, y + newY * half);
      minus = o._point(x - newX * half, y - newY * half);
    }
    final plusOutside = oldX * newY - oldY * newX < 0;
    void bevel() => plusOutside
        ? o?._edge(_plus, plus, x, y)
        : o?._edge(_minus, minus, x, y);
    switch (join) {
      case StrokeJoin2D.bevel:
        bevel();
      case StrokeJoin2D.miter:
        if (cosine >= _minMiterCosine) {
          final mx = (oldX * half + newX * half) / (cosine + 1);
          final my = (oldY * half + newY * half) / (cosine + 1);
          if (plusOutside) {
            _vertex(x + mx, y + my);
          } else {
            _vertex(x - mx, y - my);
          }
          if (o != null) {
            final tip = plusOutside
                ? o._point(x + mx, y + my)
                : o._point(x - mx, y - my);
            o
              .._edge(plusOutside ? _plus : _minus, tip, x, y)
              .._edge(tip, plusOutside ? plus : minus, x, y);
          }
        } else {
          bevel();
        }
      case StrokeJoin2D.round:
        _roundJoin(x, y, oldX, oldY, newX, newY, cosine, plus, minus);
    }
    // Every join ends with the new segment's opening pair, which is also
    // the whole of a bevel.
    _pair(x, y, newX * half, newY * half);
    _plus = plus;
    _minus = minus;
  }

  void _roundJoin(
    double x,
    double y,
    double oldX,
    double oldY,
    double newX,
    double newY,
    double cosine,
    int plus,
    int minus,
  ) {
    final half = _half;
    final o = _outline;
    // A turn within the first division needs only the bevel.
    if (cosine >= _cos[1]) {
      oldX * newY - oldY * newX < 0
          ? o?._edge(_plus, plus, x, y)
          : o?._edge(_minus, minus, x, y);
      return;
    }
    if (cosine < -_cos[1]) {
      // Nearly a reversal, which a round cap covers faster and without the
      // instability of nearly opposite vectors.
      _addCap(StrokeCap2D.round, x, y, oldX * half, oldY * half, false);
      _capOutline(StrokeCap2D.round, x, y, oldX * half, oldY * half, false);
      return;
    }
    // Fill clockwise from one vector to the other.
    double fromX, fromY, toX, toY;
    final crossed = oldX * newY - oldY * newX <= 0;
    if (!crossed) {
      // A clockwise turn fills the back side, from -old to -new.
      fromX = -oldX * half;
      fromY = -oldY * half;
      toX = -newX * half;
      toY = -newY * half;
    } else {
      // A counterclockwise turn fills from new to old, crossing back and
      // forth between the boxes.
      fromX = newX * half;
      fromY = newY * half;
      toX = oldX * half;
      toY = oldY * half;
    }
    if (crossed) _vertex(x + fromX, y + fromY);
    // The outline runs round the arc from the point at its from vector.
    var arc = crossed ? plus : _minus;
    void arcTo(double px, double py) {
      if (o == null) return;
      final next = o._point(x + px, y + py);
      o._edge(arc, next, x, y);
      arc = next;
    }

    // Visit the center every other edge vertex, a corrugated strip.
    var visitCenter = false;
    final midX = fromX + toX, midY = fromY + toY;
    var end = _cos.length - 1;
    for (var i = 1; i < end; i++) {
      final c = _cos[i], s = _sin[i];
      final px = fromX * c - fromY * s;
      final py = fromX * s + fromY * c;
      if (px * midY - py * midX <= 0) {
        // Past the halfway vector; trace back from the end vector.
        end = i;
        break;
      }
      if (visitCenter) {
        _vertex(x, y);
        visitCenter = false;
      } else {
        visitCenter = true;
      }
      _vertex(x + px, y + py);
      arcTo(px, py);
    }
    while (--end > 0) {
      // Rotate the end vector back by the division's angle.
      final c = _cos[end], s = -_sin[end];
      final px = toX * c - toY * s;
      final py = toX * s + toY * c;
      if (visitCenter) {
        _vertex(x, y);
        visitCenter = false;
      } else {
        visitCenter = true;
      }
      _vertex(x + px, y + py);
      arcTo(px, py);
    }
    if (crossed) _vertex(x + toX, y + toY);
    o?._edge(arc, crossed ? _plus : minus, x, y);
  }
}
