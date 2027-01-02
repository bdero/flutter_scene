import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:scene_3d/src/canvas/path_measure.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_text/scene_text.dart'
    show GlyphRun, OutlineVerb, TextLayout;
import 'package:vector_math/vector_math.dart' show Vector2;

/// A path built from its commands, which [DrawList2D] fills, strokes and
/// clips by as given, with no reading back of a `dart:ui` path's geometry.
///
/// Contours follow a `dart:ui` path's rules: [moveTo] starts one, a segment with
/// none started begins at the current point, and after [close] the current
/// point returns to the closed contour's start. Drawing after a change uses
/// the new geometry.
///
/// {@category 2D}
final class CanvasPath {
  /// An empty path filled under [fillType].
  CanvasPath({this.fillType = PathFillType2D.nonZero});

  /// How a fill decides what is inside where contours overlap.
  PathFillType2D fillType;

  final List<PathContour> _done = [];
  // The contour being built. The buffers keep their size over a reset.
  Float64List _points = Float64List(16);
  int _pointValues = 0;
  final List<PathVerb> _verbs = [];
  int _verbCount = 0;
  Float64List _weights = Float64List(0);
  int _weightCount = 0;
  bool _open = false;
  double _startX = 0, _startY = 0;
  double _x = 0, _y = 0;
  List<PathContour>? _contours;
  Rect2D? _bounds;
  int _version = 0;
  PathMeasure? _pathMeasure;

  /// Bumped by every change, so caches of the geometry notice one.
  @internal
  int get version => _version;

  /// The contours so far, the one being built included.
  @internal
  List<PathContour> get contours => _contours ??= [
    ..._done,
    if (_open && _verbCount > 0) _contour(closed: false),
  ];

  /// Whether the path has no segments.
  bool get isEmpty => _done.isEmpty && _verbCount == 0;

  /// Starts a contour at ([x], [y]).
  void moveTo(double x, double y) {
    _end(closed: false);
    _addPoint(x, y);
    _open = true;
    _startX = _x = x;
    _startY = _y = y;
    _changed();
  }

  /// Adds a line to ([x], [y]).
  void lineTo(double x, double y) {
    _begin();
    _addVerb(PathVerb.line);
    _to(x, y);
  }

  /// Adds a quadratic curve through the control point ([x1], [y1]) to
  /// ([x2], [y2]).
  void quadraticBezierTo(double x1, double y1, double x2, double y2) {
    _begin();
    _addVerb(PathVerb.quad);
    _addPoint(x1, y1);
    _to(x2, y2);
  }

  /// Adds a conic through the control point ([x1], [y1]) to ([x2], [y2])
  /// with weight [w].
  void conicTo(double x1, double y1, double x2, double y2, double w) {
    _begin();
    _addVerb(PathVerb.conic);
    if (_weightCount == _weights.length) {
      _weights = Float64List(math.max(8, _weightCount * 2))
        ..setAll(0, _weights);
    }
    _weights[_weightCount++] = w;
    _addPoint(x1, y1);
    _to(x2, y2);
  }

  /// Adds a cubic curve through the control points ([x1], [y1]) and ([x2],
  /// [y2]) to ([x3], [y3]).
  void cubicTo(
    double x1,
    double y1,
    double x2,
    double y2,
    double x3,
    double y3,
  ) {
    _begin();
    _addVerb(PathVerb.cubic);
    _addPoint(x1, y1);
    _addPoint(x2, y2);
    _to(x3, y3);
  }

  /// Adds the arc of the ellipse inside [oval] that begins at [startAngle] and
  /// turns by [sweepAngle], in radians clockwise on screen from the positive x
  /// axis.
  ///
  /// The arc is exact, built from conics. A negative sweep turns the other
  /// way, and one past a full turn traces the ellipse again. A line first joins
  /// the current point to the arc's start, unless the path is empty or the two
  /// already meet. With [forceMoveTo] the arc begins a new contour instead.
  void arcTo(
    Rect2D oval,
    double startAngle,
    double sweepAngle, {
    bool forceMoveTo = false,
  }) {
    final cx = (oval.left + oval.right) / 2, cy = (oval.top + oval.bottom) / 2;
    final rx = oval.width / 2, ry = oval.height / 2;
    final x = cx + rx * math.cos(startAngle);
    final y = cy + ry * math.sin(startAngle);
    if (forceMoveTo || (!_open && isEmpty)) {
      moveTo(x, y);
    } else {
      final near = 1e-6 * math.max(rx.abs(), ry.abs());
      final meets = (x - _x).abs() <= near && (y - _y).abs() <= near;
      if (!meets) lineTo(x, y);
    }
    if (sweepAngle == 0 || (rx == 0 && ry == 0)) return;

    // Quarter turns at most, forgiving the rounding of a sum of angles.
    final turns = sweepAngle.abs() / (math.pi / 2);
    final count = math.max(1, (turns - 1e-9).ceil());
    final half = sweepAngle / count / 2;
    final weight = math.cos(half);
    for (var i = 0; i < count; i++) {
      final middle = startAngle + (2 * i + 1) * half;
      final last = i == count - 1;
      final end = startAngle + (last ? sweepAngle : (2 * i + 2) * half);
      // A whole number of turns ends on the very point it began at.
      final whole = last && sweepAngle % (2 * math.pi) == 0;
      conicTo(
        cx + rx * math.cos(middle) / weight,
        cy + ry * math.sin(middle) / weight,
        whole ? x : cx + rx * math.cos(end),
        whole ? y : cy + ry * math.sin(end),
        weight,
      );
    }
  }

