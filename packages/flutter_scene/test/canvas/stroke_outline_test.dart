import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:scene_3d/src/canvas/stroke_paths.dart';

PathContour _polyline(List<double> points, {bool closed = false}) =>
    PathContour(
      Float64List.fromList(points),
      List.filled(points.length ~/ 2 - 1, PathVerb.line),
      Float64List(0),
      closed: closed,
    );

// A closed circle of four cubics about the origin.
PathContour _circle(double r) {
  final k = 0.5522847498 * r;
  return PathContour(
    Float64List.fromList([
      r, 0, r, k, k, r, 0, r, //
      -k, r, -r, k, -r, 0, //
      -r, -k, -k, -r, 0, -r, //
      k, -r, r, -k, r, 0,
    ]),
    List.filled(4, PathVerb.cubic),
    Float64List(0),
    closed: true,
  );
}

StrokeOutline _outline(
  List<PathContour> contours, {
  double width = 6,
  StrokeJoin2D join = StrokeJoin2D.miter,
  StrokeCap2D cap = StrokeCap2D.butt,
  double scale = 1,
}) {
  final outline = StrokeOutline();
  final strip = strokeContours(
    contours,
    width: width,
    join: join,
    cap: cap,
    miterLimit: 4,
    scale: scale,
    outline: outline,
  );
  // Asking for the outline leaves the strip as it was.
  expect(
    strip,
    strokeContours(
      contours,
      width: width,
      join: join,
      cap: cap,
      miterLimit: 4,
      scale: scale,
    ),
  );
  return outline;
}

// How many edges end at each point.
List<int> _degrees(StrokeOutline outline) {
  final degrees = List.filled(outline.points.length ~/ 2, 0);
  for (final point in outline.edges) {
    degrees[point]++;
  }
  return degrees;
}

// The points only one edge ends at, as (x, y).
List<(double, double)> _loose(StrokeOutline outline) {
  final degrees = _degrees(outline);
  return [
    for (var i = 0; i < degrees.length; i++)
      if (degrees[i] == 1) (outline.points[i * 2], outline.points[i * 2 + 1]),
  ];
}

double _distanceToSegment(
  double x,
  double y,
  double ax,
  double ay,
  double bx,
  double by,
) {
  final ex = bx - ax, ey = by - ay;
  final t = (((x - ax) * ex + (y - ay) * ey) / (ex * ex + ey * ey)).clamp(
    0.0,
    1.0,
  );
  final dx = x - (ax + ex * t), dy = y - (ay + ey * t);
  return math.sqrt(dx * dx + dy * dy);
}

// Checks every edge's normal is a unit vector across the edge that leads
// away from [path], a polyline.
void _expectNormalsFaceOut(StrokeOutline outline, List<double> path) {
  double distance(double x, double y) {
    var best = double.infinity;
    for (var i = 0; i + 3 < path.length; i += 2) {
      best = math.min(
        best,
        _distanceToSegment(
          x,
          y,
          path[i],
          path[i + 1],
          path[i + 2],
          path[i + 3],
        ),
      );
    }
    return best;
  }

  final p = outline.points;
  for (var e = 0; e < outline.edges.length ~/ 2; e++) {
    final a = outline.edges[e * 2], b = outline.edges[e * 2 + 1];
    final nx = outline.normals[e * 2], ny = outline.normals[e * 2 + 1];
    final ex = p[b * 2] - p[a * 2], ey = p[b * 2 + 1] - p[a * 2 + 1];
    expect(nx * nx + ny * ny, closeTo(1, 1e-9));
    expect(nx * ex + ny * ey, closeTo(0, 1e-9));
    final mx = p[a * 2] + ex / 2, my = p[a * 2 + 1] + ey / 2;
    expect(
      distance(mx + nx * 0.01, my + ny * 0.01),
      greaterThan(distance(mx, my)),
      reason: 'edge $e from (${p[a * 2]}, ${p[a * 2 + 1]})',
    );
  }
}

