import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/polygons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:flutter_scene_3d/src/canvas/path_recovery.dart';

Float64List _xy(List<double> values) => Float64List.fromList(values);

double _polygonArea(Float64List xy) {
  var area = 0.0;
  final n = xy.length ~/ 2;
  for (var i = 0; i < n; i++) {
    final j = (i + 1) % n;
    area += xy[i * 2] * xy[j * 2 + 1] - xy[j * 2] * xy[i * 2 + 1];
  }
  return area.abs() / 2;
}

double _trianglesArea(Float64List xy, Int32List triangles) {
  var total = 0.0;
  for (var i = 0; i < triangles.length; i += 3) {
    final a = triangles[i] * 2, b = triangles[i + 1] * 2;
    final c = triangles[i + 2] * 2;
    total +=
        ((xy[b] - xy[a]) * (xy[c + 1] - xy[a + 1]) -
                (xy[b + 1] - xy[a + 1]) * (xy[c] - xy[a]))
            .abs() /
        2;
  }
  return total;
}

void _expectPartition(Float64List xy) {
  final triangles = triangulateSimplePolygon(xy);
  expect(triangles, isNotNull);
  // Triangles inside a simple polygon whose areas sum to its area cover it
  // exactly once.
  expect(_trianglesArea(xy, triangles!), closeTo(_polygonArea(xy), 1e-9));
}

