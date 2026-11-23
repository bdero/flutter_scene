// Cubic to quadratic spline conversion, ported from the converter credited
// in THIRD_PARTY_NOTICES.md (Cubic to quadratic conversion).

import 'dart:math' as math;

import 'font_data.dart';

/// Approximates a cubic with a quadratic spline within [tolerance].
///
/// The flat (x, y) list contains the start, one to 100 quadratic controls,
/// and the end. Consecutive controls share their midpoint as an implied
/// on-curve point. The first spline passing the recursive error test wins.
/// Throws [FontFormatException] for nonfinite coordinates, negative or
/// nonfinite tolerance, or when 100 quadratics cannot meet the tolerance.
List<double> cubicToQuadratic(
  double x0,
  double y0,
  double x1,
  double y1,
  double x2,
  double y2,
  double x3,
  double y3,
  double tolerance,
) {
  final values = [x0, y0, x1, y1, x2, y2, x3, y3];
  if (!tolerance.isFinite || tolerance < 0 || values.any((v) => !v.isFinite)) {
    throw const FontFormatException('invalid cubic approximation input');
  }
  final curve = _Cubic(
    _Point(x0, y0),
    _Point(x1, y1),
    _Point(x2, y2),
    _Point(x3, y3),
  );
  for (var n = 1; n <= 100; n++) {
    final spline = _approximate(curve, n, tolerance);
    if (spline != null) {
      return [
        for (final p in spline) ...[p.x, p.y],
      ];
    }
  }
  throw const FontFormatException('cubic needs more than 100 quadratics');
}

final class _Point {
  const _Point(this.x, this.y);

  final double x;
  final double y;

  _Point operator +(_Point p) => _Point(x + p.x, y + p.y);
  _Point operator -(_Point p) => _Point(x - p.x, y - p.y);
  _Point operator *(double scale) => _Point(x * scale, y * scale);
  _Point operator /(double scale) => _Point(x / scale, y / scale);
  bool same(_Point p) => x == p.x && y == p.y;
  double get length => math.sqrt(x * x + y * y);
  bool get finite => x.isFinite && y.isFinite;
}

const _zero = _Point(0, 0);

final class _Cubic {
  const _Cubic(this.p0, this.p1, this.p2, this.p3);

  final _Point p0;
  final _Point p1;
  final _Point p2;
  final _Point p3;

  List<_Cubic> splitTwo() {
    final mid = (p0 + (p1 + p2) * 3 + p3) * 0.125;
    final derivative = (p3 + p2 - p1 - p0) * 0.125;
    return [
      _Cubic(p0, (p0 + p1) * 0.5, mid - derivative, mid),
      _Cubic(mid, mid + derivative, (p2 + p3) * 0.5, p3),
    ];
  }

  List<_Cubic> splitThree() {
    final mid1 = (p0 * 8 + p1 * 12 + p2 * 6 + p3) * (1 / 27);
    final derivative1 = (p3 + p2 * 3 - p0 * 4) * (1 / 27);
    final mid2 = (p0 + p1 * 6 + p2 * 12 + p3 * 8) * (1 / 27);
    final derivative2 = (p3 * 4 - p1 * 3 - p0) * (1 / 27);
    return [
      _Cubic(p0, (p0 * 2 + p1) / 3, mid1 - derivative1, mid1),
      _Cubic(mid1, mid1 + derivative1, mid2 - derivative2, mid2),
      _Cubic(mid2, mid2 + derivative2, (p2 + p3 * 2) / 3, p3),
    ];
  }

  Iterable<_Cubic> split(int count) sync* {
    if (count == 2) {
      yield* splitTwo();
      return;
    }
    if (count == 3) {
      yield* splitThree();
      return;
    }
    if (count == 4 || count == 6) {
      for (final half in splitTwo()) {
        yield* count == 4 ? half.splitTwo() : half.splitThree();
      }
      return;
    }
    final c = (p1 - p0) * 3;
    final b = (p2 - p1) * 3 - c;
    final d = p0;
    final a = p3 - d - c - b;
    final dt = 1 / count;
    final dt2 = dt * dt;
    final dt3 = dt * dt2;
    for (var i = 0; i < count; i++) {
      final t = i * dt;
      final t2 = t * t;
      final a1 = a * dt3;
      final b1 = (a * 3 * t + b) * dt2;
      final c1 = (b * 2 * t + c + a * 3 * t2) * dt;
      final d1 = a * t * t2 + b * t2 + c * t + d;
      final q1 = c1 / 3 + d1;
      yield _Cubic(d1, q1, (b1 + c1) / 3 + q1, a1 + d1 + c1 + b1);
    }
  }

  _Point control(double t) {
    final first = p0 + (p1 - p0) * 1.5;
    final second = p3 + (p2 - p3) * 1.5;
    return first + (second - first) * t;
  }
}

double _dot(_Point a, _Point b) {
  final result = a.x * b.x + a.y * b.y;
  return result.abs() < 1e-15 ? 0 : result;
}

_Point? _intersection(_Cubic curve) {
  final a = curve.p0, b = curve.p1, c = curve.p2, d = curve.p3;
  final ab = b - a;
  final cd = d - c;
  final perpendicular = _Point(-ab.y, ab.x);
  final denominator = _dot(perpendicular, cd);
  if (denominator == 0) {
    return b.same(c) && (a.same(b) || c.same(d)) ? b : null;
  }
  final h = _dot(perpendicular, a - c) / denominator;
  final point = c + cd * h;
  return point.finite ? point : null;
}

bool _inside(
  _Point p0,
  _Point p1,
  _Point p2,
  _Point p3,
  double tolerance, [
  int depth = 0,
]) {
  if (p2.length <= tolerance && p1.length <= tolerance) return true;
  final mid = (p0 + (p1 + p2) * 3 + p3) * 0.125;
  if (!mid.finite || mid.length > tolerance || depth == 64) return false;
  final derivative = (p3 + p2 - p1 - p0) * 0.125;
  return _inside(
        p0,
        (p0 + p1) * 0.5,
        mid - derivative,
        mid,
        tolerance,
        depth + 1,
      ) &&
      _inside(mid, mid + derivative, (p2 + p3) * 0.5, p3, tolerance, depth + 1);
}

List<_Point>? _approximate(_Cubic curve, int n, double tolerance) {
  if (n == 1) {
    final control = _intersection(curve);
    if (control == null) return null;
    final c1 = curve.p0 + (control - curve.p0) * (2 / 3);
    final c2 = curve.p3 + (control - curve.p3) * (2 / 3);
    return _inside(_zero, c1 - curve.p1, c2 - curve.p2, _zero, tolerance)
        ? [curve.p0, control, curve.p3]
        : null;
  }
  final cubics = curve.split(n).iterator..moveNext();
  var next = cubics.current;
  var nextControl = next.control(0);
  var end = curve.p0;
  var delta = _zero;
  final spline = [curve.p0, nextControl];
  for (var i = 1; i <= n; i++) {
    final current = next;
    final start = end;
    final control = nextControl;
    if (i < n) {
      cubics.moveNext();
      next = cubics.current;
      nextControl = next.control(i / (n - 1));
      spline.add(nextControl);
      end = (control + nextControl) * 0.5;
    } else {
      end = current.p3;
    }
    final previousDelta = delta;
    delta = end - current.p3;
    if (!delta.finite ||
        delta.length > tolerance ||
        !_inside(
          previousDelta,
          start + (control - start) * (2 / 3) - current.p1,
          end + (control - end) * (2 / 3) - current.p2,
          delta,
          tolerance,
        )) {
      return null;
    }
  }
  spline.add(curve.p3);
  return spline;
}
