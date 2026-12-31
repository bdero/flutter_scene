import 'dart:ui' as ui;

import 'package:scene3d/src/canvas/draw_list_2d.dart';
import 'package:scene3d/src/canvas/quad_records.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/canvas/canvas_types.dart';
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:flutter_scene/canvas.dart' show DrawList2DPaths;

void main() {
  const color = Rgba.fromArgb32(0xFF3080F0);

  test('a quadrilateral path fills as two triangles', () {
    final path = ui.Path()
      ..addPolygon(const [
        ui.Offset(0, 0),
        ui.Offset(10, 0),
        ui.Offset(12, 10),
        ui.Offset(0, 10),
      ], true);
    final list = DrawList2D();
    expect(list.drawPath(path, color), isTrue);
    expect(list.length, 2);
  });

  test('rect and line paths draw as a rect and a line', () {
    final rect = ui.Path()
      ..addPolygon(const [
        ui.Offset(0, 0),
        ui.Offset(10, 0),
        ui.Offset(10, 10),
        ui.Offset(0, 10),
      ], true);
    final line = ui.Path()
      ..moveTo(0, 0)
      ..lineTo(20, 5);
    final list = DrawList2D()
      ..drawPath(rect, color)
      ..drawPath(line, color, strokeWidth: 2);
    // One analytic shape each, as Flutter's display list draws them.
    expect(list.length, 2);
    expect(list.records.run(0).kind, CanvasRecordKind.shape);
    // An open rect is a rect when filled, a path when stroked.
    final open = ui.Path()
      ..addPolygon(const [
        ui.Offset(0, 0),
        ui.Offset(10, 0),
        ui.Offset(10, 10),
        ui.Offset(0, 10),
      ], false);
    final stroked = DrawList2D()..drawPath(open, color, strokeWidth: 2);
    expect(stroked.records.run(0).kind, CanvasRecordKind.quad);
  });

  test('an even-odd ring fills around its hole', () {
    final path = ui.Path()
      ..fillType = ui.PathFillType.evenOdd
      ..addRect(const ui.Rect.fromLTWH(0, 0, 30, 30))
      ..addRect(const ui.Rect.fromLTWH(10, 10, 10, 10));
    final list = DrawList2D();
    expect(list.drawPath(path, color), isTrue);
    // A square with a square hole needs eight triangles.
    expect(list.length, 8);
  });

  test('curves flatten by the scale bucket and reuse it below', () {
    final path = ui.Path()..addOval(const ui.Rect.fromLTWH(0, 0, 100, 100));
    final small = DrawList2D()..drawPath(path, color);
    final same = DrawList2D()
      ..scale(1.6, 1.6)
      ..drawPath(path, color);
    final big = DrawList2D()
      ..scale(8, 8)
      ..drawPath(path, color);
    // 1.6 rounds up to the same bucket as 2 does, past 1's.
    final two = DrawList2D()
      ..scale(2, 2)
      ..drawPath(path, color);
    expect(same.length, two.length);
    expect(small.length, lessThan(two.length));
    expect(big.length, greaterThan(two.length));
  });

  test('a stroke draws a strip, and a thin translucent one fades', () {
    final path = ui.Path()
      ..moveTo(0, 0)
      ..lineTo(40, 0)
      ..lineTo(40, 30);
    final list = DrawList2D()
      ..drawPath(path, color, strokeWidth: 4, join: StrokeJoin2D.round);
    expect(list.length, greaterThan(4));
    final thin = DrawList2D()..drawPath(path, color, strokeWidth: 0.25);
    // Records hold premultiplied color; a quarter-pixel stroke fades to half.
    final alpha = thin.records.data[15];
    expect(alpha, closeTo(0.5, 1e-6));
  });

  test('smooth edges ring each boundary with outward ramps', () {
    // A diamond, which unlike an axis-aligned square draws as a path.
    final path = ui.Path()
      ..addPolygon(const [
        ui.Offset(5, 0),
        ui.Offset(10, 5),
        ui.Offset(5, 10),
        ui.Offset(0, 5),
      ], true);
    final list = DrawList2D()..drawPath(path, color, smoothEdges: true);
    // A ramp per edge for the depth pass, another for the color pass, then
    // the two fill triangles.
    expect(list.length, 10);
    final d = list.records.data;
    for (var r = 0; r < 8; r++) {
      final o = r * kQuadRecordFloats;
      expect(d[o + 6].toInt() & kQuadFlagEdgeRamp, kQuadFlagEdgeRamp);
      // Each edge's mitered normals point away from the diamond's middle.
      final ox = d[o + 4], oy = d[o + 5];
      final nx = d[o + 8], ny = d[o + 9];
      expect((ox - 5) * nx + (oy - 5) * ny, greaterThan(0));
    }
  });
}