void main() {
  test('a butt capped line is outlined by its four sides', () {
    final outline = _outline([
      _polyline([0, 0, 40, 0]),
    ]);
    expect(outline.edges.length ~/ 2, 4);
    expect(_degrees(outline), everyElement(2));
    final corners = {
      for (var i = 0; i < outline.points.length; i += 2)
        (outline.points[i], outline.points[i + 1]),
    };
    expect(corners, {(0.0, 3.0), (0.0, -3.0), (40.0, 3.0), (40.0, -3.0)});
    // The two ends face along the line, the two sides across it.
    final normals = {
      for (var i = 0; i < outline.normals.length; i += 2)
        (outline.normals[i].round(), outline.normals[i + 1].round()),
    };
    expect(normals, {(1, 0), (-1, 0), (0, 1), (0, -1)});
  });

  test('square and round caps close the outline too', () {
    final path = [0.0, 0.0, 40.0, 0.0];
    final square = _outline([_polyline(path)], cap: StrokeCap2D.square);
    expect(_degrees(square), everyElement(2));
    expect(square.points.reduce(math.min), -3);
    expect(square.points.reduce(math.max), 43);
    final round = _outline([_polyline(path)], cap: StrokeCap2D.round, scale: 4);
    expect(_degrees(round), everyElement(2));
    expect(round.edges.length ~/ 2, greaterThan(12));
    // Every point of a cap is half the width from its end of the line.
    for (var i = 0; i < round.points.length; i += 2) {
      final x = round.points[i], y = round.points[i + 1];
      expect(_distanceToSegment(x, y, 0, 0, 40, 0), closeTo(3, 1e-9));
    }
  });

  test('a corner is outlined round its outside, and its inside is left '
      'open', () {
    final path = [0.0, 0.0, 40.0, 0.0, 40.0, 30.0];
    for (final (join, edges) in [
      (StrokeJoin2D.bevel, 7),
      (StrokeJoin2D.miter, 8),
      (StrokeJoin2D.round, null),
    ]) {
      final outline = _outline([_polyline(path)], join: join, scale: 4);
      if (edges != null) {
        expect(outline.edges.length ~/ 2, edges, reason: '$join');
      } else {
        expect(outline.edges.length ~/ 2, greaterThan(8));
      }
      // Inside the corner the first segment's side and the second's each
      // stop where they are, within the other segment.
      expect(_loose(outline).toSet(), {(40.0, 3.0), (37.0, 0.0)});
      expect(_degrees(outline), everyElement(inInclusiveRange(1, 2)));
      _expectNormalsFaceOut(outline, path);
    }
    // The miter reaches its point.
    final miter = _outline([_polyline(path)]);
    expect(miter.points.reduce(math.max), 43);
    expect(miter.points.reduce(math.min), -3);
  });

  test('a closed contour joins its end to its start', () {
    final path = [0.0, 0.0, 40.0, 0.0, 20.0, 30.0];
    final outline = _outline([_polyline(path, closed: true)]);
    // Three mitered corners, each open on the inside.
    expect(_loose(outline), hasLength(6));
    expect(_degrees(outline), everyElement(inInclusiveRange(1, 2)));
    // Three sides twice over, and two edges to each miter's point.
    expect(outline.edges.length ~/ 2, 12);
    _expectNormalsFaceOut(outline, [...path, 0, 0]);
  });

  test('a smooth closed curve has two closed rings and no loose ends', () {
    final outline = _outline([_circle(20)], scale: 2);
    // The end's pair lands on the opening pair, whose points take its
    // edges and leave its own with none.
    expect(_loose(outline), isEmpty);
    expect(_degrees(outline), everyElement(anyOf(0, 2)));
    // Each ring stays at its own radius.
    for (var i = 0; i < outline.points.length; i += 2) {
      final r = math.sqrt(
        outline.points[i] * outline.points[i] +
            outline.points[i + 1] * outline.points[i + 1],
      );
      expect((r - 17).abs() < 0.2 || (r - 23).abs() < 0.2, isTrue);
    }
  });

  test('a contour of one point is outlined as its dot', () {
    final point = PathContour(
      Float64List.fromList([5, 5]),
      const [],
      Float64List(0),
      closed: false,
    );
    final square = _outline([point]);
    expect(_degrees(square), everyElement(2));
    expect(square.points.reduce(math.min), 2);
    expect(square.points.reduce(math.max), 8);
    final round = _outline([point], cap: StrokeCap2D.round, scale: 4);
    expect(_degrees(round), everyElement(2));
    for (var i = 0; i < round.points.length; i += 2) {
      final dx = round.points[i] - 5, dy = round.points[i + 1] - 5;
      expect(math.sqrt(dx * dx + dy * dy), closeTo(3, 1e-9));
    }
  });

  test('contours keep their outlines apart', () {
    final outline = _outline([
      _polyline([0, 0, 40, 0]),
      _polyline([0, 20, 40, 20]),
    ]);
    expect(outline.edges.length ~/ 2, 8);
    expect(_degrees(outline), everyElement(2));
  });
}
