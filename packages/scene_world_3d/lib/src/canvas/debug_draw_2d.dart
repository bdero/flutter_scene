import 'dart:async';
import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene_core/src/base/host.dart';
import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_core/src/base/geometry.dart';

/// Immediate-mode 2D debug drawing, the 2D side of the 3D `DebugDraw`.
///
/// Draws in the 2D world's units with y up, over every canvas layer, through
/// the current [Camera2D] (or the default view without one), in every scene
/// that draws 2D content. What is drawn shows in the frame it is drawn for
/// and is then cleared, so draw it again each frame (from an update) to keep
/// it. Lines and outlines are one device pixel wide at any zoom.
///
/// {@category 2D}
abstract final class DebugDraw2D {
  static final DrawList2D _list = DrawList2D();
  static bool _clearScheduled = false;

  /// The list everything draws into, for drawing anything else in the same
  /// world units (paths, gradients, textures). It clears with the rest.
  static DrawList2D get list {
    _scheduleClear();
    return _list;
  }

  /// Whether nothing is drawn.
  static bool get isEmpty => _list.records.isEmpty;

  /// The records to draw, in the 2D world's units.
  @internal
  static QuadRecordList get records => _list.records;

  /// Draws a line from [a] to [b].
  static void line(
    Vector2 a,
    Vector2 b, {
    Rgba color = const Rgba.fromArgb32(0xFFFFFFFF),
  }) => list.drawLine(Vector2(a.x, a.y), Vector2(b.x, b.y), color);

  /// Draws the lines between consecutive [points], back to the first when
  /// [closed].
  static void polyline(
    List<Vector2> points, {
    bool closed = false,
    Rgba color = const Rgba.fromArgb32(0xFFFFFFFF),
  }) {
    for (var i = 0; i + 1 < points.length; i++) {
      line(points[i], points[i + 1], color: color);
    }
    if (closed && points.length > 2) {
      line(points.last, points.first, color: color);
    }
  }

  /// Draws the box from [min] to [max], outlined or [filled].
  static void box(
    Vector2 min,
    Vector2 max, {
    Rgba color = const Rgba.fromArgb32(0xFFFFFFFF),
    bool filled = false,
  }) => list.drawRect(
    Rect2D.fromLTRB(
      math.min(min.x, max.x),
      math.min(min.y, max.y),
      math.max(min.x, max.x),
      math.max(min.y, max.y),
    ),
    color,
    antiAlias: true,
    strokeWidth: filled ? null : 0,
  );

  /// Draws a circle around [center] [radius] wide, outlined or [filled].
  static void circle(
    Vector2 center,
    double radius, {
    Rgba color = const Rgba.fromArgb32(0xFFFFFFFF),
    bool filled = false,
  }) => list.drawCircle(
    Vector2(center.x, center.y),
    radius,
    color,
    strokeWidth: filled ? null : 0,
  );

  /// Draws the x and y axes of [transform] (a node's global transform)
  /// [size] long, x in red and y in green.
  static void axes(Matrix4 transform, {double size = 1}) {
    final origin = transform.transform3(Vector3.zero());
    final x = transform.transform3(Vector3(size, 0, 0));
    final y = transform.transform3(Vector3(0, size, 0));
    final o = Vector2(origin.x, origin.y);
    line(o, Vector2(x.x, x.y), color: const Rgba.fromArgb32(0xFFFF4040));
    line(o, Vector2(y.x, y.y), color: const Rgba.fromArgb32(0xFF40FF40));
  }

  /// Clears everything drawn so far.
  static void clear() => _list.reset();

  // Clears after the frame being drawn for, once something is drawn.
  static void _scheduleClear() {
    if (_clearScheduled) return;
    _clearScheduled = true;
    void run() {
      _clearScheduled = false;
      clear();
    }

    if (isSceneHostInstalled) {
      sceneHost.afterFrame(run);
    } else {
      Timer.run(run);
    }
  }
}
