import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_world_3d/src/canvas/path_contours.dart';
import 'package:scene_world_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart';

/// A path built from its commands, which [DrawList2D] fills, strokes and
/// clips by as given, with no reading back of a `dart:ui` [ui.Path]'s
/// geometry.
///
/// Contours follow [ui.Path]'s rules: [moveTo] starts one, a segment with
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
  Rect2D getBounds() {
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

  /// The same path as a `dart:ui` [ui.Path].
  ui.Path toPath() {
    final path = ui.Path()..fillType = ui.PathFillType.values[fillType.index];
    for (final c in contours) {
      final p = c.points;
      path.moveTo(p[0], p[1]);
      var i = 2;
      var w = 0;
      for (final verb in c.verbs) {
        switch (verb) {
          case PathVerb.line:
            path.lineTo(p[i], p[i + 1]);
            i += 2;
          case PathVerb.quad:
            path.quadraticBezierTo(p[i], p[i + 1], p[i + 2], p[i + 3]);
            i += 4;
          case PathVerb.conic:
            path.conicTo(p[i], p[i + 1], p[i + 2], p[i + 3], c.weights[w++]);
            i += 4;
          case PathVerb.cubic:
            path.cubicTo(
              p[i],
              p[i + 1],
              p[i + 2],
              p[i + 3],
              p[i + 4],
              p[i + 5],
            );
            i += 6;
        }
      }
      if (c.closed) path.close();
    }
    return path;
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
    _version++;
  }
}
