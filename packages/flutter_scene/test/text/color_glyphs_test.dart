@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_world_3d/src/text/color_coverage.dart';
import 'package:scene_world_3d/src/text/color_glyphs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

// The scene_text package's synthetic COLRv1 font, one glyph per paint format.
final FontFace _face = FontFace.parse(
  File(
    '../scene_text/test/fonts/scene_text_color_colrv1.ttf',
  ).readAsBytesSync(),
);

const _foreground = Rgba(0.1, 0.2, 0.3, 1);

void main() {
  test('encodes every color glyph', () {
    var glyphs = 0;
    for (var glyph = 0; glyph < _face.glyphCount; glyph++) {
      if (!_face.isColorGlyph(glyph)) continue;
      final program = encodeColorGlyph(_face, glyph);
      expect(program, isNotNull, reason: 'glyph $glyph');
      if (program!.isEmpty) continue;
      expect(program.texels.length % 4, 0);
      expect(program.xMin, lessThanOrEqualTo(program.xMax));
      expect(program.yMin, lessThanOrEqualTo(program.yMax));
      glyphs++;
    }
    expect(glyphs, greaterThan(60));
    // Glyph 62's paint is a clip around nothing.
    expect(encodeColorGlyph(_face, 62)!.isEmpty, isTrue);
  });

  test('a solid layer fills its clip, half covering a box on its edge', () {
    // Glyph 3 is one solid (255, 32, 64) at alpha 0.75, clipped to the
    // rectangle -40, -60 to 480, 720.
    final program = encodeColorGlyph(_face, 3)!;
    const alpha = 0.75;
    final inside = colorCoverage(program.texels, 220, 330, 1, 1, _foreground);
    expect(inside.a, closeTo(alpha, 1e-6));
    expect(inside.r, closeTo(alpha, 1e-6));
    expect(inside.g, closeTo(32 / 255 * alpha, 1e-6));
    expect(inside.b, closeTo(64 / 255 * alpha, 1e-6));
    expect(colorCoverage(program.texels, 600, 330, 1, 1, _foreground).a, 0);
    final edge = colorCoverage(program.texels, -40, 330, 10, 10, _foreground);
    expect(edge.a, closeTo(alpha / 2, 1e-6));
  });

  test('composites by the separable and non-separable blend formulas', () {
    // Premultiplied; straight, src is (1, 0.5, 0) and dst (0, 0.5, 0.5).
    const src = Rgba(0.5, 0.25, 0, 0.5);
    const dst = Rgba(0, 0.4, 0.4, 0.8);
    void expectRgba(Rgba actual, List<double> expected) {
      expect(
        [actual.r, actual.g, actual.b, actual.a],
        [for (final v in expected) closeTo(v, 1e-9)],
      );
    }

    // Source over.
    expectRgba(composite(src, dst, 3), [0.5, 0.45, 0.2, 0.9]);
    // Multiply: blended (0, 0.25, 0) where both cover, each alone elsewhere.
    expectRgba(composite(src, dst, 23), [0.1, 0.35, 0.2, 0.9]);
    // Screen: blended (1, 0.75, 0.5).
    expectRgba(composite(src, dst, 13), [0.5, 0.55, 0.4, 0.9]);
    // Luminosity: dst's hue and saturation lifted from its luminosity
    // 0.3505 to src's 0.5925, so blended (0.242, 0.742, 0.742).
    expectRgba(composite(src, dst, 27), [0.1968, 0.5468, 0.4968, 0.9]);
  });
}
