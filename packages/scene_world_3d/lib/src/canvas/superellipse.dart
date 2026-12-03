// The parameters Flutter's canvas computes for a rounded superellipse,
// ported from Impeller's
// RoundSuperellipseParam (impeller/geometry/round_superellipse_param.cc), so
// the shape shader's distance field matches its edges.

import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_world_3d/src/canvas/curve_recovery.dart' show PathVerb;
import 'package:scene_world_3d/src/canvas/quad_records.dart'
    show CanvasShapeType;
import 'package:scene_world_3d/src/canvas/path_contours.dart' show PathContour;
import 'package:scene_core/src/base/geometry.dart';

// Corners with smaller radii are sharp (kEhCloseEnough).
const double _closeEnough = 1e-3;

// 1 - cos(pi / 4), how far the circular arc's middle sits inside the
// corner (kGapFactor).
const double _gapFactor = 0.29289321881;

// The precomputed n and 1 / (1 - xJ / a) per ratio of the half size to the
// radius (kPrecomputedVariables).
const List<(double, double)> _precomputed = [
  (2.00000000, 1.13276676), // ratio 2.00
  (2.18349805, 1.20311921), // 2.10
  (2.33888662, 1.28698796), // 2.20
  (2.48660575, 1.36351941), // 2.30
  (2.62226596, 1.44717976), // 2.40
  (2.75148990, 1.53385819), // 2.50
  (3.36298265, 1.98288283), // 3.00
  (4.08649929, 2.23811846), // 3.50
  (4.85481134, 2.47563463), // 4.00
  (5.62945551, 2.72948597), // 4.50
  (6.43023796, 2.98020421), // 5.00
];

// ComputeNAndXj: the superellipse degree and xJ / a for [ratio].
(double, double) _nAndXj(double ratio) {
  const minRatio = 2.0, firstMax = 2.5, secondMax = 5.0;
  final last = _precomputed.last;
  if (ratio > secondMax) {
    final n = 1.559599389 * (ratio - secondMax) + last.$1;
    final kxj = 0.522807185 * (ratio - secondMax) + last.$2;
    return (n, 1 - 1 / kxj);
  }
  ratio = ratio.clamp(minRatio, secondMax);
  final steps = ratio < firstMax
      ? (ratio - minRatio) * 10
      : (ratio - firstMax) * 2 + 6 - 1;
  final left = steps.floor().clamp(0, _precomputed.length - 2);
  final frac = steps - left;
  final a = _precomputed[left], b = _precomputed[left + 1];
  final n = (1 - frac) * a.$1 + frac * b.$1;
  final kxj = (1 - frac) * a.$2 + frac * b.$2;
  return (n, 1 - 1 / kxj);
}

// One octant of a square-like rounded superellipse of half size [a]
// (ComputeOctant): its degree, where the superellipse meets the corner
// circle (J), the circle's center, angular span and radius.
final class _Octant {
  _Octant(this.offsetX, this.offsetY, this.a, double radius) {
    if (radius <= _closeEnough) {
      jx = a;
      jy = a;
      return;
    }
    final ratio = a * 2 / radius;
    final g = _gapFactor * radius;
    final (n, xjOverA) = _nAndXj(ratio);
    this.n = n;
    maxTheta = math.asin(math.pow(xjOverA, n / 2).toDouble());
    jx = xjOverA * a;
    jy = math.pow(1 - math.pow(xjOverA, n), 1 / n) * a;
    final tanPhiJ = math.pow(jx / jy, n - 1);
    final d = (jx - tanPhiJ * jy) / (1 - tanPhiJ);
    circleRadius = (a - d - g) * math.sqrt2;
    // FindCircleCenter from J to M.
    final mx = a - g, my = a - g;
    final abx = mx - jx, aby = my - jy;
    final length = math.sqrt(abx * abx + aby * aby);
    final cm = math.sqrt(circleRadius * circleRadius - length * length / 4);
    centerX = (jx + mx) / 2 + cm * aby / length;
    centerY = (jy + my) / 2 - cm * abx / length;
    // The angle from M to J around the center.
    final ux = mx - centerX, uy = my - centerY;
    final vx = jx - centerX, vy = jy - centerY;
    span = math.atan2(ux * vy - uy * vx, ux * vx + uy * vy);
  }

  final double offsetX, offsetY, a;
  double n = 0;
  double maxTheta = 0;
  late double jx, jy;
  double centerX = 0, centerY = 0, span = 0, circleRadius = 0;
}

