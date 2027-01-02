import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/canvas/canvas_path.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_core/src/base/geometry.dart' show Rgba;

void main() {
  const color = Rgba.fromArgb32(0xFF3080F0);

  CanvasPath diamond() => CanvasPath()
    ..moveTo(5, 0)
    ..lineTo(10, 5)
    ..lineTo(5, 10)
    ..lineTo(0, 5)
    ..close();

  // Three points, since a two point path draws as an analytic line.
  CanvasPath straight() => CanvasPath()
    ..moveTo(0, 0)
    ..lineTo(20, 0)
    ..lineTo(40, 0);

  int flags(DrawList2D list, int record) =>
      list.records.data[record * kQuadRecordFloats + 6].toInt();
  double depth(DrawList2D list, int record) =>
      list.records.data[record * kQuadRecordFloats + 7];

  test('a smoothed fill draws each ramp once, then its interior under '
      'them', () {
    final list = DrawList2D()
      ..drawCanvasPath(diamond(), color, smoothEdges: true);
    expect(list.length, 6);
    expect(list.runCount, 1);
    expect(list.records.run(0).preventOverdraw, isTrue);
    expect(list.records.needsDepth, isTrue);
    // A ring's ramps share their ends, so none takes a depth pass.
    const ramp =
        kQuadFlagSolid |
        kQuadFlagEdgeRamp |
        kQuadFlagCenteredRamp |
        kQuadFlagRampSinglePass;
    for (var r = 0; r < 4; r++) {
      expect(flags(list, r), ramp);
    }
    for (var r = 4; r < 6; r++) {
      expect(flags(list, r), kQuadFlagSolid | kQuadFlagTriangle);
    }
    // One draw's records share its step, the interior at its lowest level.
    for (var r = 0; r < 6; r++) {
      expect(depth(list, r), kOverdrawDepthStep);
    }
  });

  test('each smoothed draw takes the next depth step', () {
    final list = DrawList2D()
      ..drawCanvasPath(diamond(), color, smoothEdges: true)
      ..drawCanvasPath(diamond(), color, smoothEdges: true);
    expect(depth(list, 0), kOverdrawDepthStep);
    expect(depth(list, 6), 2 * kOverdrawDepthStep);
  });

  test('a smoothed stroke draws first, above its ramps', () {
    final line = CanvasPath()
      ..moveTo(0, 0)
      ..lineTo(40, 0)
      ..lineTo(40, 30);
    final plain = DrawList2D()..drawCanvasPath(line, color, strokeWidth: 6);
    final list = DrawList2D()
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    final triangles = plain.length;
    expect(list.length, greaterThan(triangles));
    // The stroke's triangles lead, at the level no ramp reaches.
    for (var r = 0; r < triangles; r++) {
      expect(flags(list, r), kQuadFlagSolid | kQuadFlagTriangle);
      expect(
        depth(list, r),
        kOverdrawDepthStep + kOverdrawTopLevel * kOverdrawDepthLevel,
      );
    }
    // Then the depth passes of the ramps that may overlap, then the ramps
    // that take one pass, then the color passes of the first.
    const ramp = kQuadFlagSolid | kQuadFlagEdgeRamp;
    final kinds = [
      for (var r = triangles; r < list.length; r++) flags(list, r),
    ];
    final depthPasses = kinds
        .takeWhile((f) => f == ramp | kQuadFlagRampDepthPass)
        .length;
    final singles = kinds
        .skip(depthPasses)
        .takeWhile((f) => f == ramp | kQuadFlagRampSinglePass)
        .length;
    expect(depthPasses, greaterThanOrEqualTo(2));
    expect(singles, greaterThan(0));
    expect(kinds.length, 2 * depthPasses + singles);
    expect(kinds.skip(depthPasses + singles), everyElement(ramp));
    for (var r = triangles; r < list.length; r++) {
      expect(depth(list, r), kOverdrawDepthStep);
    }
    // Inside the corner the two sides cross away from any shared point, so
    // both take a depth pass: the first segment's lower side and the
    // second's left.
    final d = list.records.data;
    var lower = false, left = false;
    for (var r = triangles; r < triangles + depthPasses; r++) {
      final o = r * kQuadRecordFloats;
      if (d[o + 5] == 2.5 && d[o + 1] == 0 && d[o] != 0) lower = true;
      if (d[o + 4] == 37.5 && d[o] == 0 && d[o + 1] != 0) left = true;
    }
    expect(lower, isTrue);
    expect(left, isTrue);
  });

  test('ramps kept in a path\'s space match ramps worked out where it '
      'draws', () {
    final curve = CanvasPath()
      ..moveTo(0, 0)
      ..lineTo(30, 4)
      ..lineTo(34, 40)
      ..cubicTo(50, 60, 70, -10, 90, 30);
    final blob = CanvasPath()
      ..moveTo(5, 0)
      ..cubicTo(30, -8, 42, 12, 30, 30)
      ..lineTo(12, 18)
      ..lineTo(0, 26)
      ..close();
    void curvy(DrawList2D list) {
      list
        ..drawCanvasPath(blob, color, smoothEdges: true)
        ..drawCanvasPath(
          curve,
          color,
          strokeWidth: 5,
          join: StrokeJoin2D.round,
          cap: StrokeCap2D.round,
          smoothEdges: true,
        );
    }

    // Transforms a double applies exactly. A turn rounds points that were
    // in line out of it, and a ramp at such a point may then miter another
    // way, so turns are checked against the kept ramps below.
    final exact = <void Function(DrawList2D)>[
      (list) {},
      (list) => list.translate(13.25, -7.5),
      (list) => list.scale(-2, 2),
    ];
    for (final (index, transform) in exact.indexed) {
      // Drawn twice, so the second draw reads what the first kept.
      DrawList2D.cachePathRamps = true;
      final kept = DrawList2D();
      transform(kept);
      curvy(kept);
      final first = kept.length;
      curvy(kept);
      DrawList2D.cachePathRamps = false;
      final fresh = DrawList2D();
      transform(fresh);
      curvy(fresh);
      DrawList2D.cachePathRamps = true;
      expect(kept.length, 2 * first, reason: 'case $index');
      expect(fresh.length, first, reason: 'case $index');
      final a = kept.records.data, b = fresh.records.data;
      for (var pass = 0; pass < 2; pass++) {
        for (var i = 0; i < first * kQuadRecordFloats; i++) {
          // Depth differs between a list's two draws.
          if (i % kQuadRecordFloats == 7) continue;
          expect(
            a[pass * first * kQuadRecordFloats + i],
            closeTo(b[i], 1e-4 * (1 + b[i].abs())),
            reason: 'float $i of pass $pass, case $index',
          );
        }
      }
    }
  });

  test('kept ramps turn and scale with the transform', () {
    final path = CanvasPath()
      ..moveTo(0, 0)
      ..lineTo(40, 0)
      ..lineTo(40, 30);
    void draw(DrawList2D list) => list.drawCanvasPath(
      path,
      color,
      strokeWidth: 6,
      join: StrokeJoin2D.round,
      smoothEdges: true,
    );
    // Scaled by two both times, so both flatten and narrow alike.
    const angle = 0.7;
    final c = math.cos(angle), s = math.sin(angle);
    final base = DrawList2D()..scale(2, 2);
    draw(base);
    final turned = DrawList2D()
      ..translate(40, 10)
      ..rotate(angle)
      ..scale(2, 2);
    draw(turned);
    expect(turned.length, base.length);
    final a = base.records.data, b = turned.records.data;
    var ramps = 0;
    for (var r = 0; r < base.length; r++) {
      final o = r * kQuadRecordFloats;
      expect(b[o + 6], a[o + 6]);
      if (a[o + 6].toInt() & kQuadFlagEdgeRamp == 0) continue;
      ramps++;
      // The base list's ramp, turned.
      (double, double) turn(double x, double y) =>
          (c * x - s * y, s * x + c * y);
      final (ox, oy) = turn(a[o + 4], a[o + 5]);
      expect(b[o + 4], closeTo(ox + 40, 1e-4));
      expect(b[o + 5], closeTo(oy + 10, 1e-4));
      final (ex, ey) = turn(a[o], a[o + 1]);
      expect(b[o], closeTo(ex, 1e-4));
      expect(b[o + 1], closeTo(ey, 1e-4));
      // Normals turn and keep their lengths.
      for (final k in [8, 10]) {
        final (nx, ny) = turn(a[o + k], a[o + k + 1]);
        expect(b[o + k], closeTo(nx, 1e-5));
        expect(b[o + k + 1], closeTo(ny, 1e-5));
      }
    }
    expect(ramps, greaterThan(8));
  });

  test('a straight stroke\'s ramps take one pass each', () {
    final list = DrawList2D()
      ..drawCanvasPath(straight(), color, strokeWidth: 6, smoothEdges: true);
    for (var r = 0; r < list.length; r++) {
      final f = flags(list, r);
      if (f & kQuadFlagEdgeRamp == 0) continue;
      expect(f & kQuadFlagRampSinglePass, kQuadFlagRampSinglePass);
    }
  });

  test('a smoothed stroke is a pixel narrower than the stroke', () {
    final line = straight();
    double halfWidth(DrawList2D list) {
      var top = 0.0;
      final d = list.records.data;
      for (var r = 0; r < list.length; r++) {
        final o = r * kQuadRecordFloats;
        if (d[o + 6].toInt() & kQuadFlagTriangle == 0) continue;
        for (final y in [d[o + 1], d[o + 3], d[o + 5]]) {
          if (y.abs() > top) top = y.abs();
        }
      }
      return top;
    }

    final plain = DrawList2D()..drawCanvasPath(line, color, strokeWidth: 6);
    final smooth = DrawList2D()
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    expect(halfWidth(plain), closeTo(3, 1e-6));
    expect(halfWidth(smooth), closeTo(2.5, 1e-6));
    // At twice the scale a pixel is half a unit.
    final scaled = DrawList2D()
      ..scale(2, 2)
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    expect(halfWidth(scaled), closeTo(2 * 2.75, 1e-6));
    // A list in logical pixels on a denser target narrows by a target
    // pixel, whether its curve scale says so or only its pixel ratio does.
    final dense = DrawList2D()
      ..layerPixelRatio = 2.5
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    expect(halfWidth(dense), closeTo(3 - 0.5 / 2.5, 1e-6));
    final denseCurves = DrawList2D()
      ..layerPixelRatio = 2.5
      ..curveScale = 2.5
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    expect(halfWidth(denseCurves), closeTo(3 - 0.5 / 2.5, 1e-6));
  });

  test('a stroke ramp points away from the stroke', () {
    final line = straight();
    final list = DrawList2D()
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    final d = list.records.data;
    var sides = 0;
    for (var r = 0; r < list.length; r++) {
      final o = r * kQuadRecordFloats;
      if (d[o + 6].toInt() & kQuadFlagEdgeRamp == 0) continue;
      // A ramp along a side runs in x, and points to its own side in y.
      if (d[o] == 0 || d[o + 1] != 0) continue;
      sides++;
      expect(d[o + 5].abs(), closeTo(2.5, 1e-6));
      for (final k in [9, 11]) {
        expect(d[o + k] * d[o + 5], greaterThan(0));
      }
    }
    expect(sides, greaterThanOrEqualTo(4));
  });

  test('smooth edges fall back outside source-over', () {
    final list = DrawList2D()
      ..blendMode = BlendMode2D.plus
      ..drawCanvasPath(diamond(), color, smoothEdges: true);
    // Two triangles and a ramp outside each edge, with no depth.
    expect(list.length, 6);
    expect(list.records.needsDepth, isFalse);
    expect(flags(list, 2), kQuadFlagSolid | kQuadFlagEdgeRamp);
  });

  test('a clear color and a flattened fill draw nothing', () {
    final list = DrawList2D()
      ..drawCanvasPath(diamond(), const Rgba.fromArgb32(0x003080F0))
      ..scale(1, 0)
      ..drawCanvasPath(diamond(), color);
    expect(list.length, 0);
  });

  test('appended lists keep their levels above the records before them', () {
    final line = straight();
    final source = DrawList2D()
      ..drawCanvasPath(line, color, strokeWidth: 6, smoothEdges: true);
    final target = QuadRecordList();
    for (var i = 0; i < 2; i++) {
      target.appendTransformed(
        source.records,
        a: 1,
        b: 0,
        c: 0,
        d: 1,
        tx: 0,
        ty: 0,
      );
    }
    const top = kOverdrawTopLevel * kOverdrawDepthLevel;
    final n = source.length;
    expect(target.data[7], kOverdrawDepthStep + top);
    expect(target.data[(n - 1) * kQuadRecordFloats + 7], kOverdrawDepthStep);
    expect(
      target.data[n * kQuadRecordFloats + 7],
      2 * kOverdrawDepthStep + top,
    );
    expect(
      target.data[(2 * n - 1) * kQuadRecordFloats + 7],
      2 * kOverdrawDepthStep,
    );
  });

  test('every record depth is exact in a float where the shader puts it', () {
    final f = Float32List(1);
    for (final step in [1, 2, 1000, kMaxOverdrawDepths]) {
      for (final level in [
        0,
        2,
        117,
        119,
        kOverdrawSinglePassLevel,
        kOverdrawTopLevel,
      ]) {
        final depth = step * kOverdrawDepthStep + level * kOverdrawDepthLevel;
        f[0] = depth;
        expect(f[0], depth);
        f[0] = 0.75 + depth;
        expect(f[0], 0.75 + depth);
        expect(f[0], lessThan(1));
      }
    }
  });
}
