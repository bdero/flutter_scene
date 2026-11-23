// Encodes glyph outlines for the curve lane's coverage shader
// (shaders/flutter_scene_canvas_glyph.frag). The banding, sort orders, split
// choice and shared-endpoint curve packing follow HarfBuzz's hb-gpu encoder
// (src/hb-gpu-draw.cc, 14.6.0), which implements Eric Lengyel's Slug
// algorithm (JCGT 2017). Only row bands are kept, since the shader
// integrates exact area over each row (as Windfoil does, arXiv 2610.02468)
// rather than casting Slug's two rays. Values are stored as float32 rather
// than quantized int16, so coordinates are exact.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';

/// The width in texels of the glyph data texture. Texel `t` is at
/// `(t % 1024, t ~/ 1024)`.
const int kGlyphDataWidth = 1024;

/// The most bands per direction, as in the Slug paper.
const int _maxBands = 16;

/// Band membership is widened by this many band heights, so the shader's
/// float32 band index cannot disagree with the encoder's at a boundary.
const double _bandEpsilon = 1.0 / 1024;

/// The cubic-to-quadratic tolerance in outline units.
const double _cubicTolerance = 0.5;

/// A glyph encoded for the curve lane: a self-contained block of RGBA
/// float32 texels whose offsets are relative to its first texel.
///
/// | texel | contents |
/// | --- | --- |
/// | 0 | the extents (x min, y min, x max, y max) |
/// | 1 | the row band count `b` |
/// | 2 .. 2 + b | one per row band, then one for every curve: curve count, first slot of the descending list, first slot of the ascending list, split |
/// | then | curve indices, four per texel, each the texel offset of a curve |
/// | then | curves, a contour of n quadratics in n + 1 texels with shared ends: (p1, p2) then (p3, next p2) |
///
/// A slot `s` is component `s % 4` of texel `s ~/ 4`. Every curve runs one
/// way in both x and y.
final class EncodedGlyph {
  EncodedGlyph._(
    this.texels,
    this.xMin,
    this.yMin,
    this.xMax,
    this.yMax,
    this.curveCount,
  );

  /// Four floats per texel.
  final Float32List texels;

  final double xMin, yMin, xMax, yMax;

  final int curveCount;

  int get texelCount => texels.length ~/ 4;
}

final class _Curve {
  _Curve(this.x1, this.y1, this.x2, this.y2, this.x3, this.y3, this.start);

  final double x1, y1, x2, y2, x3, y3;

  /// Whether the curve starts a contour.
  final bool start;

  double get minX => math.min(x1, math.min(x2, x3));
  double get maxX => math.max(x1, math.max(x2, x3));
  double get minY => math.min(y1, math.min(y2, y3));
  double get maxY => math.max(y1, math.max(y2, y3));
  bool get horizontal => y1 == y2 && y2 == y3;
  bool get vertical => x1 == x2 && x2 == x3;
}

final class _CurveCollector implements PathSink {
  final List<_Curve> curves = [];
  double _x = 0, _y = 0, _startX = 0, _startY = 0;
  bool _needStart = true;

  void _emit(double cx, double cy, double x, double y) {
    if (_x == x && _y == y) return;
    final start = _needStart;
    if (_needStart) {
      _startX = _x;
      _startY = _y;
      _needStart = false;
    }
    curves.add(_Curve(_x, _y, cx, cy, x, y, start));
    _x = x;
    _y = y;
  }

  @override
  void moveTo(double x, double y) {
    _needStart = true;
    _x = x;
    _y = y;
  }

  // A line is a quadratic whose control point is its start, which the
  // coverage solve handles exactly.
  @override
  void lineTo(double x, double y) => _emit(_x, _y, x, y);