// A quadrant of a rounded superellipse (RoundSuperellipseParam::Quadrant):
// its two octants, and the signed scale and offset mapping their normalized
// frame onto the shape.
typedef _Quadrant = ({
  _Octant top,
  _Octant right,
  double sx,
  double sy,
  double ox,
  double oy,
});

// ComputeQuadrant: the quadrant around ([cx], [cy]) out to its corner at
// ([cornerX], [cornerY]) with radii [rx] by [ry], whose signs stand in where
// the corner meets the center.
_Quadrant _computeQuadrant(
  double cx,
  double cy,
  double cornerX,
  double cornerY,
  double rx,
  double ry,
  double signX,
  double signY,
) {
  final vx = cornerX - cx, vy = cornerY - cy;
  final radiusX = math.min(rx.abs(), vx.abs());
  final radiusY = math.min(ry.abs(), vy.abs());
  final norm = math.min(radiusX, radiusY);
  final fx = norm == 0 ? 1.0 : radiusX / norm;
  final fy = norm == 0 ? 1.0 : radiusY / norm;
  final nx = vx.abs() / fx, ny = vy.abs() / fy;
  final c = nx - ny;
  return (
    top: _Octant(0, -c, nx, norm),
    right: _Octant(c, 0, ny, norm),
    sx: nx == 0 ? signX : vx / nx,
    sy: ny == 0 ? signY : vy / ny,
    ox: cx,
    oy: cy,
  );
}

// Split: the point dividing [left] to [right] in the ratio of the radii at
// each end.
double _split(double left, double right, double ratioLeft, double ratioRight) {
  if (ratioLeft == 0 && ratioRight == 0) return (left + right) / 2;
  // Exact at a sharp corner, whose quadrant then has no width to round
  // into a stray segment.
  if (ratioLeft == 0) return left;
  if (ratioRight == 0) return right;
  return (left * ratioRight + right * ratioLeft) / (ratioLeft + ratioRight);
}

// The radii of [rse] as Flutter's canvas holds them (RoundingRadii::Scaled):
// empty corners zeroed, then all scaled down together until adjacent ones
// fit the side between them. Top left, top right, bottom right, bottom left,
// each (x, y).
List<(double, double)> _scaledRadii(ui.RSuperellipse rse) {
  (double, double) corner(double x, double y) =>
      x <= 0 || y <= 0 ? (0.0, 0.0) : (x, y);
  final r = [
    corner(rse.tlRadiusX, rse.tlRadiusY),
    corner(rse.trRadiusX, rse.trRadiusY),
    corner(rse.brRadiusX, rse.brRadiusY),
    corner(rse.blRadiusX, rse.blRadiusY),
  ];
  final w = rse.outerRect.width.abs(), h = rse.outerRect.height.abs();
  var scale = 1.0;
  void fit(double a, double b, double size) {
    if (a + b > size && a + b > 0) scale = math.min(scale, size / (a + b));
  }

  fit(r[0].$1, r[1].$1, w);
  fit(r[3].$1, r[2].$1, w);
  fit(r[0].$2, r[3].$2, h);
  fit(r[1].$2, r[2].$2, h);
  return [for (final (x, y) in r) (x * scale, y * scale)];
}

// The quadrants of [rse] in path order, each with whether it runs reversed
// and the mirror it is drawn under (RoundSuperellipseParam::MakeBoundsRadii
// and Dispatch): one top right quadrant mirrored around when every corner
// is the same, else four of their own. Also each side's split between
// quadrants, as (top, bottom, left, right).
({
  bool mirrored,
  List<(_Quadrant, bool, double, double)> quadrants,
  (double, double, double, double) splits,
})
_quadrants(ui.RSuperellipse rse) {
  final rect = rse.outerRect;
  final l = math.min(rect.left, rect.right),
      r = math.max(rect.left, rect.right);
  final t = math.min(rect.top, rect.bottom),
      b = math.max(rect.top, rect.bottom);
  final radii = _scaledRadii(rse);
  final [tl, tr, br, bl] = radii;
  final same = radii.every((c) => c == tl) && tl.$1 > 0;
  if (same) {
    final q = _computeQuadrant(
      (l + r) / 2,
      (t + b) / 2,
      r,
      t,
      tr.$1,
      tr.$2,
      -1,
      1,
    );
    final cx = (l + r) / 2, cy = (t + b) / 2;
    return (
      mirrored: true,
      splits: (cx, cx, cy, cy),
      quadrants: [
        (q, false, 1, 1),
        (q, true, 1, -1),
        (q, false, -1, -1),
        (q, true, -1, 1),
      ],
    );
  }
  final top = _split(l, r, tl.$1, tr.$1);
  final right = _split(t, b, tr.$2, br.$2);
  final bottom = _split(l, r, bl.$1, br.$1);
  final left = _split(t, b, tl.$2, bl.$2);
  return (
    mirrored: false,
    splits: (top, bottom, left, right),
    quadrants: [
      (_computeQuadrant(top, right, r, t, tr.$1, tr.$2, 1, -1), false, 1, 1),
      (_computeQuadrant(bottom, right, r, b, br.$1, br.$2, 1, 1), true, 1, 1),
      (_computeQuadrant(bottom, left, l, b, bl.$1, bl.$2, -1, 1), false, 1, 1),
      (_computeQuadrant(top, left, l, t, tl.$1, tl.$2, -1, -1), true, 1, 1),
    ],
  );
}