  /// Adds the arc [arcTo] describes as a contour of its own, open for a stroke
  /// to cap.
  ///
  /// A full turn or more adds the whole ellipse once, closed, so a progress
  /// ring joins up without a seam. No sweep adds nothing.
  void addArc(Rect2D oval, double startAngle, double sweepAngle) {
    if (sweepAngle == 0) return;
    const turn = 2 * math.pi;
    final full = sweepAngle.abs() >= turn;
    arcTo(
      oval,
      startAngle,
      full ? turn * sweepAngle.sign : sweepAngle,
      forceMoveTo: true,
    );
    if (full) close();
  }

  /// Adds the ellipse inside [oval] as a closed contour, clockwise from its
  /// rightmost point.
  void addOval(Rect2D oval) {
    final cx = (oval.left + oval.right) / 2, cy = (oval.top + oval.bottom) / 2;
    const w = math.sqrt1_2;
    moveTo(oval.right, cy);
    conicTo(oval.right, oval.bottom, cx, oval.bottom, w);
    conicTo(oval.left, oval.bottom, oval.left, cy, w);
    conicTo(oval.left, oval.top, cx, oval.top, w);
    conicTo(oval.right, oval.top, oval.right, cy, w);
    close();
  }

  /// Adds a circle of [radius] around ([x], [y]) as a closed contour,
  /// clockwise from its rightmost point.
  void addCircle(double x, double y, double radius) =>
      addOval(Rect2D.fromLTRB(x - radius, y - radius, x + radius, y + radius));

  /// Closes the current contour with a line back to its start.
  void close() {
    if (!_open) return;
    _end(closed: true);
    _x = _startX;
    _y = _startY;
    _changed();
  }

  /// Removes every contour.
  void reset() {
    _done.clear();
    _pointValues = _verbCount = _weightCount = 0;
    _open = false;
    _x = _y = _startX = _startY = 0;
    _changed();
  }

  /// The bounds of every point, control points included, or [Rect2D.zero]
  /// for an empty path.
  Rect2D getBounds() => _bounds ??= _measure();

  Rect2D _measure() {
    var left = double.infinity, top = double.infinity;
    var right = double.negativeInfinity, bottom = double.negativeInfinity;
    for (final c in contours) {
      final p = c.points;
      for (var i = 0; i + 1 < p.length; i += 2) {
        left = math.min(left, p[i]);
        right = math.max(right, p[i]);
        top = math.min(top, p[i + 1]);
        bottom = math.max(bottom, p[i + 1]);
      }
    }
    return left > right
        ? Rect2D.zero
        : Rect2D.fromLTRB(left, top, right, bottom);
  }

  /// The number of contours.
  int get contourCount => contours.length;

  /// The length of every contour together, closing lines included.
  ///
  /// Lengths are accurate to about a millionth, in any units. The first query
  /// after a change measures the path, and later ones reuse it.
  double get length => _measured().length;

  /// The length of contour [index], from 0 to [contourCount].
  double contourLength(int index) {
    RangeError.checkValidIndex(index, this, 'index', contourCount);
    final measure = _measured();
    return measure.endOf(index) - measure.startOf(index);
  }

  /// The point [distance] along the path, written to [out] when given.
  ///
  /// Distances run through the contours in order and clamp to the path. One
  /// where two contours meet is the later one's start. An empty path gives
  /// (0, 0).
  Vector2 pointAt(double distance, [Vector2? out]) {
    final measure = _measured()..pointAt(distance);
    return (out ?? Vector2.zero())..setValues(measure.x, measure.y);
  }

  /// The unit direction of travel [distance] along the path, written to [out]
  /// when given.
  ///
  /// Distances are as for [pointAt]. A corner gives the direction leaving it,
  /// and a path with no length gives (1, 0).
  Vector2 tangentAt(double distance, [Vector2? out]) {
    final measure = _measured()..tangentAt(distance);
    return (out ?? Vector2.zero())..setValues(measure.x, measure.y);
  }

  /// Appends the part of [source] between the distances [start] and [end], to
  /// draw a stroke on or run a piece along it.
  ///
  /// Distances run through [source]'s contours in order, from 0 to its
  /// [length], and clamp there. A [start] past [end] wraps, taking the end of
  /// the path and then its beginning, and equal ones add nothing. Curves stay
  /// curves. A contour taken whole stays closed if it was, and a piece that
  /// wraps around a lone closed contour is unbroken.
  ///
  /// To animate, [reset] and refill one path each frame, which reuses its
  /// buffers.
  void addTrimmed(CanvasPath source, double start, double end) =>
      source._measured().trim(this, start, end);

