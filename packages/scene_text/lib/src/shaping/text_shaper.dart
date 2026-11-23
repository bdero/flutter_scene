import 'dart:typed_data';

import '../font/font_face.dart';

/// Glyphs shaped from a range of text in one face, positioned in font units.
final class ShapedRun {
  ShapedRun({
    required this.face,
    required this.glyphs,
    required this.advances,
    required this.offsets,
    required this.clusters,
  });

  final FontFace face;

  /// Glyph ids in visual order.
  final Int32List glyphs;

  /// Each glyph's horizontal advance in font units.
  final Float64List advances;

  /// Each glyph's (x, y) offset from its pen position in font units, y up.
  final Float64List offsets;

  /// The UTF-16 index in the source text where each glyph's cluster starts.
  final Int32List clusters;

  int get length => glyphs.length;
}

/// Turns text in one face into positioned glyphs.
///
/// Shaping is the seam between Unicode text and glyphs. The current
/// implementation is [SimpleShaper]; a port of HarfBuzz's shaping replaces it
/// without changing callers.
abstract interface class TextShaper {
  /// Shapes the UTF-16 range [start] to [end] of [text] in [face],
  /// left to right.
  ShapedRun shape(String text, int start, int end, FontFace face);
}

/// Character-map lookup plus pair kerning, left to right, with no glyph
/// substitution.
///
/// Correct for Latin, Greek and Cyrillic without ligatures or marks.
// TODO(text-shaper-port): replace with the Dart port of HarfBuzz's shaping
// (GSUB, full GPOS, script shapers, bidi runs), gated on HarfBuzz's shaping
// tests.
final class SimpleShaper implements TextShaper {
  const SimpleShaper({this.kerning = true});

  /// Whether pair kerning applies.
  final bool kerning;

  @override
  ShapedRun shape(String text, int start, int end, FontFace face) {
    final glyphs = <int>[];
    final clusters = <int>[];
    for (var i = start; i < end;) {
      final unit = text.codeUnitAt(i);
      var cp = unit;
      var width = 1;
      if (unit >= 0xd800 && unit < 0xdc00 && i + 1 < end) {
        final low = text.codeUnitAt(i + 1);
        if (low >= 0xdc00 && low < 0xe000) {
          cp = 0x10000 + ((unit - 0xd800) << 10) + (low - 0xdc00);
          width = 2;
        }
      }
      glyphs.add(face.glyphOf(cp));
      clusters.add(i);
      i += width;
    }
    final n = glyphs.length;
    final advances = Float64List(n);
    final offsets = Float64List(n * 2);
    for (var i = 0; i < n; i++) {
      advances[i] = face.advanceOf(glyphs[i]);
    }
    final pairs = kerning ? face.kerning : null;
    if (pairs != null) {
      for (var i = 0; i + 1 < n; i++) {
        final adj = pairs.adjust(glyphs[i], glyphs[i + 1]);
        if (adj == null) continue;
        offsets[i * 2] += adj.firstX;
        advances[i] += adj.firstAdvance;
        offsets[i * 2 + 2] += adj.secondX;
        advances[i + 1] += adj.secondAdvance;
        if (adj.consumesSecond) i++;
      }
    }
    return ShapedRun(
      face: face,
      glyphs: Int32List.fromList(glyphs),
      advances: advances,
      offsets: offsets,
      clusters: Int32List.fromList(clusters),
    );
  }
}
