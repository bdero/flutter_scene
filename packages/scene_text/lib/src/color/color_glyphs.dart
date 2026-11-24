import '../font/font_data.dart';
import '../font/font_face.dart';
import 'bitmap.dart';
import 'colr.dart';
import 'glyph_painter.dart';
import 'palette.dart';

/// Color table dispatch for a single variation instance.
final class ColorGlyphs {
  /// Creates lazy color readers for [face].
  ColorGlyphs(this.face);

  /// The face supplying table bytes and variation coordinates.
  final FontFace face;

  late final PaletteTable _palette = _readPalette();
  late final ColrTable? _colr = _guard(
    () => ColrTable.tryParse(face, _palette),
  );
  late final BitmapTables _bitmaps = BitmapTables(face);

  PaletteTable _readPalette() {
    final bytes = face.tableBytes('CPAL');
    return bytes == null
        ? const PaletteTable.empty()
        : _guard(() => PaletteTable.parse(FontBytes(bytes))) ??
              const PaletteTable.empty();
  }

  /// The validated palettes, or an empty list for an invalid table.
  List<List<int>> get palettes => _palette.palettes;

  /// Whether a supported color table contains [glyph].
  bool hasGlyph(int glyph) =>
      glyph >= 0 &&
      glyph < face.glyphCount &&
      ((_guard(() => _colr?.hasGlyph(glyph)) ?? false) ||
          (_guard(() => _bitmaps.hasGlyph(glyph)) ?? false));

  /// Emits the first available color representation or the outline fallback.
  void paint(
    int glyph,
    GlyphPainter painter,
    int palette,
    int foreground,
    int ppem,
  ) {
    if (_guard(
          () => _colr?.paint(
            glyph,
            painter,
            palette: palette,
            foreground: foreground,
          ),
        ) ??
        false) {
      return;
    }
    final image =
        _guard(() => _bitmaps.cbdtImage(glyph, ppem)) ??
        _guard(() => _bitmaps.sbixImage(glyph, ppem));
    if (image != null) {
      painter.paintImage(image);
      return;
    }
    painter.pushClipGlyph(glyph);
    painter.paintColor(
      PaintColor(
        argb: foreground,
        foreground: true,
        paletteIndex: null,
        alpha: 1,
      ),
    );
    painter.popClip();
  }
}

T? _guard<T>(T? Function() read) {
  try {
    return read();
  } on FontFormatException {
    return null;
  }
}