  /// Appends [source] cut into dashes, [dashes] holding the lengths of a dash,
  /// a gap and so on in turn.
  ///
  /// An odd count repeats to make an even one. Every contour starts [phase]
  /// into the pattern, so a growing [phase] moves the dashes back toward its
  /// start. A dash of zero is a point, which a round cap draws as a dot. A
  /// dash over a closed contour's start is unbroken. A contour that would take
  /// over a million repeats is added whole.
  void addDashed(CanvasPath source, List<double> dashes, {double phase = 0}) {
    var period = 0.0;
    for (final dash in dashes) {
      if (!(dash >= 0)) {
        throw ArgumentError.value(dashes, 'dashes', 'must not be negative');
      }
      period += dash;
    }
    if (period == 0 || !period.isFinite) {
      throw ArgumentError.value(dashes, 'dashes', 'must have a finite length');
    }
    if (!phase.isFinite) {
      throw ArgumentError.value(phase, 'phase', 'must be finite');
    }
    if (dashes.length.isOdd) period *= 2;
    source._measured().dash(this, dashes, period, phase);
  }

  /// Appends the outlines of [layout]'s glyphs with its top left at ([x],
  /// [y]), where [DrawList2D.drawText] draws them.
  ///
  /// Fill them with [PathFillType2D.nonZero]. Color glyphs have no one outline
  /// and are left out, as are underlines, strikethroughs and overlines. Shapes
  /// a font overlaps within a glyph keep their own outlines, which a stroke
  /// shows.
  // TODO(canvas-text-decorations): add decoration lines as rects, sharing
  // their placement with DrawList2D.drawText.
  // TODO(canvas-text-union): offer the union of a glyph's overlapping
  // contours, so a stroke follows only its outer edge.
  void addText(TextLayout layout, {double x = 0, double y = 0}) {
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        addGlyph(run, i, x: x, y: y);
      }
    }
  }

  /// Appends the outline of glyph [index] of [run], one of a layout's
  /// [TextLayout.runs], as [addText] places it with the layout's top left at
  /// ([x], [y]).
  ///
  /// Returns false and adds nothing for a glyph with no outline, a space or a
  /// color glyph.
  bool addGlyph(GlyphRun run, int index, {double x = 0, double y = 0}) {
    final face = run.face;
    final glyph = run.glyphs[index];
    if (face.hasColorGlyphs && face.isColorGlyph(glyph)) return false;
    final outline = face.outline(glyph);
    if (outline.isEmpty) return false;
    final s = run.scale;
    final ox = x + run.positions[index * 2];
    final oy = y + run.positions[index * 2 + 1];
    final p = outline.points;
    var i = 0;
    // Font units are y up.
    for (final verb in outline.verbs) {
      switch (OutlineVerb.values[verb]) {
        case OutlineVerb.move:
          moveTo(ox + p[i] * s, oy - p[i + 1] * s);
          i += 2;
        case OutlineVerb.line:
          lineTo(ox + p[i] * s, oy - p[i + 1] * s);
          i += 2;
        case OutlineVerb.quad:
          quadraticBezierTo(
            ox + p[i] * s,
            oy - p[i + 1] * s,
            ox + p[i + 2] * s,
            oy - p[i + 3] * s,
          );
          i += 4;
        case OutlineVerb.cubic:
          cubicTo(
            ox + p[i] * s,
            oy - p[i + 1] * s,
            ox + p[i + 2] * s,
            oy - p[i + 3] * s,
            ox + p[i + 4] * s,
            oy - p[i + 5] * s,
          );
          i += 6;
        case OutlineVerb.close:
          close();
      }
    }
    return true;
  }

  PathMeasure _measured() {
    final measure = _pathMeasure ??= PathMeasure();
    if (measure.version != _version) measure.update(contours, _version);
    return measure;
  }

  void _addVerb(PathVerb verb) {
    if (_verbCount == _verbs.length) {
      _verbs.add(verb);
    } else {
      _verbs[_verbCount] = verb;
    }
    _verbCount++;
  }

  void _addPoint(double x, double y) {
    if (_pointValues + 2 > _points.length) {
      _points = Float64List(_points.length * 2)..setAll(0, _points);
    }
    _points[_pointValues++] = x;
    _points[_pointValues++] = y;
  }

  // A segment with no contour started begins one at the current point.
  void _begin() {
    if (!_open) moveTo(_x, _y);
  }

  void _to(double x, double y) {
    _addPoint(x, y);
    _x = x;
    _y = y;
    _changed();
  }

  void _end({required bool closed}) {
    if (_open && _verbCount > 0) _done.add(_contour(closed: closed));
    _pointValues = _verbCount = _weightCount = 0;
    _open = false;
  }

  PathContour _contour({required bool closed}) => PathContour(
    _points.sublist(0, _pointValues),
    _verbs.sublist(0, _verbCount),
    _weights.sublist(0, _weightCount),
    closed: closed,
  );

  void _changed() {
    _contours = null;
    _bounds = null;
    _version++;
  }
}