  @override
  void quadTo(double cx, double cy, double x, double y) => _emit(cx, cy, x, y);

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
    // The third difference bounds how far one midpoint quadratic per piece
    // strays from the cubic: sqrt(3) / 36 of its length over n cubed.
    final dx = x - 3 * c2x + 3 * c1x - x0, dy = y - 3 * c2y + 3 * c1y - y0;
    final error = math.sqrt(3) / 36 * math.sqrt(dx * dx + dy * dy);
    final n = math
        .max(1, (math.pow(error / _cubicTolerance, 1 / 3) as double).ceil())
        .clamp(1, 32);
    // TODO(text-cu2qu): port fontTools' cu2qu, which meets the tolerance
    // with fewer quadratics by fitting splines rather than splitting evenly.
    for (var i = 0; i < n; i++) {
      final t0 = i / n, t1 = (i + 1) / n;
      final (ax, ay) = _cubicAt(x0, y0, c1x, c1y, c2x, c2y, x, y, t0);
      final (bx, by) = _cubicAt(x0, y0, c1x, c1y, c2x, c2y, x, y, t1);
      // The piece's control points by blossoming, then the quadratic whose
      // control is the average of the two lines through them.
      final (p1x, p1y) = _blossom(x0, y0, c1x, c1y, c2x, c2y, x, y, t0, t0, t1);
      final (p2x, p2y) = _blossom(x0, y0, c1x, c1y, c2x, c2y, x, y, t0, t1, t1);
      final qx = (3 * (p1x + p2x) - ax - bx) / 4;
      final qy = (3 * (p1y + p2y) - ay - by) / 4;
      _emit(qx, qy, i == n - 1 ? x : bx, i == n - 1 ? y : by);
    }
  }

  @override
  void close() {
    if (!_needStart && (_x != _startX || _y != _startY)) {
      lineTo(_startX, _startY);
    }
    _needStart = true;
  }

  static (double, double) _cubicAt(
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
    double t,
  ) => _blossom(x0, y0, x1, y1, x2, y2, x3, y3, t, t, t);

  // The cubic's blossom at (a, b, c).
  static (double, double) _blossom(
    double x0,
    double y0,
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
    double a,
    double b,
    double c,
  ) {
    double lerp(double p, double q, double t) => p + (q - p) * t;
    final ax = lerp(x0, x1, a), ay = lerp(y0, y1, a);
    final bx = lerp(x1, x2, a), by = lerp(y1, y2, a);
    final cx = lerp(x2, x3, a), cy = lerp(y2, y3, a);
    final dx = lerp(ax, bx, b), dy = lerp(ay, by, b);
    final ex = lerp(bx, cx, b), ey = lerp(by, cy, b);
    return (lerp(dx, ex, c), lerp(dy, ey, c));
  }
}

/// Splits each curve of [curves] at the parameters where x or y turns, so
/// every piece runs one way in both, which the coverage integral needs.
List<_Curve> _monotonePieces(List<_Curve> curves) {
  final out = <_Curve>[];
  for (final c in curves) {
    final ts = <double>[];
    for (final (a, b, d) in [(c.x1, c.x2, c.x3), (c.y1, c.y2, c.y3)]) {
      final denom = a - 2 * b + d;
      if (denom == 0) continue;
      final t = (a - b) / denom;
      if (t > 0 && t < 1) ts.add(t);
    }
    if (ts.isEmpty) {
      out.add(c);
      continue;
    }
    ts.sort();
    // Split at each parameter in turn, rescaling the later ones into the
    // remaining piece.
    var rest = c;
    var consumed = 0.0;
    for (var k = 0; k < ts.length; k++) {
      final t = (ts[k] - consumed) / (1 - consumed);
      if (t <= 0 || t >= 1) continue;
      final (left, right) = _split(rest, t);
      out.add(left);
      rest = right;
      consumed = ts[k];
    }
    out.add(rest);
  }
  return out;
}

(_Curve, _Curve) _split(_Curve c, double t) {
  double lerp(double p, double q) => p + (q - p) * t;
  final ax = lerp(c.x1, c.x2), ay = lerp(c.y1, c.y2);
  final bx = lerp(c.x2, c.x3), by = lerp(c.y2, c.y3);
  final mx = lerp(ax, bx), my = lerp(ay, by);
  return (
    _Curve(c.x1, c.y1, ax, ay, mx, my, c.start),
    _Curve(mx, my, bx, by, c.x3, c.y3, false),
  );
}