/// The shape shader's parameters for a rounded superellipse [halfWidth] by
/// [halfHeight] with a circular [radius] at every corner, its top right
/// quadrant as Flutter's canvas computes it: the degree, circle radius,
/// circle span and circle center of the top octant, then the same for the
/// right one, as (radii, then the rest) for the record.
@internal
({Float64List radii, Float64List rest}) superellipseParameters(
  double halfWidth,
  double halfHeight,
  double radius,
) {
  final (:top, :right, sx: _, sy: _, ox: _, oy: _) = _computeQuadrant(
    0,
    0,
    halfWidth,
    -halfHeight,
    radius,
    radius,
    -1,
    1,
  );
  return (
    // Circle radii, then degrees, as the shader reads v_radii.
    radii: Float64List.fromList([
      top.circleRadius,
      right.circleRadius,
      top.n,
      right.n,
    ]),
    // Spans, the top circle's center, the right circle's center.
    rest: Float64List.fromList([
      top.span,
      right.span,
      top.centerX,
      top.centerY,
      right.centerX,
      right.centerY,
      0,
      0,
    ]),
  );
}

/// The shape shader's parameters for each quadrant of [rse] drawn as a
/// [CanvasShapeType.superellipseQuadrant] (Flutter's canvas fills one whose
/// corners differ this way where it draws distance fields, in
/// ComplexRoundedSuperellipseContents), in the shader's order: bottom
/// right, top right, bottom left, top left. Each holds its corner circles'
/// radii and degrees (radii), their spans and centers then its octants'
/// axis lengths (rest), and every side's split between quadrants from the
/// center, as (top, bottom, left, right) (splits).
@internal
List<({Float64List radii, Float64List rest, Float64List splits})>
superellipseQuadrantParameters(ui.RSuperellipse rse) {
  final (mirrored: _, :quadrants, :splits) = _quadrants(rse);
  final center = rse.outerRect.center;
  final (top, bottom, left, right) = splits;
  final relative = Float64List.fromList([
    top - center.dx,
    bottom - center.dx,
    left - center.dy,
    right - center.dy,
  ]);
  // Path order is top right, bottom right, bottom left, top left.
  final byIndex = [
    quadrants[1].$1,
    quadrants[0].$1,
    quadrants[2].$1,
    quadrants[3].$1,
  ];
  return [
    for (final q in byIndex)
      (
        radii: Float64List.fromList([
          q.top.circleRadius,
          q.right.circleRadius,
          q.top.n,
          q.right.n,
        ]),
        rest: Float64List.fromList([
          q.top.span,
          q.right.span,
          q.top.centerX,
          q.top.centerY,
          q.right.centerX,
          q.right.centerY,
          q.top.a,
          q.right.a,
        ]),
        splits: relative,
      ),
  ];
}

/// The closed contour of a rounded superellipse centered at ([cx], [cy])
/// with half size [halfWidth] by [halfHeight] and a circular [radius], as
/// Flutter's canvas builds its path (RoundSuperellipseParam::Dispatch):
/// per octant two conics along the superellipse and a cubic along the
/// corner circle.
@internal
PathContour superellipseContour(
  double cx,
  double cy,
  double halfWidth,
  double halfHeight,
  double radius,
) => superellipseContourOf(
  ui.RSuperellipse.fromRectAndRadius(
    ui.Rect.fromCenter(
      center: ui.Offset(cx, cy),
      width: halfWidth * 2,
      height: halfHeight * 2,
    ),
    ui.Radius.circular(radius),
  ),
);

