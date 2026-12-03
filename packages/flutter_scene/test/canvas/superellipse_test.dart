import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:scene_world_3d/src/canvas/superellipse.dart';
import 'package:flutter_scene/canvas.dart' show RSuperellipseToRRect2D;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:scene_world_3d/src/canvas/path_contours.dart' show PathVerb;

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
    expect(DrawList2D.supportsRSuperellipse(rse.toRRect2D()), isTrue);
    expect(
      DrawList2D.supportsRSuperellipse(
        ui.RSuperellipse.fromRectAndCorners(
          const ui.Rect.fromLTWH(0, 0, 10, 10),
          topLeft: const ui.Radius.circular(2),
        ).toRRect2D(),
      ),
      isFalse,
    );
    final list = DrawList2D()
      ..drawRSuperellipse(rse.toRRect2D(), const Rgba.fromArgb32(0xFFFFFFFF));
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

  group('uneven corners', () {
    final rse = ui.RSuperellipse.fromRectAndCorners(
      const ui.Rect.fromLTWH(10, 20, 100, 60),
      topRight: const ui.Radius.circular(16),
      bottomRight: const ui.Radius.elliptical(30, 12),
      bottomLeft: const ui.Radius.circular(6),
    );

    (double, double, double, double) bounds(List<double> points) {
      var left = double.infinity, right = double.negativeInfinity;
      var top = double.infinity, bottom = double.negativeInfinity;
      for (var i = 0; i < points.length; i += 2) {
        left = math.min(left, points[i]);
        right = math.max(right, points[i]);
        top = math.min(top, points[i + 1]);
        bottom = math.max(bottom, points[i + 1]);
      }
      return (left, top, right, bottom);
    }

    bool has(List<double> points, double x, double y) {
      for (var i = 0; i < points.length; i += 2) {
        if ((points[i] - x).abs() < 1e-9 && (points[i + 1] - y).abs() < 1e-9) {
          return true;
        }
      }
      return false;
    }

    test('the contour fills the bounds and keeps the sharp corner', () {
      final contour = superellipseContourOf(rse.toRRect2D());
      expect(contour.closed, isTrue);
      final points = contour.points;
      final (l, t, r, b) = bounds(points);
      expect(l, closeTo(10, 1e-6));
      expect(t, closeTo(20, 1e-6));
      expect(r, closeTo(110, 1e-6));
      expect(b, closeTo(80, 1e-6));
      expect(has(points, 10, 20), isTrue);
      // Rounded corners stay off their corner points.
      expect(has(points, 110, 20), isFalse);
      expect(has(points, 110, 80), isFalse);
    });

    test('the fill strip fills the bounds and keeps the sharp corner', () {
      final strip = superellipseFillStripOf(rse.toRRect2D());
      final (l, t, r, b) = bounds(strip);
      expect(l, closeTo(10, 1e-6));
      expect(t, closeTo(20, 1e-6));
      expect(r, closeTo(110, 1e-6));
      expect(b, closeTo(80, 1e-6));
      expect(has(strip, 10, 20), isTrue);
      expect(has(strip, 110, 80), isFalse);
    });

    test('radii too large for their sides scale down together', () {
      final big = ui.RSuperellipse.fromRectAndCorners(
        const ui.Rect.fromLTWH(0, 0, 40, 40),
        topLeft: const ui.Radius.circular(30),
        topRight: const ui.Radius.circular(30),
        bottomRight: const ui.Radius.circular(10),
      );
      final (l, t, r, b) = bounds(superellipseFillStripOf(big.toRRect2D()));
      expect((l, t, r, b), (0, 0, 40, 40));
      // The square bottom left corner survives the scaling.
      expect(has(superellipseContourOf(big.toRRect2D()).points, 0, 40), isTrue);
    });

    test('elliptical corners alike mirror one quadrant', () {
      final ellipse = ui.RSuperellipse.fromRectXY(
        const ui.Rect.fromLTWH(-50, -20, 100, 40),
        24,
        8,
      );
      final strip = superellipseFillStripOf(ellipse.toRRect2D());
      // Mirror images across both axes.
      for (var i = 0; i < strip.length; i += 2) {
        final x = strip[i], y = strip[i + 1];
        expect(has(strip, -x, y) || x.abs() < 1e-9, isTrue);
        expect(has(strip, x, -y) || y.abs() < 1e-9, isTrue);
      }
    });
  });
  test('a draw list fills uneven corners a quadrant a shape', () {
    final rse = ui.RSuperellipse.fromRectAndCorners(
      const ui.Rect.fromLTWH(10, 20, 100, 60),
      topRight: const ui.Radius.circular(16),
      bottomRight: const ui.Radius.elliptical(30, 12),
    );
    final list = DrawList2D()
      ..drawRSuperellipse(rse.toRRect2D(), const Rgba.fromArgb32(0xFFFFFFFF));
    final d = list.records.data;
    expect(list.records.runCount, 1);
    for (var i = 0; i < 4; i++) {
      final o = i * 2 * kQuadRecordFloats;
      expect(d[o + 7], CanvasShapeType.superellipseQuadrant.index);
      expect(d[o + 6], i << kShapeFlagQuadrantShift);
      expect(d.sublist(o + 12, o + 16), [60, 50, 50, 30]);
      // Top and bottom split where the corners' widths divide each side,
      // left and right where their heights do, from the center; the left
      // side's sharp corners split it in the middle.
      expect(d[o + 20], closeTo(-50, 1e-6));
      expect(d[o + 21], closeTo(-50, 1e-6));
      expect(d[o + 22], 0);
      expect(d[o + 23], closeTo(16 / 28 * 60 - 30, 1e-4));
    }
    // The top left corner is sharp; the top right one rounds.
    final topLeft = 3 * 2 * kQuadRecordFloats;
    final topRight = 1 * 2 * kQuadRecordFloats;
    expect(d[topLeft + 18], 0);
    expect(d[topRight + 18], greaterThan(2));
  });
}
