import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_3d/src/canvas/canvas_gradient.dart';
import 'package:scene_3d/src/canvas/canvas_path.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/canvas_types.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:vector_math/vector_math.dart' show Vector2;
import 'package:flutter_scene/canvas.dart' show CanvasPathToPath;

const _color = Rgba.fromArgb32(0xFF3080F0);
const _red = Rgba.fromArgb32(0xFFFF0000);
const _blue = Rgba.fromArgb32(0xFF0000FF);

CanvasPath _square(double x, double y, double size) => CanvasPath()
  ..moveTo(x, y)
  ..lineTo(x + size, y)
  ..lineTo(x + size, y + size)
  ..lineTo(x, y + size)
  ..close();

// The column-major 4x4 matrix of the affine map (a, b, c, d, tx, ty).
Float64List _matrix(
  double a,
  double b,
  double c,
  double d,
  double tx,
  double ty,
) => Float64List.fromList([
  a, b, 0, 0, //
  c, d, 0, 0,
  0, 0, 1, 0,
  tx, ty, 0, 1,
]);

// The shape records of [list] that are gradient triangles, as slot offsets.
List<int> _gradientTriangles(QuadRecordList records) => [
  for (var r = 0; r < records.runCount; r++)
    if (records.run(r).kind == CanvasRecordKind.shape)
      for (var i = 0; i < records.run(r).count; i++)
        if (records.data[(records.run(r).start + i * 2) * kQuadRecordFloats +
                7] ==
            CanvasShapeType.gradientTriangle.index)
          (records.run(r).start + i * 2) * kQuadRecordFloats,
];

