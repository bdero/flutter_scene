import 'package:scene_world_3d/src/text/color_glyphs.dart';
import 'package:scene_world_3d/src/text/curve_glyph_cache.dart';
import 'package:scene_text/scene_text.dart';

/// A color glyph's paint program in the curve lane's data pages.
final class ColorGlyph {
  const ColorGlyph(
    this.page,
    this.location,
    this.xMin,
    this.yMin,
    this.xMax,
    this.yMax,
  );

  /// The glyph of a paint that draws nothing.
  static const empty = ColorGlyph(null, -1, 0, 0, 0, 0);

  /// The page holding the program, null for [empty].
  final GlyphDataPage? page;

  /// The program's first texel in [page].
  final int location;

  /// The extents of everything it paints, in font units.
  final double xMin, yMin, xMax, yMax;

  /// Whether the glyph draws nothing.
  bool get isEmpty => location < 0;
}

/// Color glyph programs, encoded once per face, glyph and palette into the
/// curve lane's data pages.
final class ColorGlyphCache {
  ColorGlyphCache._() {
    CurveGlyphCache.instance.addEvictionListener((page) {
      for (final glyphs in _faces.values) {
        glyphs.removeWhere((_, entry) => identical(entry?.page, page));
      }
    });
  }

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
    if (glyphs.containsKey(key)) {
      final entry = glyphs[key];
      final page = entry?.page;
      if (page != null) CurveGlyphCache.instance.touch(page);
      return entry;
    }
    final program = encodeColorGlyph(face, glyph, palette: palette);
    if (program == null) return glyphs[key] = null;
    if (program.isEmpty) return glyphs[key] = ColorGlyph.empty;
    final placed = CurveGlyphCache.instance.append(program.texels);
    // TODO(text-color-paging): a program larger than a page falls back to
    // the outline; split it across pages or draw it from the bitmap atlas.
    if (placed == null) return glyphs[key] = null;
    return glyphs[key] = ColorGlyph(
      placed.$1,
      placed.$2,
      program.xMin,
      program.yMin,
      program.xMax,
      program.yMax,
    );
  }
}
