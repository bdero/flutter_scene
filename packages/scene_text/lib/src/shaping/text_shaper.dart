import 'dart:typed_data';

import '../font/font_face.dart';
import '../unicode/unicode_properties.dart';
import 'engine/engine.dart' as engine;

final _shapingStates = Expando<_ShapingState>();

final class _ShapingState {
  _ShapingState(FontFace face) : font = engine.ShapingFont(face);

  final engine.ShapingFont font;
  final engine.ShapingBuffer buffer = engine.ShapingBuffer();
}

/// Glyphs shaped from a range of text in one face, positioned in font units.
final class ShapedRun {
  ShapedRun({
    required this.face,
    required this.glyphs,
    required this.advances,
    required this.offsets,
    required this.clusters,
    Uint8List? unsafeToBreak,
  }) : _unsafeToBreak = unsafeToBreak;

  final FontFace face;

  /// Glyph ids in visual order.
  final Int32List glyphs;

  /// Each glyph's horizontal advance in font units.
  final Float64List advances;

  /// Each glyph's (x, y) offset from its pen position in font units, y up.
  final Float64List offsets;

  /// The UTF-16 index in the source text where each glyph's cluster starts.
  final Int32List clusters;

  final Uint8List? _unsafeToBreak;

  int get length => glyphs.length;

  /// Whether breaking the run before [glyph] would change its shaping, so
  /// the pieces on either side must be shaped again.
  bool unsafeToBreak(int glyph) {
    final flags = _unsafeToBreak;
    return flags != null && flags[glyph] != 0;
  }
}

/// An OpenType feature setting for shaping, such as `liga` at 0 to turn
/// standard ligatures off or `ss01` at 1 to turn on a stylistic set.
final class OpenTypeFeature {
  /// Sets the feature [tag] to [value] across the whole run.
  const OpenTypeFeature(this.tag, [this.value = 1]);

  /// The feature tag, up to four characters.
  final String tag;

  /// The feature value, 0 for off, 1 for on, or an alternate's index.
  final int value;
}

/// Turns text in one face into positioned glyphs.
///
/// Shaping is the seam between Unicode text and glyphs. [OpenTypeShaper] is
/// the full implementation and [SimpleShaper] a lightweight one.
abstract interface class TextShaper {
  /// Shapes the UTF-16 range [start] to [end] of [text] in [face].
  ///
  /// The rest of [text] is context, so a run joins and positions as it
  /// would inside the whole text. A null [script] or [language] is guessed
  /// from the run.
  ShapedRun shape(
    String text,
    int start,
    int end,
    FontFace face, {
    bool rightToLeft = false,
    UnicodeScript? script,
    String? language,
    List<OpenTypeFeature> features = const [],
  });
}

/// OpenType shaping with substitution (GSUB), positioning (GPOS or the
/// legacy `kern` table), normalization and the script shapers (Arabic,
/// Hebrew, Thai, Lao, Hangul, Indic, Khmer, Myanmar and the Universal
/// Shaping Engine).
///
/// Fonts laid out only with Apple Advanced Typography are shaped from their
/// OpenType tables alone.
// TODO(text-aat): apply morx, kerx and trak for fonts that rely on them
// (Apple system fonts and Apple Color Emoji), then drop ignoreAat here.
final class OpenTypeShaper implements TextShaper {
  const OpenTypeShaper();

  @override
  ShapedRun shape(
    String text,
    int start,
    int end,
    FontFace face, {
    bool rightToLeft = false,
    UnicodeScript? script,
    String? language,
    List<OpenTypeFeature> features = const [],
  }) {
    final state = _shapingStates[face] ??= _ShapingState(face);
    final buffer = state.buffer
      ..clear()
      ..addUtf16(
        text,
        itemOffset: start,
        itemLength: end - start,
        withPositions: false,
      )
      ..direction = rightToLeft
          ? engine.ShapingDirection.rtl
          : engine.ShapingDirection.ltr
      ..flags =
          (start == 0 ? engine.ShapingBuffer.flagBot : 0) |
          (end == text.length ? engine.ShapingBuffer.flagEot : 0);
    if (script != null &&
        script != UnicodeScript.common &&
        script != UnicodeScript.inherited &&
        script != UnicodeScript.unknown) {
      buffer.script = script.iso15924;
    }
    if (language != null) buffer.language = engine.parseLanguage(language);
    engine.shape(
      state.font,
      buffer,
      features: features.isEmpty
          ? const []
          : [
              for (final f in features)
                engine.ShapingFeature(f.tag.padRight(4), value: f.value),
            ],
      ignoreAat: true,
    );
    final n = buffer.info.length;
    final glyphs = Int32List(n);
    final clusters = Int32List(n);
    final advances = Float64List(n);
    final offsets = Float64List(n * 2);
    final unsafe = Uint8List(n);
    for (var i = 0; i < n; i++) {
      final info = buffer.info[i];
      final pos = buffer.pos[i];
      glyphs[i] = info.glyph;
      clusters[i] = info.cluster;
      advances[i] = pos.xAdvance.toDouble();
      offsets[i * 2] = pos.xOffset.toDouble();
      offsets[i * 2 + 1] = pos.yOffset.toDouble();
      if (info.mask & engine.ShapingBuffer.glyphFlagUnsafeToBreak != 0) {
        unsafe[i] = 1;
      }
    }
    return ShapedRun(
      face: face,
      glyphs: glyphs,
      advances: advances,
      offsets: offsets,
      clusters: clusters,
      unsafeToBreak: unsafe,
    );
  }
}

/// Character-map lookup plus pair kerning, left to right, with no glyph
/// substitution, ignoring the script, language and features.
///
/// Correct for Latin, Greek and Cyrillic without ligatures or marks;
/// [OpenTypeShaper] handles everything else.
final class SimpleShaper implements TextShaper {
  const SimpleShaper({this.kerning = true});

  /// Whether pair kerning applies.
  final bool kerning;

  @override
  ShapedRun shape(
    String text,
    int start,
    int end,
    FontFace face, {
    bool rightToLeft = false,
    UnicodeScript? script,
    String? language,
    List<OpenTypeFeature> features = const [],
  }) {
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
