@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/earcut.dart';
import 'package:scene_3d/src/text/text_geometry.dart';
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

  group('extrusion', () {
    final fonts = FontCollection()
      ..add(
        File('../scene_text/test/fonts/scene_text_test.ttf').readAsBytesSync(),
      );
    final layout = TextLayout(fonts, [
      const StyledText('AoV', TextRunStyle(size: 100)),
    ]);

    // Every triangle's winding agrees with its vertices' normals, every
    // normal is unit length, and the summed area facing +z.
    double check(ExtrusionArrays a) {
      var facing = 0.0;
      for (var k = 0; k < a.indices.length; k += 3) {
        final i = a.indices[k] * 3, j = a.indices[k + 1] * 3;
        final l = a.indices[k + 2] * 3;
        final p = a.positions;
        final ux = p[j] - p[i],
            uy = p[j + 1] - p[i + 1],
            uz = p[j + 2] - p[i + 2];
        final vx = p[l] - p[i],
            vy = p[l + 1] - p[i + 1],
            vz = p[l + 2] - p[i + 2];
        final cx = uy * vz - uz * vy, cy = uz * vx - ux * vz;
        final cz = ux * vy - uy * vx;
        final area = math.sqrt(cx * cx + cy * cy + cz * cz) / 2;
        if (area < 1e-9) continue;
        final n = a.normals;
        final dot =
            (cx * (n[i] + n[j] + n[l]) +
                cy * (n[i + 1] + n[j + 1] + n[l + 1]) +
                cz * (n[i + 2] + n[j + 2] + n[l + 2])) /
            (2 * area);
        expect(dot, greaterThan(0), reason: 'triangle $k faces its normals');
        facing += cz / 2;
      }
      for (var v = 0; v < a.normals.length; v += 3) {
        final length = math.sqrt(
          a.normals[v] * a.normals[v] +
              a.normals[v + 1] * a.normals[v + 1] +
              a.normals[v + 2] * a.normals[v + 2],
        );
        expect(length, closeTo(1, 1e-6));
      }
      return facing;
    }

    test('builds caps and walls that face outward', () {
      final a = TextGeometry.extrudeArrays(layout, depth: 20, tolerance: 0.5);
      expect(a.bevel.indices, isEmpty);
      final front = check(a.front);
      check(a.side);
      final back = check(a.back);
      expect(front, greaterThan(0));
      expect(back, closeTo(-front, 1e-6 * front));
    });

    test('glyphs extruded one at a time add up to the whole text', () {
      final spaced = TextLayout(fonts, [
        const StyledText('A oV', TextRunStyle(size: 100)),
      ]);
      const bevel = TextBevel.round(3, depth: 4);
      final whole = TextGeometry.extrudeArrays(
        spaced,
        depth: 20,
        bevel: bevel,
        scale: 0.5,
        tolerance: 0.5,
      );
      final glyphs = TextGeometry.extrudeGlyphs(
        spaced,
        depth: 20,
        bevel: bevel,
        scale: 0.5,
        tolerance: 0.5,
      );
      // The space has nothing to draw.
      expect(glyphs.map((g) => g.index), [0, 2, 3]);
      expect(glyphs.map((g) => g.textOffset), [0, 2, 3]);
      final run = spaced.runs.single;
      for (final glyph in glyphs) {
        expect(glyph.advance, closeTo(run.advances[glyph.index] * 0.5, 1e-9));
        expect(
          glyph.position.x,
          closeTo(run.positions[glyph.index * 2] * 0.5, 1e-9),
        );
        expect(glyph.position.y, closeTo(-run.baseline * 0.5, 1e-9));
        expect(glyph.bounds.max.z, closeTo(0, 1e-9));
        expect(glyph.bounds.min.z, closeTo(-20, 1e-9));
        check(glyph.arrays.front);
        check(glyph.arrays.bevel);
        check(glyph.arrays.side);
        check(glyph.arrays.back);
      }
      for (final (name, all, part) in [
        ('front', whole.front, (ExtrudedGlyph g) => g.arrays.front),
        ('bevel', whole.bevel, (ExtrudedGlyph g) => g.arrays.bevel),
        ('side', whole.side, (ExtrudedGlyph g) => g.arrays.side),
        ('back', whole.back, (ExtrudedGlyph g) => g.arrays.back),
      ]) {
        final placed = [
          for (final glyph in glyphs)
            for (final (i, v) in part(glyph).positions.indexed)
              v + glyph.position[i % 3],
        ];
        expect(placed, hasLength(all.positions.length), reason: name);
        for (var i = 0; i < placed.length; i++) {
          expect(placed[i], closeTo(all.positions[i], 1e-3), reason: name);
        }
      }
    });

    test('parts that share a material share a draw', () {
      final a = TextGeometry.extrudeGlyphs(
        layout,
        depth: 20,
        bevel: const TextBevel.chamfer(3),
        tolerance: 0.5,
      ).first.arrays;
      final slots = [a.front, a.bevel, a.side, a.back];
      final total = slots.fold(0, (n, slot) => n + slot.vertexCount);

      // One material throughout.
      final (all, first) = TextGeometry.mergeParts(slots, [0, 0, 0, 0]).single;
      expect(first, 0);
      expect(all.vertexCount, total);
      expect(all.indices.reduce(math.max), total - 1);
      check(all);

      // The front alone, then the bevel, sides and back together.
      final dressed = TextGeometry.mergeParts(slots, [0, 1, 1, 1]);
      expect(dressed.map((part) => part.$2), [0, 1]);
      expect(dressed.first.$1.vertexCount, a.front.vertexCount);
      expect(dressed.last.$1.vertexCount, total - a.front.vertexCount);
      check(dressed.last.$1);

      // No bevel, so nothing to draw for it.
      final plain = TextGeometry.extrudeGlyphs(layout, depth: 20).first.arrays;
      expect(
        TextGeometry.mergeParts(
          [plain.front, plain.bevel, plain.side, plain.back],
          [0, 1, 2, 3],
        ).map((part) => part.$2),
        [0, 2, 3],
      );
    });

    test('bevels inset the face and stay within their depth', () {
      final plain = TextGeometry.extrudeArrays(
        layout,
        depth: 20,
        tolerance: 0.5,
      );
      for (final bevel in [
        const TextBevel.round(3, depth: 4),
        const TextBevel.chamfer(3),
      ]) {
        final a = TextGeometry.extrudeArrays(
          layout,
          depth: 20,
          bevel: bevel,
          tolerance: 0.5,
        );
        final face = check(a.front);
        check(a.bevel);
        check(a.side);
        check(a.back);
        expect(face, lessThan(check(plain.front)));
        // The test font's strokes are about 15 units wide at this size, so a
        // 3 unit inset on each side keeps well under the full area.
        expect(face, greaterThan(0.3 * check(plain.front)));
        for (var v = 2; v < a.bevel.positions.length; v += 3) {
          expect(
            a.bevel.positions[v],
            inInclusiveRange(-bevel.depth - 1e-9, 1e-9),
          );
        }
        for (var v = 2; v < a.side.positions.length; v += 3) {
          expect(
            a.side.positions[v],
            inInclusiveRange(-20 - 1e-9, -bevel.depth + 1e-9),
          );
        }
      }
    });
  });
}
