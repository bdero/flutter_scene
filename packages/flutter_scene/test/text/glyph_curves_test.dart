@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/text/area_coverage.dart';
import 'package:scene_3d/src/text/glyph_curves.dart';
import 'package:scene_3d/src/text/glyph_raster.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

// The scene_text package's synthetic test font: polygons with counters, an
// all-off-curve quadratic contour, and scaled and rotated composites.
final FontFace _face = FontFace.parse(
  File('../scene_text/test/fonts/scene_text_test.ttf').readAsBytesSync(),
);

void main() {
  test('encodes monotone curves inside the extents', () {
    final encoded = encodeGlyphCurves(_face.outline(_face.glyphOf(0x6f)))!;
    // Split where they turn, the outer contour's quadratics reach their
    // extremes at piece ends, so the extents are the curve's true bounds
    // rather than its control points' (0 to 600 by 0 to 700).
    expect(encoded.xMin, closeTo(75, 1e-9));
    expect(encoded.xMax, closeTo(525, 1e-9));
    expect(encoded.yMin, closeTo(87.5, 1e-9));
    expect(encoded.yMax, closeTo(612.5, 1e-9));
    // Two contours of four quadratics each, split where they turn.
    expect(encoded.curveCount, greaterThanOrEqualTo(8));
    expect(encodeGlyphCurves(_face.outline(_face.glyphOf(0x20))), isNull);
  });

  test('a window of bands covers exactly as the every-curve list does', () {
    var windowed = 0;
    for (final ppem in [4.0, 7.0, 12.0, 16.0, 23.0]) {
      final scale = ppem / _face.unitsPerEm;
      for (var g = 0; g < _face.glyphCount; g++) {
        final encoded = encodeGlyphCurves(_face.outline(g));
        if (encoded == null || encoded.texels[5] == 0) continue;
        // The same block with its windows hidden.
        final every = Float32List.fromList(encoded.texels)..[5] = 0;
        final bandSize =
            (encoded.yMax - encoded.yMin) / encoded.texels[4].round();
        if (1 / scale > bandSize) windowed++;
        for (var y = encoded.yMin; y < encoded.yMax; y += 0.31 / scale) {
          for (var x = encoded.xMin; x < encoded.xMax; x += 0.37 / scale) {
            expect(
              areaCoverage(encoded.texels, x, y, 1 / scale, 1 / scale),
              areaCoverage(every, x, y, 1 / scale, 1 / scale),
            );
          }
        }
      }
    }
    expect(windowed, greaterThan(0));
  });

  test('curve-lane coverage is exact area at every size', () {
    for (final ppem in [3.0, 9.0, 16.0, 48.0, 300.0]) {
      final scale = ppem / _face.unitsPerEm;
      var worst = 0.0;
      for (var g = 0; g < _face.glyphCount; g++) {
        final outline = _face.outline(g);
        final encoded = encodeGlyphCurves(outline);
        if (encoded == null) continue;
        final b = outline.controlBounds;
        final w = ((b.right - b.left) * scale).ceil() + 4;
        final h = ((b.top - b.bottom) * scale).ceil() + 4;
        // A fractional offset, so edges fall mid pixel.
        final ox = -b.left * scale + 2.37, oy = b.top * scale + 2.61;
        final reference = CoverageRaster(
          w,
          h,
          scale: scale,
          offsetX: ox,
          offsetY: oy,
          tolerance: 0.002,
        );
        outline.replay(reference);
        final expected = reference.coverage();
        for (var y = 0; y < h; y++) {
          for (var x = 0; x < w; x++) {
            final c = areaCoverage(
              encoded.texels,
              (x + 0.5 - ox) / scale,
              (oy - (y + 0.5)) / scale,
              1 / scale,
              1 / scale,
            );
            worst = math.max(worst, (c - expected[y * w + x]).abs());
          }
        }
      }
      expect(worst * 255, lessThan(1.5), reason: 'at $ppem px per em');
    }
  });
}
