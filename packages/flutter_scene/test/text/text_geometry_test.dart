import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_scene/src/canvas/earcut.dart';
import 'package:flutter_scene/src/text/text_geometry.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

final FontFace _face = FontFace.parse(
  File('../scene_text/test/fonts/scene_text_test.ttf').readAsBytesSync(),
);

double _ringArea(Float64List r) {
  var sum = 0.0;
  final n = r.length ~/ 2;
  for (var i = 0, j = n - 1; i < n; j = i++) {
    sum += r[j * 2] * r[i * 2 + 1] - r[i * 2] * r[j * 2 + 1];
  }
  return sum / 2;
}

// The total signed area of [triangles] over [xy], and whether every one is
// counterclockwise.
(double, bool) _triangleArea(Float64List xy, Int32List triangles) {
  var total = 0.0;
  var ccw = true;
  for (var k = 0; k < triangles.length; k += 3) {
    final a = triangles[k] * 2, b = triangles[k + 1] * 2;
    final c = triangles[k + 2] * 2;
    final area =
        ((xy[b] - xy[a]) * (xy[c + 1] - xy[a + 1]) -
            (xy[c] - xy[a]) * (xy[b + 1] - xy[a + 1])) /
        2;
    if (area < 0) ccw = false;
    total += area;
  }
  return (total, ccw);
}

void main() {
  test('triangulates a square with a square hole', () {
    final xy = Float64List.fromList([
      0, 0, 10, 0, 10, 10, 0, 10, // outer, counterclockwise
      3, 3, 3, 7, 7, 7, 7, 3, // hole, clockwise
    ]);
    final triangles = triangulatePolygonWithHoles(xy, [4]);
    expect(triangles.length ~/ 3, 8);
    final (area, ccw) = _triangleArea(xy, triangles);
    expect(area, closeTo(100 - 16, 1e-9));
    expect(ccw, isTrue);
  });

  test('fills every glyph with its exact flattened area', () {
    for (var g = 0; g < _face.glyphCount; g++) {
      final polygons = polygonsOfOutline(_face.outline(g), tolerance: 1);
      for (final polygon in polygons) {
        expect(_ringArea(polygon.outer), greaterThan(0));
        var expected = _ringArea(polygon.outer);
        for (final hole in polygon.holes) {
          expect(_ringArea(hole), lessThan(0));
          expected += _ringArea(hole);
        }
        final xy = Float64List.fromList([
          ...polygon.outer,
          for (final hole in polygon.holes) ...hole,
        ]);
        final (area, ccw) = _triangleArea(xy, polygon.triangulate());
        expect(area, closeTo(expected, 1e-6 * expected.abs() + 1e-9));
        expect(ccw, isTrue, reason: 'glyph $g');
      }
    }
    // 'A' is a triangle with a triangular counter, 'o' a ring.
    for (final c in ['A', 'o']) {
      final polygons = polygonsOfOutline(
        _face.outline(_face.glyphOf(c.codeUnitAt(0))),
      );
      expect(polygons, hasLength(1));
      expect(polygons.single.holes, hasLength(1));
    }
  });
}