/// Encodes [outline] for the curve lane, or returns null when it has no
/// curves (a space).
EncodedGlyph? encodeGlyphCurves(GlyphOutline outline) {
  final collector = _CurveCollector();
  outline.replay(collector);
  final curves = _monotonePieces(collector.curves);
  final n = curves.length;
  if (n == 0) return null;

  var minX = double.infinity, minY = double.infinity;
  var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
  for (final c in curves) {
    minX = math.min(minX, c.minX);
    minY = math.min(minY, c.minY);
    maxX = math.max(maxX, c.maxX);
    maxY = math.max(maxY, c.maxY);
  }
  final height = maxY - minY;
  final bands = height > 0 ? math.min(n, _maxBands) : 1;
  final bandSize = height > 0 ? height / bands : 1.0;

  // Curves per row band, plus a last band holding every curve for samples
  // whose footprint spans many bands. Horizontal curves enclose no area
  // across a row, so they are left out.
  final lists = List.generate(bands + 1, (_) => <int>[]);
  for (var i = 0; i < n; i++) {
    final c = curves[i];
    if (c.horizontal) continue;
    final lo = ((c.minY - minY) / bandSize - _bandEpsilon).floor();
    final hi = ((c.maxY - minY) / bandSize + _bandEpsilon).floor();
    for (var b = math.max(lo, 0); b <= math.min(hi, bands - 1); b++) {
      lists[b].add(i);
    }
    lists[bands].add(i);
  }

  var totalIndices = 0;
  for (final l in lists) {
    totalIndices += l.length * 2;
  }
  var contours = 0;
  for (final c in curves) {
    if (c.start) contours++;
  }
  final headerTexels = 2 + lists.length;
  final indexTexels = (totalIndices + 3) >> 2;
  final curveBase = headerTexels + indexTexels;
  final total = curveBase + n + contours;
  final out = Float32List(total * 4);

  out[0] = minX;
  out[1] = minY;
  out[2] = maxX;
  out[3] = maxY;
  out[4] = bands.toDouble();

  // Curves, each contour's n curves in n + 1 texels.
  final curveTexel = Int32List(n);
  var texel = curveBase;
  for (var i = 0; i < n; i++) {
    final c = curves[i];
    if (c.start) {
      curveTexel[i] = texel;
      out[texel * 4] = c.x1;
      out[texel * 4 + 1] = c.y1;
      out[texel * 4 + 2] = c.x2;
      out[texel * 4 + 3] = c.y2;
      texel++;
    } else {
      curveTexel[i] = texel - 1;
    }
    out[texel * 4] = c.x3;
    out[texel * 4 + 1] = c.y3;
    if (i + 1 < n && !curves[i + 1].start) {
      out[texel * 4 + 2] = curves[i + 1].x2;
      out[texel * 4 + 3] = curves[i + 1].y2;
    }
    texel++;
  }

  var slot = headerTexels * 4;
  for (var b = 0; b < lists.length; b++) {
    final list = lists[b];
    final header = 2 + b;
    // Descending by right end for samples summing crossings to their right,
    // ascending by left end for those summing to their left, ties by index
    // so the order is stable.
    final desc = List.of(list)
      ..sort((p, q) {
        final c = curves[q].maxX.compareTo(curves[p].maxX);
        return c != 0 ? c : p.compareTo(q);
      });
    final asc = List.of(list)
      ..sort((p, q) {
        final c = curves[p].minX.compareTo(curves[q].minX);
        return c != 0 ? c : p.compareTo(q);
      });
    // The split that minimizes the longer walk: samples left of it walk the
    // ascending list, the rest the descending one.
    var bestWorst = list.length;
    var split = (minX + maxX) / 2;
    var left = list.length;
    for (var k = 0; k < desc.length; k++) {
      final candidate = curves[desc[k]].maxX;
      final right = k + 1;
      while (left > 0 && curves[asc[left - 1]].minX > candidate) {
        left--;
      }
      final worst = math.max(right, left);
      if (worst < bestWorst) {
        bestWorst = worst;
        split = candidate;
      }
    }
    out[header * 4] = list.length.toDouble();
    out[header * 4 + 1] = slot.toDouble();
    for (final i in desc) {
      out[slot++] = curveTexel[i].toDouble();
    }
    out[header * 4 + 2] = slot.toDouble();
    for (final i in asc) {
      out[slot++] = curveTexel[i].toDouble();
    }
    out[header * 4 + 3] = split;
  }

  return EncodedGlyph._(out, minX, minY, maxX, maxY, n);
}
