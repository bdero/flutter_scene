// Exact-area coverage rasterization of outlines, ported from the signed-area
// accumulator credited in THIRD_PARTY_NOTICES.md (Exact-area accumulator).
// Curves are flattened to lines, and each line adds its exact signed area to
// the cells it crosses; a running sum then gives coverage.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';

/// Rasterizes outlines into a coverage buffer with exact area coverage
/// (nonzero for non-overlapping contours, as the accumulated winding is
/// clamped to one).
final class CoverageRaster implements PathSink {
  /// A raster [width] by [height] pixels. Outline points map to pixels by
  /// `(x * scale + offsetX, offsetY - y * scale)`, so y-up outlines land
  /// y-down. Curves flatten to within [tolerance] pixels.
  CoverageRaster(
    this.width,
    this.height, {
    this.scale = 1,
    this.offsetX = 0,
    this.offsetY = 0,
    this.tolerance = 0.1,
  }) : _acc = Float32List(width * height + 2);

  final int width, height;
  final double scale, offsetX, offsetY, tolerance;
  final Float32List _acc;
  double _x = 0, _y = 0, _sx = 0, _sy = 0;

  double _px(double x) => x * scale + offsetX;
  double _py(double y) => offsetY - y * scale;

  @override
  void moveTo(double x, double y) {
    _x = _sx = _px(x);
    _y = _sy = _py(y);
  }

  @override
  void lineTo(double x, double y) {
    final px = _px(x), py = _py(y);
    _line(_x, _y, px, py);
    _x = px;
    _y = py;
  }

  @override
  void quadTo(double cx, double cy, double x, double y) {
    final x1 = _px(cx), y1 = _py(cy), x2 = _px(x), y2 = _py(y);
    final x0 = _x, y0 = _y;
    final ddx = x0 - 2 * x1 + x2, ddy = y0 - 2 * y1 + y2;
    final dd = math.sqrt(ddx * ddx + ddy * ddy);
    final n = math.max(1, math.sqrt(dd / (4 * tolerance)).ceil());
    var px = x0, py = y0;
    for (var i = 1; i <= n; i++) {
      final t = i / n, u = 1 - t;
      final qx = i == n ? x2 : u * u * x0 + 2 * u * t * x1 + t * t * x2;
      final qy = i == n ? y2 : u * u * y0 + 2 * u * t * y1 + t * t * y2;
      _line(px, py, qx, qy);
      px = qx;
      py = qy;
    }
    _x = x2;
    _y = y2;
  }

  @override
  void cubicTo(
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x,
    double y,
  ) {
    final x0 = _x, y0 = _y;
    final x1 = _px(c1x), y1 = _py(c1y);
    final x2 = _px(c2x), y2 = _py(c2y);
    final x3 = _px(x), y3 = _py(y);
    final ax = x0 - 2 * x1 + x2, ay = y0 - 2 * y1 + y2;
    final bx = x1 - 2 * x2 + x3, by = y1 - 2 * y2 + y3;
    final dd = 6 * math.sqrt(math.max(ax * ax + ay * ay, bx * bx + by * by));
    final n = math.max(1, math.sqrt(dd / (8 * tolerance)).ceil());
    var px = x0, py = y0;
    for (var i = 1; i <= n; i++) {
      final t = i / n, u = 1 - t;
      final qx = i == n
          ? x3
          : u * u * u * x0 +
                3 * u * u * t * x1 +
                3 * u * t * t * x2 +
                t * t * t * x3;
      final qy = i == n
          ? y3
          : u * u * u * y0 +
                3 * u * u * t * y1 +
                3 * u * t * t * y2 +
                t * t * t * y3;
      _line(px, py, qx, qy);
      px = qx;
      py = qy;
    }
    _x = x3;
    _y = y3;
  }

  @override
  void close() {
    if (_x != _sx || _y != _sy) _line(_x, _y, _sx, _sy);
    _x = _sx;
    _y = _sy;
  }

  void _line(double ax, double ay, double bx, double by) {
    if (ay == by) return;
    final w = width;
    final acc = _acc;
    final double dir;
    double x0, y0, x1, y1;
    if (ay < by) {
      dir = 1;
      x0 = ax;
      y0 = ay;
      x1 = bx;
      y1 = by;
    } else {
      dir = -1;
      x0 = bx;
      y0 = by;
      x1 = ax;
      y1 = ay;
    }
    // Area left of the raster still sets the winding inside it, so x clamps
    // to the left edge; area right of it lands in the next row's first cell,
    // where the running sum cancels it (two spare cells cover the last row).
    x0 = x0.clamp(0, w.toDouble());
    x1 = x1.clamp(0, w.toDouble());
    final dxdy = (x1 - x0) / (y1 - y0);
    var x = x0;
    if (y0 < 0) x -= y0 * dxdy;
    final yStart = math.max(0, y0.floor());
    final yEnd = math.min(height, y1.ceil());
    for (var y = yStart; y < yEnd; y++) {
      final row = y * w;
      final dy = math.min(y + 1.0, y1) - math.max(y.toDouble(), y0);
      final xNext = x + dxdy * dy;
      final d = dy * dir;
      final lo = math.min(x, xNext), hi = math.max(x, xNext);
      final loFloor = lo.floorToDouble();
      final loI = loFloor.toInt();
      final hiCeil = hi.ceilToDouble();
      final hiI = hiCeil.toInt();
      if (hiI <= loI + 1) {
        final mid = 0.5 * (x + xNext) - loFloor;
        acc[row + loI] += d - d * mid;
        acc[row + loI + 1] += d * mid;
      } else {
        final s = 1 / (hi - lo);
        final loF = lo - loFloor;
        final a0 = 0.5 * s * (1 - loF) * (1 - loF);
        final hiF = hi - hiCeil + 1;
        final am = 0.5 * s * hiF * hiF;
        acc[row + loI] += d * a0;
        if (hiI == loI + 2) {
          acc[row + loI + 1] += d * (1 - a0 - am);
        } else {
          final a1 = s * (1.5 - loF);
          acc[row + loI + 1] += d * (a1 - a0);
          for (var xi = loI + 2; xi < hiI - 1; xi++) {
            acc[row + xi] += d * s;
          }
          final a2 = a1 + (hiI - loI - 3) * s;
          acc[row + hiI - 1] += d * (1 - a2 - am);
        }
        acc[row + hiI] += d * am;
      }
      x = xNext;
    }
  }

  /// The coverage of each pixel, rows top to bottom, in [0, 1]: the
  /// accumulated winding clamped to one, or under [evenOdd] folded so odd
  /// windings cover and even ones do not.
  Float32List coverage({bool evenOdd = false}) {
    // One running sum over the whole buffer: area a line leaves at a row's
    // right edge lands in the next row's first cell, where it cancels that
    // row's leftover sum.
    final out = Float32List(width * height);
    var sum = 0.0;
    for (var i = 0; i < out.length; i++) {
      sum += _acc[i];
      if (evenOdd) {
        final t = sum.abs() % 2;
        out[i] = t <= 1 ? t : 2 - t;
      } else {
        out[i] = math.min(sum.abs(), 1.0);
      }
    }
    return out;
  }
}
