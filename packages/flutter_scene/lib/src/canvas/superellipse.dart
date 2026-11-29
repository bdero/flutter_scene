// The parameters Flutter's canvas computes for a rounded superellipse with
// one circular radius at every corner, ported from Impeller's
// RoundSuperellipseParam (impeller/geometry/round_superellipse_param.cc), so
// the shape shader's distance field matches its edges.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/foundation.dart' show internal;
import 'package:flutter_scene/src/canvas/curve_recovery.dart' show PathVerb;
import 'package:flutter_scene/src/canvas/path_contours.dart' show PathContour;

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

// The top right quadrant of a rounded superellipse with half size
// [halfWidth] by [halfHeight] and a circular [radius] (ComputeQuadrant with
// the corner at the top right, y down), its two octants and the scale that
// maps their normalized frame onto it.
(_Octant, _Octant, double, double) _quadrant(
  double halfWidth,
  double halfHeight,
  double radius,
) {
  final rx = math.min(radius.abs(), halfWidth);
  final ry = math.min(radius.abs(), halfHeight);
  final norm = math.min(rx, ry);
  final fx = norm == 0 ? 1.0 : rx / norm, fy = norm == 0 ? 1.0 : ry / norm;
  final nx = halfWidth / fx, ny = halfHeight / fy;
  final c = nx - ny;
  // corner - center over the normalized half size; NaN takes the sign's.
  final sx = nx == 0 ? -1.0 : halfWidth / nx;
  final sy = ny == 0 ? 1.0 : -halfHeight / ny;
  return (_Octant(0, -c, nx, norm), _Octant(c, 0, ny, norm), sx, sy);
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
  final (top, right, _, _) = _quadrant(halfWidth, halfHeight, radius);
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
) {
  final (top, right, sx, sy) = _quadrant(halfWidth, halfHeight, radius);
  final points = <double>[];
  final verbs = <PathVerb>[];
  final weights = <double>[];
  final startX = cx + sx * (top.offsetX + 0);
  final startY = cy + sy * (top.offsetY + top.a);
  points.addAll([startX, startY]);

  // AddQuadrant, its points mapped by [kx] and [ky] about the center.
  void quadrant(bool reverse, double kx, double ky) {
    double mapX(double x) => cx + sx * kx * x;
    double mapY(double y) => cy + sy * ky * y;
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

  quadrant(false, 1, 1);
  quadrant(true, 1, -1);
  quadrant(false, -1, -1);
  quadrant(true, -1, 1);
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

/// The triangle strip filling a rounded superellipse centered at ([cx],
/// [cy]) with half size [halfWidth] by [halfHeight] and a circular [radius],
/// as Flutter's canvas tessellates one where it draws no distance fields
/// (RoundSuperellipseGeometry): each octant sampled along the superellipse
/// and its corner circle, the quadrant mirrored around, and the convex
/// contour zig-zagged from its first point.
@internal
Float64List superellipseFillStrip(
  double cx,
  double cy,
  double halfWidth,
  double halfHeight,
  double radius,
) {
  final (top, right, sx, sy) = _quadrant(halfWidth, halfHeight, radius);
  final q = <double>[];
  void octant(_Octant o, bool reverseAndFlip) {
    void add(double x, double y) {
      if (reverseAndFlip) (x, y) = (y, x);
      q
        ..add(sx * (o.offsetX + x))
        ..add(sy * (o.offsetY + y));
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

  octant(top, false);
  octant(right, true);
  // MirroredQuadrantRearranger: the quadrant from the top axis to the right
  // one, then mirrored down, left and up, each sharing its axis point.
  final l = q.length ~/ 2;
  final contour = <double>[];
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
