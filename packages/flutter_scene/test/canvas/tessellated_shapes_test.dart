import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/curve_recovery.dart';
import 'package:scene_world_3d/src/canvas/stroke_paths.dart';
import 'package:scene_world_3d/src/canvas/tessellated_shapes.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart' show Rect2D;

// These follow the vertex counts and layouts of the engine's
// impeller/entity/geometry/rect_geometry.cc, line_geometry.cc and
// impeller/tessellator/tessellator.cc.

void main() {
  const rect = Rect2D.fromLTWH(10, 20, 100, 50);

  test('a stroked rect strip per join, hollow and filled', () {
    // Miter: a zig-zag around the ring, or the outer rect when filled.
    expect(strokedRectStrip(rect, 2, StrokeJoin2D.miter, 1).length, 20);
    expect(strokedRectStrip(rect, 30, StrokeJoin2D.miter, 1).length, 8);
    expect(strokedRectStrip(rect, 2, StrokeJoin2D.miter, 1).sublist(0, 4), [
      8,
      18,
      12,
      22,
    ]);
    // Bevel: 17 vertices hollow, 8 filled.
    expect(strokedRectStrip(rect, 2, StrokeJoin2D.bevel, 1).length, 34);
    expect(strokedRectStrip(rect, 30, StrokeJoin2D.bevel, 1).length, 16);
    // Round: four per trig, plus twelve for the hollow middle.
    final trigs = quadrantDivisions(2) + 1;
    expect(
      strokedRectStrip(rect, 2, StrokeJoin2D.round, 1).length,
      (trigs * 4 + 12) * 2,
    );
  });

  test('a line is a quad, extended for square caps', () {
    expect(lineStrip(0, 0, 10, 0, 1, StrokeCap2D.butt, 1), [
      0, 1, 10, 1, 0, -1, 10, -1, //
    ]);
    expect(lineStrip(0, 0, 10, 0, 1, StrokeCap2D.square, 1), [
      -1, 1, 11, 1, -1, -1, 11, -1, //
    ]);
    // A point with butt caps covers nothing; with square ones a square.
    expect(lineStrip(5, 5, 5, 5, 1, StrokeCap2D.butt, 1), isEmpty);
    expect(lineStrip(5, 5, 5, 5, 1, StrokeCap2D.square, 1).length, 8);
  });

  test('a round-capped line walks both caps', () {
    final strip = lineStrip(0, 0, 10, 0, 2, StrokeCap2D.round, 1);
    final trigs = quadrantDivisions(2) + 1;
    expect(strip.length, trigs * 8);
    // Every vertex lies within the half width of the segment.
    for (var i = 0; i < strip.length; i += 2) {
      final x = strip[i].clamp(0.0, 10.0);
      final d = math.sqrt(
        (strip[i] - x) * (strip[i] - x) + strip[i + 1] * strip[i + 1],
      );
      expect(d, closeTo(2, 1e-9));
    }
  });

  test('a stroked circle zig-zags between its radii', () {
    final strip = strokedCircleStrip(0, 0, 10, 2, 1);
    for (var i = 0; i < strip.length; i += 4) {
      final outer = math.sqrt(
        strip[i] * strip[i] + strip[i + 1] * strip[i + 1],
      );
      final inner = math.sqrt(
        strip[i + 2] * strip[i + 2] + strip[i + 3] * strip[i + 3],
      );
      expect(outer, closeTo(12, 1e-9));
      expect(inner, closeTo(8, 1e-9));
    }
    // A stroke reaching the center fills the outer circle.
    expect(strokedCircleStrip(0, 0, 3, 4, 1), filledCircleStrip(0, 0, 7, 1));
  });

  test('a rounded rect too round for flat sides is its oval', () {
    expect(filledRoundRectStrip(rect, 50, 25, 1), filledEllipseStrip(rect, 1));
    final strip = filledRoundRectStrip(rect, 8, 6, 1);
    for (var i = 0; i < strip.length; i += 2) {
      expect(strip[i], inInclusiveRange(10 - 1e-9, 110 + 1e-9));
      expect(strip[i + 1], inInclusiveRange(20 - 1e-9, 70 + 1e-9));
    }
  });

  test('ovals and rounded rects build the engine paths', () {
    final oval = ellipseContour(rect);
    expect(oval.verbs, List.filled(4, PathVerb.conic));
    expect(oval.points.sublist(0, 2), [10, 45]);
    final rrect = roundRectContour(
      ui.RRect.fromRectAndRadius(
        ui.Rect.fromLTRB(rect.left, rect.top, rect.right, rect.bottom),
        const ui.Radius.circular(5),
      ),
    );
    expect(rrect.points.sublist(0, 2), [15, 20]);
    expect(rrect.verbs, [
      for (var i = 0; i < 4; i++) ...[PathVerb.line, PathVerb.conic],
    ]);
    expect(rrect.closed, isTrue);
  });
}