/// The closed contour of [rse] as Flutter's canvas builds its path
/// (RoundSuperellipseParam::Dispatch), corners even or not.
@internal
PathContour superellipseContourOf(ui.RSuperellipse rse) {
  final quadrants = _quadrants(rse).quadrants;
  final first = quadrants.first.$1;
  final points = <double>[];
  final verbs = <PathVerb>[];
  final weights = <double>[];
  final startX = first.ox + first.sx * (first.top.offsetX + 0);
  final startY = first.oy + first.sy * (first.top.offsetY + first.top.a);
  points.addAll([startX, startY]);

  // AddQuadrant, its points mapped by the quadrant's scale and offset under
  // the mirror ([kx], [ky]).
  void quadrant(_Quadrant q, bool reverse, double kx, double ky) {
    final top = q.top, right = q.right;
    double mapX(double x) => q.ox + q.sx * kx * x;
    double mapY(double y) => q.oy + q.sy * ky * y;
    void line(double x, double y) {
      verbs.add(PathVerb.line);
      points.addAll([mapX(x), mapY(y)]);
    }

    if (top.n < 2 || right.n < 2) {
      line(top.offsetX + top.a, top.offsetY + top.a);
      if (!reverse) {
        line(right.offsetX + right.a, right.offsetY);
      } else {
        line(top.offsetX, top.offsetY + top.a);
      }
      return;
    }
    // AddOctant: an octant's own points, flipped across y = x when [flip],
    // moved by its offset, then mapped.
    void octant(_Octant o, bool reverse, bool flip) {
      (double, double) at(double x, double y) {
        if (flip) (x, y) = (y, x);
        return (mapX(o.offsetX + x), mapY(o.offsetY + y));
      }

      void conic(double cx1, double cy1, double x, double y, double w) {
        final (px, py) = at(cx1, cy1);
        final (qx, qy) = at(x, y);
        verbs.add(PathVerb.conic);
        weights.add(w);
        points.addAll([px, py, qx, qy]);
      }

      void cubic(
        double c1x,
        double c1y,
        double c2x,
        double c2y,
        double x,
        double y,
      ) {
        final (ax, ay) = at(c1x, c1y);
        final (bx, by) = at(c2x, c2y);
        final (qx, qy) = at(x, y);
        verbs.add(PathVerb.cubic);
        points.addAll([ax, ay, bx, by, qx, qy]);
      }

      // CircularArcPoints.
      final svx = o.jx - o.centerX, svy = o.jy - o.centerY;
      final cosA = math.cos(-o.span), sinA = math.sin(-o.span);
      final evx = svx * cosA - svy * sinA, evy = svx * sinA + svy * cosA;
      final endX = o.centerX + evx, endY = o.centerY + evy;
      final sLen = math.sqrt(svx * svx + svy * svy);
      final eLen = math.sqrt(evx * evx + evy * evy);
      final stx = svy / sLen, sty = -svx / sLen;
      final etx = -evy / eLen, ety = evx / eLen;
      final factor = math.tan(o.span / 4) * 4 / 3;
      final circle = [
        o.jx,
        o.jy,
        o.jx + stx * factor * sLen,
        o.jy + sty * factor * sLen,
        endX + etx * factor * sLen,
        endY + ety * factor * sLen,
        endX,
        endY,
      ];
      // SuperellipseArcPoints: conics A to H and H to J.
      final (w1, w2, yHOverA) = _bezierFactors(o.n, o.jx / o.a, o.jy / o.a);
      final hx = math.pow(1 - math.pow(yHOverA, o.n), 1 / o.n) * o.a;
      final hy = yHOverA * o.a;
      final ax = 0.0, ay = o.a;
      const kA = 0.0;
      final kJ = -math.pow(o.jx / o.jy, o.n - 1).toDouble();
      final kH = -math.pow(hx / hy, o.n - 1).toDouble();
      final (c1x, c1y) = _intersection(ax, ay, kA, hx, hy, kH);
      final (c2x, c2y) = _intersection(hx, hy, kH, o.jx, o.jy, kJ);
      if (!reverse) {
        conic(c1x, c1y, hx, hy, w1);
        conic(c2x, c2y, o.jx, o.jy, w2);
        cubic(circle[2], circle[3], circle[4], circle[5], circle[6], circle[7]);
      } else {
        cubic(circle[4], circle[5], circle[2], circle[3], circle[0], circle[1]);
        conic(c2x, c2y, hx, hy, w2);
        conic(c1x, c1y, ax, ay, w1);
      }
    }

    if (!reverse) {
      octant(top, false, false);
      octant(right, true, true);
    } else {
      octant(right, false, true);
      octant(top, true, false);
    }
  }

  for (final (q, reverse, kx, ky) in quadrants) {
    quadrant(q, reverse, kx, ky);
  }
  // The closing line back to the start, when the curves end elsewhere.
  final lastX = points[points.length - 2], lastY = points[points.length - 1];
  if (lastX != startX || lastY != startY) {
    verbs.add(PathVerb.line);
    points.addAll([startX, startY]);
  }
  return PathContour(
    Float64List.fromList(points),
    verbs,
    Float64List.fromList(weights),
    closed: true,
  );
}

