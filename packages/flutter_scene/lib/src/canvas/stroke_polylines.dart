import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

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

/// The triangle strip covering the stroked outline of polylines, generated
/// the way Flutter's canvas strokes a path (Impeller's
/// StrokePathSegmentReceiver in entity/geometry/stroke_path_geometry.cc),
/// vertex for vertex, so the same samples are covered under multisampling.
///
/// Each of [contours] holds a polyline's (x, y) pairs; [closed] says per
/// contour whether it closes back to its start. A single-point contour
/// draws a dot, as a zero-length path segment does. [scale] is the largest
/// basis length of the device transform, which sets how finely round joins
/// and caps are divided and which joins are too small to draw. [width]
/// must already be widened to at least one device pixel.
///
/// The strip overlaps itself at joins and caps, so a translucent stroke
/// must cover each sample once, as Flutter's canvas does with its depth
/// test. Consecutive contours are bridged by degenerate triangles.
// TODO(scene-canvas-curves): curves, which the engine subdivides by Wang's
// formula at this scale and joins with round joins between subdivisions.
Float64List strokePolylines(
  List<Float64List> contours,
  List<bool> closed, {
  required double width,
  required ui.StrokeJoin join,
  required ui.StrokeCap cap,
  required double miterLimit,
  required double scale,
}) {
  final stroker = _Stroker(width / 2, join, cap, miterLimit, scale);
  for (var c = 0; c < contours.length; c++) {
    stroker.contour(contours[c], closed[c]);
  }
  return Float64List.sublistView(stroker._out, 0, stroker._length);
}

final class _Stroker {
  _Stroker(this._half, this._join, this._cap, double miterLimit, double scale)
    : _maxJoinCosine = _maximumJoinCosine(scale, _half),
      _minMiterCosine = _minimumMiterCosine(miterLimit) {
    final divisions = quadrantDivisions(scale * _half);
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
  final ui.StrokeJoin _join;
  final ui.StrokeCap _cap;
  final double _maxJoinCosine;
  final double _minMiterCosine;
  late final Float64List _cos;
  late final Float64List _sin;

  Float64List _out = Float64List(256);
  int _length = 0;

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

  void contour(Float64List xy, bool closed) {
    final n = xy.length ~/ 2;
    if (n == 0) return;
    _begin(xy[0], xy[1], closed);
    var cx = xy[0], cy = xy[1];
    for (var i = 1; i <= n; i++) {
      if (i == n && !closed) break;
      // A closed contour returns to its start.
      final x = i == n ? xy[0] : xy[i * 2];
      final y = i == n ? xy[1] : xy[i * 2 + 1];
      if (x == cx && y == cy) continue;
      _line(cx, cy, x, y);
      cx = x;
      cy = y;
    }
    _end(xy[0], xy[1], closed);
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
    _lastPx = px;
    _lastPy = py;
    _lastX = x2;
    _lastY = y2;
  }

  void _end(double x, double y, bool withClose) {
    if (!_hasPriorSegment) {
      // A contour without length draws a cap box; a butt cap would draw
      // nothing, so it squares by convention.
      final cap = _cap == ui.StrokeCap.butt ? ui.StrokeCap.square : _cap;
      final ox = -_half, oy = 0.0;
      _addCap(cap, x, y, ox, oy, true);
      if (cap == ui.StrokeCap.round) _pair(x, y, ox, oy);
      _addCap(cap, x, y, ox, oy, false);
    } else if (withClose) {
      _addJoin(_join, x, y, _lastPx, _lastPy, _originPx, _originPy);
      _lastPx = _originPx;
      _lastPy = _originPy;
      _lastX = x;
      _lastY = y;
    } else {
      _addCap(_cap, _lastX, _lastY, _lastPx * _half, _lastPy * _half, false);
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
    _originPx = px;
    _originPy = py;
  }

  // A cap at a contour's end point (x, y). (ox, oy) is the perpendicular
  // at full half width. A starting cap comes before the first segment's
  // opening pair, which the caller appends; an ending cap follows the last
  // segment's closing pair.
  void _addCap(
    ui.StrokeCap cap,
    double x,
    double y,
    double ox,
    double oy,
    bool start,
  ) {
    switch (cap) {
      case ui.StrokeCap.butt:
        break;
      case ui.StrokeCap.round:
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
      case ui.StrokeCap.square:
        final ax = oy, ay = -ox;
        if (start) {
          _pair(x - ax, y - ay, ox, oy);
        } else {
          _pair(x + ax, y + ay, ox, oy);
        }
    }
  }

  // A join at (x, y) from the old perpendicular direction to the new one,
  // ending with the new segment's opening pair.
  void _addJoin(
    ui.StrokeJoin join,
    double x,
    double y,
    double oldX,
    double oldY,
    double newX,
    double newY,
  ) {
    final cosine = oldX * newX + oldY * newY;
    // Perpendiculars closer than the threshold need no join, nor even the
    // new segment's opening pair.
    if (cosine >= _maxJoinCosine) return;
    final half = _half;
    switch (join) {
      case ui.StrokeJoin.bevel:
        break;
      case ui.StrokeJoin.miter:
        if (cosine >= _minMiterCosine) {
          final mx = (oldX * half + newX * half) / (cosine + 1);
          final my = (oldY * half + newY * half) / (cosine + 1);
          if (oldX * newY - oldY * newX < 0) {
            _vertex(x + mx, y + my);
          } else {
            _vertex(x - mx, y - my);
          }
        }
      case ui.StrokeJoin.round:
        _roundJoin(x, y, oldX, oldY, newX, newY, cosine);
    }
    // Every join ends with the new segment's opening pair, which is also
    // the whole of a bevel.
    _pair(x, y, newX * half, newY * half);
  }

  void _roundJoin(
    double x,
    double y,
    double oldX,
    double oldY,
    double newX,
    double newY,
    double cosine,
  ) {
    final half = _half;
    // A turn within the first division needs only the bevel.
    if (cosine >= _cos[1]) return;
    if (cosine < -_cos[1]) {
      // Nearly a reversal, which a round cap covers faster and without the
      // instability of nearly opposite vectors.
      _addCap(ui.StrokeCap.round, x, y, oldX * half, oldY * half, false);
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
    }
    if (crossed) _vertex(x + toX, y + toY);
  }
}