void main() {
  group('CanvasPath', () {
    test('keeps contours as given, closing and reopening as dart:ui does', () {
      final path = CanvasPath()
        ..lineTo(10, 0)
        ..lineTo(10, 10)
        ..close()
        ..lineTo(0, 10);
      final contours = path.contours;
      expect(contours, hasLength(2));
      // A segment with no contour started begins at the origin.
      expect(contours[0].points, [0, 0, 10, 0, 10, 10]);
      expect(contours[0].closed, isTrue);
      // After a close, the next segment starts where the contour began.
      expect(contours[1].points, [0, 0, 0, 10]);
      expect(contours[1].closed, isFalse);
    });

    test('drops a lone move and keeps curve verbs and weights', () {
      final path = CanvasPath()
        ..moveTo(5, 5)
        ..moveTo(0, 0)
        ..quadraticBezierTo(5, 10, 10, 0)
        ..conicTo(15, -5, 20, 0, 0.5)
        ..cubicTo(25, 5, 30, 5, 35, 0);
      final contour = path.contours.single;
      expect(contour.verbs, [PathVerb.quad, PathVerb.conic, PathVerb.cubic]);
      expect(contour.weights, [0.5]);
      expect(path.getBounds(), const Rect2D.fromLTRB(0, -5, 35, 10));
    });

    test('measures its bounds once until it changes', () {
      final path = CanvasPath()
        ..moveTo(2, 3)
        ..lineTo(10, 7);
      final bounds = path.getBounds();
      expect(bounds, const Rect2D.fromLTRB(2, 3, 10, 7));
      expect(identical(path.getBounds(), bounds), isTrue);
      path.quadraticBezierTo(20, -4, 12, 5);
      expect(path.getBounds(), const Rect2D.fromLTRB(2, -4, 20, 7));
      path.close();
      expect(path.getBounds(), const Rect2D.fromLTRB(2, -4, 20, 7));
      // A lone move adds nothing until a segment follows it.
      path.moveTo(-50, -50);
      expect(path.getBounds(), const Rect2D.fromLTRB(2, -4, 20, 7));
      path.lineTo(-40, 0);
      expect(path.getBounds(), const Rect2D.fromLTRB(-50, -50, 20, 7));
      path.reset();
      expect(path.getBounds(), Rect2D.zero);
    });

    test('bumps its version on every change', () {
      final path = CanvasPath();
      final versions = <int>{path.version};
      path.moveTo(0, 0);
      versions.add(path.version);
      path.lineTo(1, 1);
      versions.add(path.version);
      path.close();
      versions.add(path.version);
      path.reset();
      versions.add(path.version);
      expect(versions, hasLength(5));
      expect(path.isEmpty, isTrue);
    });

    test('converts to a dart:ui path with the same bounds', () {
      final path = CanvasPath(fillType: PathFillType2D.evenOdd)
        ..moveTo(0, 0)
        ..cubicTo(10, -10, 20, 10, 30, 0)
        ..lineTo(30, 20)
        ..close();
      final converted = path.toPath();
      expect(converted.fillType, ui.PathFillType.evenOdd);
      expect(converted.getBounds().left, closeTo(0, 1e-9));
      expect(converted.getBounds().right, closeTo(30, 1e-9));
      expect(converted.getBounds().bottom, closeTo(20, 1e-9));
    });
  });

  group('drawCanvasPath', () {
    test('fills a polygon as triangles, as drawPath does', () {
      final path = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(10, 0)
        ..lineTo(12, 10)
        ..lineTo(0, 10)
        ..close();
      final list = DrawList2D();
      expect(list.drawCanvasPath(path, _color), isTrue);
      expect(list.length, 2);
    });

    test('draws a rect path as a rect, closed by a line or not', () {
      final ending = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(10, 0)
        ..lineTo(10, 10)
        ..lineTo(0, 10)
        ..lineTo(0, 0)
        ..close();
      for (final path in [_square(0, 0, 10), ending]) {
        final list = DrawList2D()..drawCanvasPath(path, _color);
        expect(list.length, 1);
        expect(list.records.run(0).kind, CanvasRecordKind.shape);
      }
    });

    test('fills an even-odd ring around its hole', () {
      final path = _square(0, 0, 30);
      final hole = _square(10, 10, 10);
      for (final c in hole.contours) {
        final p = c.points;
        path.moveTo(p[0], p[1]);
        for (var i = 2; i < p.length; i += 2) {
          path.lineTo(p[i], p[i + 1]);
        }
        path.close();
      }
      path.fillType = PathFillType2D.evenOdd;
      final list = DrawList2D()..drawCanvasPath(path, _color);
      expect(list.length, 8);
    });

    test('draws a changed path from its new geometry', () {
      final path = _square(0, 0, 10);
      final list = DrawList2D()..drawCanvasPath(path, _color);
      final before = list.records.layerBounds()!;
      path
        ..reset()
        ..moveTo(0, 0)
        ..lineTo(40, 0)
        ..lineTo(0, 40)
        ..close();
      list
        ..reset()
        ..drawCanvasPath(path, _color);
      final after = list.records.layerBounds()!;
      expect(before.$3, 10);
      expect(after.$3, 40);
    });
  });

  group('gradient geometry', () {
    // The linear gradient's t at (x, y) from its definition.
    double definitionT(CanvasGradient g, double x, double y) {
      var px = x, py = y;
      final m = g.transform;
      if (m != null) {
        final a = m[0], b = m[1], c = m[4], d = m[5];
        final det = a * d - b * c;
        final dx = x - m[12], dy = y - m[13];
        px = (d * dx - c * dy) / det;
        py = (-b * dx + a * dy) / det;
      }
      final ex = g.b.x - g.a.x, ey = g.b.y - g.a.y;
      return ((px - g.a.x) * ex + (py - g.a.y) * ey) / (ex * ex + ey * ey);
    }

    double geometryT(GradientGeometry g, double x, double y) {
      final ex = g.x1 - g.x0, ey = g.y1 - g.y0;
      return ((x - g.x0) * ex + (y - g.y0) * ey) / (ex * ex + ey * ey);
    }

    test('folds any transform of a linear gradient into its points', () {
      final g = CanvasGradient.linear(Vector2(1, 2), Vector2(7, 3), [
        _red,
        _blue,
      ], transform: _matrix(2, 0.5, -0.3, 1.5, 4, -6));
      final geometry = g.geometry;
      expect(geometry.frame, isNull);
      expect(geometry.fitsShapes, isTrue);
      for (final (x, y) in [(0.0, 0.0), (10.0, -3.0), (-4.0, 8.0)]) {
        expect(geometryT(geometry, x, y), closeTo(definitionT(g, x, y), 1e-9));
      }
    });

    test('folds a turned and evenly scaled radial gradient', () {
      final angle = 0.7;
      final g = CanvasGradient.radial(
        Vector2(3, 4),
        5,
        [_red, _blue],
        transform: _matrix(
          2 * math.cos(angle),
          2 * math.sin(angle),
          -2 * math.sin(angle),
          2 * math.cos(angle),
          10,
          20,
        ),
      );
      final geometry = g.geometry;
      expect(geometry.frame, isNull);
      expect(geometry.kind, 2);
      expect(geometry.x1, closeTo(10, 1e-9));
      final cx = 2 * (3 * math.cos(angle) - 4 * math.sin(angle)) + 10;
      expect(geometry.x0, closeTo(cx, 1e-9));
    });

    test('keeps the frame of an unevenly scaled or focal gradient', () {
      final stretched = CanvasGradient.radial(Vector2.zero(), 5, [
        _red,
        _blue,
      ], transform: _matrix(2, 0, 0, 1, 0, 0));
      expect(stretched.geometry.frame, isNotNull);
      expect(stretched.geometry.fitsShapes, isFalse);
      final focal = CanvasGradient.radial(Vector2.zero(), 5, [
        _red,
        _blue,
      ], focal: Vector2(1, 1));
      expect(focal.geometry.kind, 3);
      expect(focal.geometry.fitsShapes, isFalse);
      // A focal point at the center is a plain radial gradient.
      final centered = CanvasGradient.radial(Vector2.zero(), 5, [
        _red,
        _blue,
      ], focal: Vector2.zero());
      expect(centered.geometry.kind, 2);
    });
  });

  group('gradient paths', () {
    test('fill as gradient triangles bounded by the path', () {
      final g = CanvasGradient.linear(Vector2.zero(), Vector2(10, 0), [
        _red,
        _blue,
      ]);
      final list = DrawList2D()
        ..drawCanvasPath(_square(0, 0, 10), _color, gradient: g);
      final records = list.records;
      expect(_gradientTriangles(records), hasLength(2));
      expect(records.layerBounds(), (0, 0, 10, 10));
    });

    test('map their corners into a gradient frame that lands in place', () {
      final g = CanvasGradient.radial(Vector2.zero(), 5, [
        _red,
        _blue,
      ], transform: _matrix(2, 0, 0.5, 1, 3, 4));
      final list = DrawList2D()
        ..translate(100, 50)
        ..drawCanvasPath(_square(0, 0, 10), _color, gradient: g);
      final records = list.records;
      final d = records.data;
      final layer = <(double, double)>[];
      for (final o in _gradientTriangles(records)) {
        for (var k = 12; k < 18; k += 2) {
          final lx = d[o + k], ly = d[o + k + 1];
          layer.add((
            d[o + 4] + d[o] * lx + d[o + 2] * ly,
            d[o + 5] + d[o + 1] * lx + d[o + 3] * ly,
          ));
        }
      }
      // Every corner, mapped back through the record's frame, is a corner
      // of the translated square.
      for (final (x, y) in layer) {
        expect(
          [100.0, 110.0].any((c) => (x - c).abs() < 1e-3) &&
              [50.0, 60.0].any((c) => (y - c).abs() < 1e-3),
          isTrue,
          reason: '($x, $y)',
        );
      }
    });

    test('a stroke draws gradient triangles too', () {
      final g = CanvasGradient.linear(Vector2.zero(), Vector2(10, 0), [
        _red,
        _blue,
      ]);
      final path = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(40, 0);
      final list = DrawList2D()
        ..drawCanvasPath(path, _color, strokeWidth: 4, gradient: g);
      expect(_gradientTriangles(list.records), hasLength(2));
    });
  });

  group('path clips', () {
    test('raise the stencil, clip what follows, and lower on restore', () {
      final list = DrawList2D()
        ..save()
        ..clipCanvasPath(_square(0, 0, 10))
        ..drawRect(const Rect2D.fromLTWH(0, 0, 20, 20), _color)
        ..restore()
        ..drawRect(const Rect2D.fromLTWH(0, 0, 20, 20), _color);
      final records = list.records;
      expect(records.needsStencil, isTrue);
      final runs = [for (var r = 0; r < records.runCount; r++) records.run(r)];
      expect(
        [for (final r in runs) (r.clipLevel, r.clipWrite)],
        [(0, 1), (1, 0), (1, -1), (0, 0)],
      );
      expect(records.clipLevel, 0);
    });

    test('nest, lowering the inner clip first', () {
      final list = DrawList2D()
        ..save()
        ..clipCanvasPath(_square(0, 0, 10))
        ..clipCanvasPath(_square(5, 5, 10))
        ..drawRect(const Rect2D.fromLTWH(0, 0, 20, 20), _color)
        ..restore();
      final records = list.records;
      final runs = [for (var r = 0; r < records.runCount; r++) records.run(r)];
      expect(
        [for (final r in runs) (r.clipLevel, r.clipWrite)],
        [(0, 1), (1, 1), (2, 0), (2, -1), (1, -1)],
      );
    });

    test('a turned rect clip goes through the stencil', () {
      final list = DrawList2D()
        ..rotate(0.3)
        ..clipRect(const Rect2D.fromLTWH(0, 0, 10, 10));
      expect(list.records.needsStencil, isTrue);
    });
  });

  group('layers', () {
    test('stand in unlayered, faded, until the shaders load', () {
      final list = DrawList2D()
        ..saveLayer(opacity: 0.5)
        ..drawRect(const Rect2D.fromLTWH(0, 0, 10, 10), _color)
        ..restore();
      expect(list.provisional, isTrue);
      expect(list.length, 1);
      // Premultiplied alpha, halved.
      expect(list.records.data[15], closeTo(0.5, 1e-6));
      list.reset();
      expect(list.provisional, isFalse);
    });

    test('a mask has nothing to stand in for it', () {
      final list = DrawList2D()
        ..saveLayer(blendMode: BlendMode2D.dstIn, alphaFromLuminance: true)
        ..drawRect(const Rect2D.fromLTWH(0, 0, 10, 10), _color)
        ..restore();
      expect(list.length, 0);
    });

    test('restore their save depth and blend mode', () {
      final list = DrawList2D()..blendMode = BlendMode2D.plus;
      final count = list.saveCount;
      list.saveLayer(blendMode: BlendMode2D.dstOut);
      expect(list.blendMode, BlendMode2D.srcOver);
      list.restore();
      expect(list.saveCount, count);
      expect(list.blendMode, BlendMode2D.plus);
    });

    test('reject a blend mode fixed-function blending cannot draw', () {
      expect(
        () => DrawList2D().saveLayer(blendMode: BlendMode2D.multiply),
        throwsArgumentError,
      );
    });
  });
}
