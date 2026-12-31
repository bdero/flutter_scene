import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene3d/src/canvas/path_contours.dart';
import 'package:scene3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';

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
  final List<double> _points = [];
  final List<PathVerb> _verbs = [];
  final List<double> _weights = [];
  bool _open = false;
  double _startX = 0, _startY = 0;
  double _x = 0, _y = 0;
  List<PathContour>? _contours;
  Rect2D? _bounds;
  int _version = 0;

  /// Bumped by every change, so caches of the geometry notice one.
  @internal
  int get version => _version;

  /// The contours so far, the one being built included.
  @internal
  List<PathContour> get contours => _contours ??= [
    ..._done,
    if (_open && _verbs.isNotEmpty) _contour(closed: false),
  ];

  /// Whether the path has no segments.
  bool get isEmpty => _done.isEmpty && _verbs.isEmpty;

  /// Starts a contour at ([x], [y]).
  void moveTo(double x, double y) {
    _end(closed: false);
    _points
      ..add(x)
      ..add(y);
    _open = true;
    _startX = _x = x;
    _startY = _y = y;
    _changed();
  }

  /// Adds a line to ([x], [y]).
  void lineTo(double x, double y) {
    _begin();
    _verbs.add(PathVerb.line);
    _to(x, y);
  }

  /// Adds a quadratic curve through the control point ([x1], [y1]) to
  /// ([x2], [y2]).
  void quadraticBezierTo(double x1, double y1, double x2, double y2) {
    _begin();
    _verbs.add(PathVerb.quad);
    _points
      ..add(x1)
      ..add(y1);
    _to(x2, y2);
  }

  /// Adds a conic through the control point ([x1], [y1]) to ([x2], [y2])
  /// with weight [w].
  void conicTo(double x1, double y1, double x2, double y2, double w) {
    _begin();
    _verbs.add(PathVerb.conic);
    _weights.add(w);
    _points
      ..add(x1)
      ..add(y1);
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
    _verbs.add(PathVerb.cubic);
    _points
      ..add(x1)
      ..add(y1)
      ..add(x2)
      ..add(y2);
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
    _points.clear();
    _verbs.clear();
    _weights.clear();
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

  // A segment with no contour started begins one at the current point.
  void _begin() {
    if (!_open) moveTo(_x, _y);
  }

  void _to(double x, double y) {
    _points
      ..add(x)
      ..add(y);
    _x = x;
    _y = y;
    _changed();
  }

  void _end({required bool closed}) {
    if (_open && _verbs.isNotEmpty) _done.add(_contour(closed: closed));
    _points.clear();
    _verbs.clear();
    _weights.clear();
    _open = false;
  }

  PathContour _contour({required bool closed}) => PathContour(
    Float64List.fromList(_points),
    List.of(_verbs),
    Float64List.fromList(_weights),
    closed: closed,
  );

  void _changed() {
    _contours = null;
    _bounds = null;
    _version++;
  }
}