// SuperellipseBezierFactors: the two conic weights and where H splits
// them, as a fraction of a.
(double, double, double) _bezierFactors(
  double n,
  double xjOverA,
  double yjOverA,
) {
  const table = [
    (0.7078, 8.3194), // n 2
    (0.7895, 2.4523),
    (0.8379, 1.8528),
    (0.8701, 1.6891),
    (0.8932, 1.5806),
    (0.9107, 1.5043),
    (0.9244, 1.4470),
    (0.9355, 1.4037),
    (0.9448, 1.3701),
    (0.9526, 1.3431),
    (0.9594, 1.3212),
    (0.9653, 1.3032),
    (0.9705, 1.2880), // n 14
  ];
  final maxN = 2.0 + (table.length - 1);
  if (n >= maxN) n = maxN;
  final steps = ((n - 2) / 1).clamp(0.0, table.length - 1.0);
  final left = steps.floor().clamp(0, table.length - 2);
  final frac = steps - left;
  final w1 =
      (1 - frac) * table[left].$1 + frac * table[left + 1].$1 * math.sqrt(n);
  final w2 = (1 - frac) * table[left].$2 + frac * table[left + 1].$2 * xjOverA;
  final proportion = math.sqrt(n);
  final yH = (proportion + yjOverA) / (proportion + 1);
  return (w1, w2, yH);
}

// Intersection: where the lines through (x1, y1) with slope k1 and through
// (x2, y2) with slope k2 cross, or the middle when they are parallel.
(double, double) _intersection(
  double x1,
  double y1,
  double k1,
  double x2,
  double y2,
  double k2,
) {
  if ((k1 - k2).abs() < _closeEnough) return ((x1 + x2) / 2, (y1 + y2) / 2);
  final x = (k1 * x1 - k2 * x2 + y2 - y1) / (k1 - k2);
  return (x, k1 * (x - x1) + y1);
}

// The engine's float arithmetic where its sampling loops step.
final Float32List _float = Float32List(1);
double _f(double v) {
  _float[0] = v;
  return _float[0];
}

// CalculateStep: the angle between samples, a sample a pixel along the
// shorter side at most, and at least 40 a quadrant.
double _step(double minDimension, double fullAngle) {
  const minAngleStep = math.pi / 2 / 40;
  final points = minDimension.ceil();
  return math.min(minAngleStep, _f(fullAngle / points));
}

