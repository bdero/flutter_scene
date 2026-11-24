import 'dart:typed_data';

import '../font/font_face.dart';
import '../unicode/unicode_properties.dart';
import 'engine/engine.dart' as engine;
import 'word_shaping.dart';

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

  // The same glyphs with every cluster moved by [delta].
  ShapedRun _shifted(int delta) {
    if (delta == 0) return this;
    final moved = Int32List(length);
    for (var g = 0; g < length; g++) {
      moved[g] = clusters[g] + delta;
    }
    return ShapedRun(
      face: face,
      glyphs: glyphs,
      advances: advances,
      offsets: offsets,
      clusters: moved,
      unsafeToBreak: _unsafeToBreak,
    );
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

/// Shapes through [inner] and reuses results across calls: word by word
/// for faces where that gives the same glyphs as shaping the run whole (see
/// [canShapeWordByWord]), and whole runs otherwise, so laying the same text
/// out again, at another width for instance, shapes nothing.
///
/// Each face keeps its own least-recently-used cache of [capacity] entries,
/// released with the face. Words longer than [maxWordLength] and runs longer
/// than [maxRunLength] UTF-16 units are shaped without it.
final class CachingShaper implements TextShaper {
  CachingShaper({
    this.inner = const OpenTypeShaper(),
    this.capacity = 2048,
    this.maxWordLength = 64,
    this.maxRunLength = 4096,
  });

  final TextShaper inner;

  /// Entries kept per face.
  final int capacity;

  /// The longest word, in UTF-16 units, that is cached.
  final int maxWordLength;

  /// The longest run, in UTF-16 units, cached whole.
  final int maxRunLength;

  final _caches = Expando<Map<String, ShapedRun>>();

  /// The number of words and runs cached for [face].
  int cachedEntries(FontFace face) => _caches[face]?.length ?? 0;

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
    if (start == end) {
      return inner.shape(text, start, end, face, rightToLeft: rightToLeft);
    }
    // Every word takes the script the whole run would guess.
    var runScript = script;
    if (runScript != null && _isCommon(runScript)) runScript = null;
    if (runScript == null) {
      for (final cp in text.substring(start, end).runes) {
        final s = UnicodeProperties.script(cp);
        if (!_isCommon(s)) {
          runScript = s;
          break;
        }
      }
    }
    final request = _Request(
      this,
      text,
      face,
      rightToLeft,
      runScript,
      language,
      features,
      start,
      end,
    );
    // Shaping reverses a run set against its script's direction, which puts
    // a space before its word, so such a run is cached whole.
    final native = engine.getHorizontalDirection(runScript?.iso15924);
    final reversed =
        native != engine.ShapingDirection.invalid &&
        (native == engine.ShapingDirection.rtl) != rightToLeft;
    if (reversed || !canShapeWordByWord(face)) {
      if (end - start > maxRunLength) return request.direct(start, end);
      return request.cached(start, end)!._shifted(start);
    }

    final cuts = wordCuts(text, start, end);
    final pieces = <ShapedRun>[];
    final offsets = <int>[];
    for (var k = 0; k + 1 < cuts.length; k++) {
      final a = cuts[k], b = cuts[k + 1];
      if (b - a > maxWordLength) {
        pieces.add(request.direct(a, b));
        offsets.add(0);
        continue;
      }
      final run = request.cached(a, b, guard: true);
      // A font that multiplies glyphs this much can reach shaping's per-run
      // length and work limits, which apply per call, so it shapes whole
      // from now on.
      if (run == null) {
        disableWordByWord(face);
        return request.direct(start, end);
      }
      pieces.add(run);
      offsets.add(a);
    }
    if (pieces.length == 1) return pieces.single._shifted(offsets.single);
    var n = 0;
    for (final piece in pieces) {
      n += piece.length;
    }
    final glyphs = Int32List(n);
    final clusters = Int32List(n);
    final advances = Float64List(n);
    final glyphOffsets = Float64List(n * 2);
    final unsafe = Uint8List(n);
    var at = 0;
    // Right-to-left words come back in visual order, so the run's visual
    // order is its words reversed.
    for (var k = 0; k < pieces.length; k++) {
      final index = rightToLeft ? pieces.length - 1 - k : k;
      final piece = pieces[index];
      final offset = offsets[index];
      for (var g = 0; g < piece.length; g++, at++) {
        glyphs[at] = piece.glyphs[g];
        clusters[at] = piece.clusters[g] + offset;
        advances[at] = piece.advances[g];
        glyphOffsets[at * 2] = piece.offsets[g * 2];
        glyphOffsets[at * 2 + 1] = piece.offsets[g * 2 + 1];
        if (piece.unsafeToBreak(g)) unsafe[at] = 1;
      }
    }
    return ShapedRun(
      face: face,
      glyphs: glyphs,
      advances: advances,
      offsets: glyphOffsets,
      clusters: clusters,
      unsafeToBreak: unsafe,
    );
  }
}

// One shape call's settings, for shaping and caching its pieces.
final class _Request {
  _Request(
    this.shaper,
    this.text,
    this.face,
    this.rightToLeft,
    this.script,
    this.language,
    this.features,
    this.start,
    this.end,
  );

  final CachingShaper shaper;
  final String text;
  final FontFace face;
  final bool rightToLeft;
  final UnicodeScript? script;
  final String? language;
  final List<OpenTypeFeature> features;
  final int start, end;

  ShapedRun direct(int a, int b) => shaper.inner.shape(
    text,
    a,
    b,
    face,
    rightToLeft: rightToLeft,
    script: script,
    language: language,
    features: features,
  );

  /// The cached result for [a] to [b], with clusters relative to [a], or
  /// null when [guard] is set and the result has far more glyphs than
  /// characters.
  ShapedRun? cached(int a, int b, {bool guard = false}) {
    final cache = shaper._caches[face] ??= <String, ShapedRun>{};
    // Context reaches a piece only at the run's edges: inside the run a
    // word follows a space and ends in spaces, which no shaping looks past.
    final key = [
      rightToLeft ? 'r' : 'l',
      script?.iso15924 ?? '',
      language ?? '',
      for (final f in features) '${f.tag}=${f.value}',
      a == start ? text.substring(a < 10 ? 0 : a - 10, a) : '',
      b == end
          ? text.substring(b, b + 10 > text.length ? text.length : b + 10)
          : '',
      a == 0 ? 'B' : '',
      b == text.length ? 'E' : '',
      text.substring(a, b),
    ].join('\u0000');
    var run = cache.remove(key);
    if (run == null) {
      final shaped = direct(a, b);
      if (guard && shaped.length > 4 * (b - a) + 16) return null;
      run = shaped._shifted(-a);
      if (cache.length >= shaper.capacity) cache.remove(cache.keys.first);
    }
    cache[key] = run;
    return run;
  }
}

bool _isCommon(UnicodeScript script) =>
    script == UnicodeScript.common ||
    script == UnicodeScript.inherited ||
    script == UnicodeScript.unknown;
