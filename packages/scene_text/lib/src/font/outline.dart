import 'dart:math' as math;
import 'dart:typed_data';

import 'cubic_to_quadratic.dart';

/// Receives an outline's contours, one segment at a time.
///
/// Each contour starts with [moveTo] and ends with [close]; contours are
/// always closed, and the closing segment back to the start is implied when
/// it is a line.
abstract interface class PathSink {
  void moveTo(double x, double y);
  void lineTo(double x, double y);
  void quadTo(double cx, double cy, double x, double y);
  void cubicTo(
    double c1x,
    double c1y,
    double c2x,
    double c2y,
    double x,
    double y,
  );
  void close();
}

/// The segment kinds of a [GlyphOutline], numbered as stored in
/// [GlyphOutline.verbs].
enum OutlineVerb { move, line, quad, cubic, close }

/// A glyph's outline, its contours of lines, quadratics and cubics.
///
/// Coordinates are y up, in the units the outline was made in (font units
/// for [FontFace.outline]). Fills use the nonzero rule.
final class GlyphOutline {
  GlyphOutline._(this.verbs, this.points);

  /// An outline with no contours.
  static final GlyphOutline empty = GlyphOutline._(
    Uint8List(0),
    Float64List(0),
  );

  /// The [OutlineVerb] indices in order.
  final Uint8List verbs;

  /// The (x, y) pairs each verb consumes in order, one for a move or line,
  /// two for a quad and three for a cubic.
  final Float64List points;

  bool get isEmpty => verbs.isEmpty;

  /// The number of contours.
  int get contourCount {
    var n = 0;
    for (final v in verbs) {
      if (v == 0) n++;
    }
    return n;
  }

  /// Whether any segment is a cubic.
  bool get hasCubics => verbs.contains(OutlineVerb.cubic.index);

  /// Replaces every cubic with quadratics within [tolerance] outline units.
  ///
  /// Implied on-curve points are expanded into explicit quadratic ends.
  /// Outlines without cubics are returned unchanged.
  GlyphOutline toQuadratic(double tolerance) {
    if (!hasCubics) return this;
    final builder = OutlineBuilder();
    var offset = 0;
    var x = 0.0, y = 0.0, startX = 0.0, startY = 0.0;
    for (final verb in verbs) {
      switch (verb) {
        case 0:
          x = startX = points[offset++];
          y = startY = points[offset++];
          builder.moveTo(x, y);
        case 1:
          x = points[offset++];
          y = points[offset++];
          builder.lineTo(x, y);
        case 2:
          final cx = points[offset++], cy = points[offset++];
          x = points[offset++];
          y = points[offset++];
          builder.quadTo(cx, cy, x, y);
        case 3:
          final spline = cubicToQuadratic(
            x,
            y,
            points[offset],
            points[offset + 1],
            points[offset + 2],
            points[offset + 3],
            points[offset + 4],
            points[offset + 5],
            tolerance,
          );
          for (var i = 2; i < spline.length - 2; i += 2) {
            final last = i == spline.length - 4;
            final ex = last ? spline[i + 2] : (spline[i] + spline[i + 2]) / 2;
            final ey = last
                ? spline[i + 3]
                : (spline[i + 1] + spline[i + 3]) / 2;
            builder.quadTo(spline[i], spline[i + 1], ex, ey);
          }
          x = points[offset + 4];
          y = points[offset + 5];
          offset += 6;
        default:
          builder.close();
          x = startX;
          y = startY;
      }
    }
    return builder.build();
  }

  /// Replays the outline into [sink].
  void replay(PathSink sink) {
    final p = points;
    var o = 0;
    for (final v in verbs) {
      switch (v) {
        case 0:
          sink.moveTo(p[o], p[o + 1]);
          o += 2;
        case 1:
          sink.lineTo(p[o], p[o + 1]);
          o += 2;
        case 2:
          sink.quadTo(p[o], p[o + 1], p[o + 2], p[o + 3]);
          o += 4;
        case 3:
          sink.cubicTo(p[o], p[o + 1], p[o + 2], p[o + 3], p[o + 4], p[o + 5]);
          o += 6;
        default:
          sink.close();
      }
    }
  }

  /// The bounds of the points, control points included, as (left, bottom,
  /// right, top), or all zero when empty.
  ({double left, double bottom, double right, double top}) get controlBounds {
    if (points.isEmpty) return (left: 0, bottom: 0, right: 0, top: 0);
    var l = double.infinity, b = double.infinity;
    var r = double.negativeInfinity, t = double.negativeInfinity;
    for (var i = 0; i < points.length; i += 2) {
      l = math.min(l, points[i]);
      r = math.max(r, points[i]);
      b = math.min(b, points[i + 1]);
      t = math.max(t, points[i + 1]);
    }
    return (left: l, bottom: b, right: r, top: t);
  }

  /// This outline with every point mapped by `(a x + c y + e, b x + d y +
  /// f)`.
  GlyphOutline transformed(
    double a,
    double b,
    double c,
    double d,
    double e,
    double f,
  ) {
    final out = Float64List(points.length);
    for (var i = 0; i < points.length; i += 2) {
      final x = points[i], y = points[i + 1];
      out[i] = a * x + c * y + e;
      out[i + 1] = b * x + d * y + f;
    }
    return GlyphOutline._(verbs, out);
  }
}

/// Records a [GlyphOutline] from [PathSink] calls.
final class OutlineBuilder implements PathSink {
  final List<int> _verbs = [];
  final List<double> _points = [];

  @override
  void moveTo(double x, double y) {
    _verbs.add(0);
    _points
      ..add(x)
      ..add(y);
  }

  @override
  void lineTo(double x, double y) {
    _verbs.add(1);
    _points
      ..add(x)
      ..add(y);
  }

  @override
  void quadTo(double cx, double cy, double x, double y) {
    _verbs.add(2);
    _points
      ..add(cx)
      ..add(cy)
      ..add(x)
      ..add(y);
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
    _verbs.add(3);
    _points
      ..add(c1x)
      ..add(c1y)
      ..add(c2x)
      ..add(c2y)
      ..add(x)
      ..add(y);
  }

  @override
  void close() => _verbs.add(4);

  GlyphOutline build() => _verbs.isEmpty
      ? GlyphOutline.empty
      : GlyphOutline._(
          Uint8List.fromList(_verbs),
          Float64List.fromList(_points),
        );
}