// DrawQuadrant: [q]'s octants sampled along the superellipse and the corner
// circle, from the top axis to the right one, moved to ([ox], [oy]).
List<double> _sampleQuadrant(_Quadrant q, double ox, double oy) {
  final out = <double>[];
  void octant(_Octant o, bool reverseAndFlip) {
    void add(double x, double y) {
      if (reverseAndFlip) (x, y) = (y, x);
      out
        ..add(ox + q.sx * (o.offsetX + x))
        ..add(oy + q.sy * (o.offsetY + y));
    }

    if (o.n < 2) {
      add(o.a, o.a);
      return;
    }
    // DrawSuperellipsoidArc.
    void superellipse(bool reverse) {
      final n = o.n, a = o.a, maxTheta = o.maxTheta;
      var angle = reverse ? maxTheta : 0.0;
      final step =
          (reverse ? -1 : 1) *
          _step(a - a * math.pow(math.cos(maxTheta).abs(), 2 / n), maxTheta);
      final end = reverse ? 0.0 : maxTheta;
      while ((angle < end) != reverse) {
        add(
          a * math.pow(math.sin(angle).abs(), 2 / n),
          a * math.pow(math.cos(angle).abs(), 2 / n),
        );
        angle = _f(angle + step);
      }
    }

    // DrawCircularArc around the corner circle's center.
    void circle(bool reverse) {
      final sx0 = o.jx - o.centerX, sy0 = o.jy - o.centerY;
      final ec = math.cos(-o.span), es = math.sin(-o.span);
      final endY = sx0 * es + sy0 * ec;
      var angle = reverse ? o.span : 0.0;
      final step = (reverse ? -1 : 1) * _step((sy0 - endY).abs(), o.span);
      final endAngle = reverse ? 0.0 : o.span;
      while ((angle < endAngle) != reverse) {
        final c = math.cos(-angle), sn = math.sin(-angle);
        add(o.centerX + sx0 * c - sy0 * sn, o.centerY + sx0 * sn + sy0 * c);
        angle = _f(angle + step);
      }
    }

    if (!reverseAndFlip) {
      superellipse(false);
      circle(false);
    } else {
      circle(true);
      superellipse(true);
      add(0, o.a);
    }
  }

  octant(q.top, false);
  octant(q.right, true);
  return out;
}

/// The triangle strip filling a rounded superellipse centered at ([cx],
/// [cy]) with half size [halfWidth] by [halfHeight] and a circular [radius],
/// as Flutter's canvas tessellates one where it draws no distance fields
/// (RoundSuperellipseGeometry).
@internal
Float64List superellipseFillStrip(
  double cx,
  double cy,
  double halfWidth,
  double halfHeight,
  double radius,
) => superellipseFillStripOf(
  ui.RSuperellipse.fromRectAndRadius(
    ui.Rect.fromCenter(
      center: ui.Offset(cx, cy),
      width: halfWidth * 2,
      height: halfHeight * 2,
    ),
    ui.Radius.circular(radius),
  ),
);

/// The triangle strip filling [rse] as Flutter's canvas tessellates one
/// where it draws no distance fields (RoundSuperellipseGeometry): each
/// quadrant's octants sampled along the superellipse and the corner circle,
/// the quadrants joined into one convex contour, and the contour zig-zagged
/// from its first point.
@internal
Float64List superellipseFillStripOf(ui.RSuperellipse rse) {
  final (:mirrored, :quadrants, splits: _) = _quadrants(rse);
  final contour = <double>[];
  if (mirrored) {
    // MirroredQuadrantRearranger: the quadrant from the top axis to the
    // right one, then mirrored down, left and up, each sharing its axis
    // point.
    final rect = rse.outerRect;
    final cx = rect.center.dx, cy = rect.center.dy;
    final q = _sampleQuadrant(quadrants.first.$1, 0, 0);
    final l = q.length ~/ 2;
    void point(int i, double mx, double my) => contour
      ..add(cx + q[i * 2] * mx)
      ..add(cy + q[i * 2 + 1] * my);
    for (var i = 0; i < l - 1; i++) {
      point(i, 1, 1);
    }
    for (var i = l - 1; i >= 1; i--) {
      point(i, 1, -1);
    }
    for (var i = 0; i < l - 1; i++) {
      point(i, -1, -1);
    }
    for (var i = l - 1; i >= 1; i--) {
      point(i, -1, 1);
    }
  } else {
    // UnevenQuadrantsRearranger: each quadrant sampled in place, every
    // other one reversed, each dropping the point the next one shares.
    for (var k = 0; k < 4; k++) {
      final q = quadrants[k].$1;
      final p = _sampleQuadrant(q, q.ox, q.oy);
      final l = p.length ~/ 2;
      if (k.isEven) {
        for (var i = 0; i < l - 1; i++) {
          contour
            ..add(p[i * 2])
            ..add(p[i * 2 + 1]);
        }
      } else {
        for (var i = l - 1; i >= 1; i--) {
          contour
            ..add(p[i * 2])
            ..add(p[i * 2 + 1]);
        }
      }
    }
  }
  // RearrangeIntoTriangleStrip.
  final count = contour.length ~/ 2;
  final out = Float64List(count * 2);
  var o = 0;
  void emit(int i) {
    out[o++] = contour[i * 2];
    out[o++] = contour[i * 2 + 1];
  }

  if (count == 0) return out;
  emit(0);
  var a = 1, b = count - 1;
  while (a < b) {
    emit(a++);
    emit(b--);
  }
  if (a == b) emit(b);
  return out;
}
