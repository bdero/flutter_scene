import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/curve_recovery.dart';
import 'package:flutter_scene/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/canvas/superellipse.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('the corner circle meets the superellipse inside the corner', () {
    final p = superellipseParameters(50, 30, 12);
    final [topRadius, rightRadius, topDegree, rightDegree] = p.radii;
    // Square-like octants have degrees past a circle's, and corner circles
    // near the radius.
    expect(topDegree, greaterThan(2));
    expect(rightDegree, greaterThan(2));
    expect(topRadius, inInclusiveRange(6, 18));
    expect(rightRadius, inInclusiveRange(6, 18));
    // Spans are positive angles under a quarter turn.
    expect(p.rest[0], inExclusiveRange(0, math.pi / 4));
    expect(p.rest[1], inExclusiveRange(0, math.pi / 4));
  });

  test('the contour starts at the top middle and closes around', () {
    final contour = superellipseContour(100, 60, 50, 30, 12);
    expect(contour.closed, isTrue);
    expect(contour.points.sublist(0, 2), [100, 30]);
    // Four quadrants of two octants, each two conics and a cubic.
    expect(contour.verbs.where((v) => v == PathVerb.conic).length, 16);
    expect(contour.verbs.where((v) => v == PathVerb.cubic).length, 8);
    var left = double.infinity, right = double.negativeInfinity;
    var top = double.infinity, bottom = double.negativeInfinity;
    for (var i = 0; i < contour.points.length; i += 2) {
      left = math.min(left, contour.points[i]);
      right = math.max(right, contour.points[i]);
      top = math.min(top, contour.points[i + 1]);
      bottom = math.max(bottom, contour.points[i + 1]);
    }
    // Control points stay within the bounds.
    expect(left, greaterThanOrEqualTo(50 - 1e-6));
    expect(right, lessThanOrEqualTo(150 + 1e-6));
    expect(top, greaterThanOrEqualTo(30 - 1e-6));
    expect(bottom, lessThanOrEqualTo(90 + 1e-6));
  });

  test('a draw list writes a superellipse shape record', () {
    final rse = ui.RSuperellipse.fromRectAndRadius(
      const ui.Rect.fromLTWH(10, 20, 100, 60),
      const ui.Radius.circular(12),
    );
    expect(DrawList2D.supportsRSuperellipse(rse), isTrue);
    expect(
      DrawList2D.supportsRSuperellipse(
        ui.RSuperellipse.fromRectAndCorners(
          const ui.Rect.fromLTWH(0, 0, 10, 10),
          topLeft: const ui.Radius.circular(2),
        ),
      ),
      isFalse,
    );
    final list = DrawList2D()
      ..drawRSuperellipse(rse, const ui.Color(0xFFFFFFFF));
    final d = list.records.data;
    expect(d[7], CanvasShapeType.roundSuperellipse.index);
    expect(d.sublist(12, 16), [60, 50, 50, 30]);
  });

  test('the fill strip stays in the bounds and touches each side', () {
    final strip = superellipseFillStrip(100, 60, 50, 30, 12);
    var left = double.infinity, right = double.negativeInfinity;
    var top = double.infinity, bottom = double.negativeInfinity;
    for (var i = 0; i < strip.length; i += 2) {
      left = math.min(left, strip[i]);
      right = math.max(right, strip[i]);
      top = math.min(top, strip[i + 1]);
      bottom = math.max(bottom, strip[i + 1]);
    }
    expect(left, closeTo(50, 1e-6));
    expect(right, closeTo(150, 1e-6));
    expect(top, closeTo(30, 1e-6));
    expect(bottom, closeTo(90, 1e-6));
    // The strip starts at the top middle, then zig-zags across.
    expect(strip.sublist(0, 2), [100, 30]);
  });
}
