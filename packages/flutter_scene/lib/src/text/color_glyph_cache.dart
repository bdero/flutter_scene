import 'package:flutter_scene/src/text/color_glyphs.dart';
import 'package:flutter_scene/src/text/curve_glyph_cache.dart';
import 'package:scene_text/scene_text.dart';

/// A color glyph's paint program in the curve lane's data texture.
final class ColorGlyph {
  const ColorGlyph(this.location, this.xMin, this.yMin, this.xMax, this.yMax);

  /// The glyph of a paint that draws nothing.
  static const empty = ColorGlyph(-1, 0, 0, 0, 0);

  /// The program's first texel.
  final int location;

  /// The extents of everything it paints, in font units.
  final double xMin, yMin, xMax, yMax;

  /// Whether the glyph draws nothing.
  bool get isEmpty => location < 0;
}

/// Color glyph programs, encoded once per face, glyph and palette into the
/// curve lane's data texture.
final class ColorGlyphCache {
  ColorGlyphCache._();

  /// The cache every canvas shares.
  static final ColorGlyphCache instance = ColorGlyphCache._();

  final Map<FontFace, Map<int, ColorGlyph?>> _faces = Map.identity();

  /// [glyph] of [face] in [palette], or null when the curve lane has no
  /// paint program for it (see [encodeColorGlyph]), so the caller can fall
  /// back to its outline.
  ColorGlyph? glyph(FontFace face, int glyph, {int palette = 0}) {
    final glyphs = _faces.putIfAbsent(face, () => {});
    // Glyphs and palette indices are both 16 bits; arithmetic keeps the key
    // exact on the web, where shifts truncate to 32 bits.
    final key = glyph * 65536 + palette;
    if (glyphs.containsKey(key)) return glyphs[key];
    final program = encodeColorGlyph(face, glyph, palette: palette);
    if (program == null) return glyphs[key] = null;
    if (program.isEmpty) return glyphs[key] = ColorGlyph.empty;
    final location = CurveGlyphCache.instance.append(program.texels);
    return glyphs[key] = ColorGlyph(
      location,
      program.xMin,
      program.yMin,
      program.xMax,
      program.yMax,
    );
  }
}
