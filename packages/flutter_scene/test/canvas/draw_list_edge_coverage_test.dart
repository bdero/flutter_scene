import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene3d/src/canvas/canvas_path.dart';
import 'package:scene3d/src/canvas/canvas_types.dart';
import 'package:scene3d/src/canvas/draw_list_2d.dart';
import 'package:scene3d/src/canvas/quad_records.dart';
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

  test('a smoothed fill draws its ramps twice, then its interior under '
      'them', () {
    final list = DrawList2D()
      ..drawCanvasPath(diamond(), color, smoothEdges: true);
    expect(list.length, 10);
    expect(list.runCount, 1);
    expect(list.records.run(0).preventOverdraw, isTrue);
    expect(list.records.needsDepth, isTrue);
    const ramp = kQuadFlagSolid | kQuadFlagEdgeRamp | kQuadFlagCenteredRamp;
    for (var r = 0; r < 4; r++) {
      expect(flags(list, r), ramp | kQuadFlagRampDepthPass);
      expect(flags(list, r + 4), ramp);
    }
    for (var r = 8; r < 10; r++) {
      expect(flags(list, r), kQuadFlagSolid | kQuadFlagTriangle);
    }
    // One draw's records share its step, the interior at its lowest level.
    for (var r = 0; r < 10; r++) {
      expect(depth(list, r), kOverdrawDepthStep);
    }
  });

  test('each smoothed draw takes the next depth step', () {
    final list = DrawList2D()
      ..drawCanvasPath(diamond(), color, smoothEdges: true)
      ..drawCanvasPath(diamond(), color, smoothEdges: true);
    expect(depth(list, 0), kOverdrawDepthStep);
    expect(depth(list, 10), 2 * kOverdrawDepthStep);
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
    // Then every ramp's depth pass, then every ramp's color pass.
    final ramps = (list.length - triangles) ~/ 2;
    expect(ramps * 2, list.length - triangles);
    for (var r = 0; r < ramps; r++) {
      const ramp = kQuadFlagSolid | kQuadFlagEdgeRamp;
      expect(flags(list, triangles + r), ramp | kQuadFlagRampDepthPass);
      expect(flags(list, triangles + ramps + r), ramp);
      expect(depth(list, triangles + r), kOverdrawDepthStep);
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
      for (final level in [0, 2, 123, 125, kOverdrawTopLevel]) {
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