void main() {
  group('triangulateSimplePolygon', () {
    test('partitions convex and concave polygons', () {
      _expectPartition(_xy([0, 0, 10, 0, 10, 10, 0, 10]));
      // An L shape, clockwise.
      _expectPartition(_xy([0, 0, 0, 10, 4, 10, 4, 4, 10, 4, 10, 0]));
      // A comb with three teeth.
      _expectPartition(
        _xy([
          0,
          0,
          9,
          0,
          9,
          8,
          7,
          8,
          7,
          3,
          5,
          3,
          5,
          8,
          3,
          8,
          3,
          3,
          1,
          3,
          1,
          8,
          0,
          8,
        ]),
      );
      // A regular 40-gon.
      _expectPartition(
        Float64List.fromList([
          for (var i = 0; i < 40; i++) ...[
            math.cos(i * math.pi / 20) * 7.3 + 1.1,
            math.sin(i * math.pi / 20) * 7.3 - 2.2,
          ],
        ]),
      );
    });

    test('skips duplicate and collinear vertices', () {
      final xy = _xy([0, 0, 5, 0, 10, 0, 10, 0, 10, 10, 0, 10, 0, 0]);
      final triangles = triangulateSimplePolygon(xy)!;
      expect(triangles.length, 6);
      expect(_trianglesArea(xy, triangles), closeTo(100, 1e-9));
    });

    test('draws nothing for degenerate polygons', () {
      expect(triangulateSimplePolygon(_xy([0, 0, 5, 5])), isEmpty);
      expect(triangulateSimplePolygon(_xy([0, 0, 5, 5, 10, 10])), isEmpty);
    });

    test('refuses crossing and pinched polygons', () {
      // A bowtie.
      expect(
        triangulateSimplePolygon(_xy([0, 0, 10, 10, 10, 0, 0, 10])),
        isNull,
      );
      // A pentagram.
      expect(
        triangulateSimplePolygon(
          Float64List.fromList([
            for (var i = 0; i < 5; i++) ...[
              math.cos(i * 4 * math.pi / 5) * 10,
              math.sin(i * 4 * math.pi / 5) * 10,
            ],
          ]),
        ),
        isNull,
      );
      // A loop pinched off inside another, which fill rules treat apart.
      expect(
        triangulateSimplePolygon(
          _xy([0, 0, 10, 0, 10, 10, 0, 10, 0, 0, 2, 4, 4, 2]),
        ),
        isNull,
      );
    });

    test('splits polygons pinched into separate loops', () {
      // Two squares touching at a vertex.
      final xy = _xy([0, 0, 5, 0, 5, 5, 10, 5, 10, 10, 5, 10, 5, 5, 0, 5]);
      final triangles = triangulateSimplePolygon(xy)!;
      expect(triangles.length, 12);
      var area = 0.0;
      for (var t = 0; t < triangles.length; t += 3) {
        final a = triangles[t] * 2, b = triangles[t + 1] * 2;
        final c = triangles[t + 2] * 2;
        area +=
            ((xy[b] - xy[a]) * (xy[c + 1] - xy[a + 1]) -
                    (xy[b + 1] - xy[a + 1]) * (xy[c] - xy[a]))
                .abs() /
            2;
      }
      expect(area, 50);
    });
  });

  group('polygonsOfPath', () {
    void expectContour(Float64List actual, List<double> expected) {
      expect(actual.length, expected.length);
      for (var i = 0; i < expected.length; i++) {
        expect(actual[i], closeTo(expected[i], 1e-3), reason: 'value $i');
      }
    }

    test('recovers the corners of polygons and rects', () {
      final hexagon = [
        for (var i = 0; i < 6; i++)
          ui.Offset(
            30 + math.cos(i * math.pi / 3 + 0.2) * 12.5,
            40 + math.sin(i * math.pi / 3 + 0.2) * 12.5,
          ),
      ];
      final contours = polygonsOfPath(ui.Path()..addPolygon(hexagon, true))!;
      expect(contours, hasLength(1));
      expectContour(contours.single, [
        for (final p in hexagon) ...[p.dx, p.dy],
      ]);

      // Many shallow corners, 9 degrees each.
      final sides = [
        for (var i = 0; i < 40; i++)
          ui.Offset(
            130.4 + math.cos(i * math.pi / 20) * 18.7,
            27.3 + math.sin(i * math.pi / 20) * 18.7,
          ),
      ];
      expectContour(
        polygonsOfPath(ui.Path()..addPolygon(sides, true))!.single,
        [
          for (final p in sides) ...[p.dx, p.dy],
        ],
      );

      final rect = polygonsOfPath(
        ui.Path()..addRect(const ui.Rect.fromLTRB(1.5, 2.25, 20.75, 9)),
      )!;
      expectContour(rect.single, [1.5, 2.25, 20.75, 2.25, 20.75, 9, 1.5, 9]);
    });

    test('keeps open and multiple contours, and merges collinear corners', () {
      final path = ui.Path()
        ..moveTo(0, 0)
        ..lineTo(10, 0)
        ..lineTo(20, 0)
        ..lineTo(20, 10)
        ..moveTo(50, 50)
        ..lineTo(60, 50)
        ..lineTo(55, 58)
        ..close();
      final contours = polygonsOfPath(path)!;
      expect(contours, hasLength(2));
      expectContour(contours[0], [0, 0, 20, 0, 20, 10]);
      expectContour(contours[1], [50, 50, 60, 50, 55, 58]);
    });

    test('refuses curves', () {
      expect(
        polygonsOfPath(
          ui.Path()..addOval(const ui.Rect.fromLTWH(0, 0, 20, 10)),
        ),
        isNull,
      );
      expect(
        polygonsOfPath(
          ui.Path()
            ..moveTo(0, 0)
            ..lineTo(10, 0)
            ..quadraticBezierTo(15, 5, 10, 10)
            ..close(),
        ),
        isNull,
      );
      expect(
        polygonsOfPath(
          ui.Path()..addRRect(
            ui.RRect.fromRectAndRadius(
              const ui.Rect.fromLTWH(0, 0, 30, 20),
              const ui.Radius.circular(4),
            ),
          ),
        ),
        isNull,
      );
    });
  });

  group('rectOfPolygons', () {
    test('finds rects traced in either winding, and only rects', () {
      Rect2D? rectOf(ui.Path path) => rectOfPolygons(polygonsOfPath(path)!);
      const expected = Rect2D.fromLTRB(180.3, 108.6, 230.7, 124.2);
      void expectRect(Rect2D? actual) {
        expect(actual, isNotNull);
        expect(actual!.left, closeTo(expected.left, 1e-3));
        expect(actual.top, closeTo(expected.top, 1e-3));
        expect(actual.right, closeTo(expected.right, 1e-3));
        expect(actual.bottom, closeTo(expected.bottom, 1e-3));
      }

      expectRect(
        rectOf(
          ui.Path()..addPolygon(const [
            ui.Offset(180.3, 108.6),
            ui.Offset(230.7, 108.6),
            ui.Offset(230.7, 124.2),
            ui.Offset(180.3, 124.2),
          ], true),
        ),
      );
      expectRect(
        rectOf(
          ui.Path()..addPolygon(const [
            ui.Offset(180.3, 124.2),
            ui.Offset(230.7, 124.2),
            ui.Offset(230.7, 108.6),
            ui.Offset(180.3, 108.6),
          ], true),
        ),
      );
      expectRect(
        rectOf(
          ui.Path()..addRect(
            ui.Rect.fromLTRB(
              expected.left,
              expected.top,
              expected.right,
              expected.bottom,
            ),
          ),
        ),
      );
      // Collinear points along an edge merge away.
      expectRect(
        rectOf(
          ui.Path()..addPolygon(const [
            ui.Offset(180.3, 108.6),
            ui.Offset(200.0, 108.6),
            ui.Offset(230.7, 108.6),
            ui.Offset(230.7, 124.2),
            ui.Offset(180.3, 124.2),
          ], true),
        ),
      );
      // A trapezoid and a rotated square are not rects.
      expect(
        rectOf(
          ui.Path()..addPolygon(const [
            ui.Offset(0, 0),
            ui.Offset(10, 0),
            ui.Offset(12, 5),
            ui.Offset(0, 5),
          ], true),
        ),
        isNull,
      );
      expect(
        rectOf(
          ui.Path()..addPolygon(const [
            ui.Offset(5, 0),
            ui.Offset(10, 5),
            ui.Offset(5, 10),
            ui.Offset(0, 5),
          ], true),
        ),
        isNull,
      );
    });
  });
}
