import 'dart:math' as math;
import 'dart:typed_data';

import '../font/font_collection.dart';
import '../font/font_face.dart';
import '../font/outline.dart';
import '../shaping/text_shaper.dart';
import '../unicode/bidi.dart';
import '../unicode/line_break.dart';
import '../unicode/segmentation.dart';
import '../unicode/unicode_properties.dart';

/// How a run of text is set: its font, size, spacing and color.
final class TextRunStyle {
  const TextRunStyle({
    this.family,
    this.size = 16,
    this.weight = 400,
    this.italic = false,
    this.letterSpacing = 0,
    this.wordSpacing = 0,
    this.height,
    this.color = 0xff000000,
    this.underline = false,
    this.strikethrough = false,
    this.overline = false,
    this.language,
  });

  /// The font family, or null for the collection's first fallback face.
  final String? family;

  /// The em size in layout units.
  final double size;

  /// The weight class, 100 to 900.
  final int weight;

  final bool italic;

  /// Extra advance after every glyph, in layout units.
  final double letterSpacing;

  /// Extra advance after every space, in layout units.
  final double wordSpacing;

  /// The line height as a multiple of [size], or null for the font's own
  /// ascender, descender and line gap.
  final double? height;

  /// The color as 32-bit ARGB.
  final int color;

  /// Whether lines under, through and over the run draw, at the positions
  /// and thicknesses the font's metrics give.
  final bool underline, strikethrough, overline;

  /// The BCP 47 language tag shaping uses for language-specific forms, or
  /// null to infer from the text.
  final String? language;

  TextRunStyle copyWith({
    String? family,
    double? size,
    int? weight,
    bool? italic,
    double? letterSpacing,
    double? wordSpacing,
    double? height,
    int? color,
    bool? underline,
    bool? strikethrough,
    bool? overline,
    String? language,
  }) => TextRunStyle(
    family: family ?? this.family,
    size: size ?? this.size,
    weight: weight ?? this.weight,
    italic: italic ?? this.italic,
    letterSpacing: letterSpacing ?? this.letterSpacing,
    wordSpacing: wordSpacing ?? this.wordSpacing,
    height: height ?? this.height,
    color: color ?? this.color,
    underline: underline ?? this.underline,
    strikethrough: strikethrough ?? this.strikethrough,
    overline: overline ?? this.overline,
    language: language ?? this.language,
  );
}

/// A string and the style it is set in.
final class StyledText {
  const StyledText(this.text, [this.style = const TextRunStyle()]);

  final String text;
  final TextRunStyle style;
}

/// Where lines sit horizontally in the layout's width. Start and end follow
/// each paragraph's direction.
enum LineAlignment { start, center, end }

/// One laid-out line.
final class TextLine {
  TextLine._({
    required this.index,
    required this.start,
    required this.end,
    required this.left,
    required this.top,
    required this.baseline,
    required this.height,
    required this.width,
    required this.ascent,
    required this.descent,
    required this.rightToLeft,
  });

  final int index;

  /// The UTF-16 range of the source text on this line, trailing spaces and
  /// the line break included.
  final int start, end;

  /// The left edge of the line's ink-free box in layout units.
  final double left;

  /// The top of the line box, y down.
  final double top;

  /// The baseline, y down.
  final double baseline;

  final double height;

  /// The width without trailing spaces.
  final double width;

  /// The tallest ascent and deepest descent of the line's fonts, positive.
  final double ascent, descent;

  /// Whether the line's paragraph runs right to left.
  final bool rightToLeft;
}

/// Glyphs of one face and style on one line, positioned in layout units.
final class GlyphRun {
  GlyphRun._({
    required this.face,
    required this.style,
    required this.line,
    required this.firstGlyph,
    required this.glyphs,
    required this.positions,
    required this.clusters,
    required this.left,
    required this.right,
    required this.baseline,
    required this.rightToLeft,
  });

  final FontFace face;
  final TextRunStyle style;

  /// The index of the run's line.
  final int line;

  /// The layout-wide index of the run's first glyph.
  final int firstGlyph;

  final Int32List glyphs;

  /// Each glyph's origin (x, y), on the baseline, y down.
  final Float64List positions;

  /// The UTF-16 index where each glyph's cluster starts.
  final Int32List clusters;

  /// The pen's start and end along the line, in layout units.
  final double left, right;

  /// The run's line's baseline, y down.
  final double baseline;

  /// Whether the run's text reads right to left. Its glyphs are in visual
  /// order either way, so [clusters] fall from left to right when true.
  final bool rightToLeft;

  int get length => glyphs.length;

  /// Layout units per font unit.
  double get scale => style.size / face.unitsPerEm;
}

/// Shapes and breaks styled text into lines of positioned glyph runs.
///
/// Paragraphs end at line and paragraph separators. Each resolves its
/// bidirectional levels (UAX #9), splits into runs of one level, script and
/// font, choosing fonts per grapheme cluster, and shapes each run in its own
/// direction. Lines break greedily at line break opportunities (UAX #14),
/// inside a word only when the word alone is wider than [maxWidth], and
/// their runs are then placed in visual order.
// TODO(text-layout-production): ellipsis, max lines, placeholders and
// justification.
// TODO(text-layout-speed): a warm re-layout spends its time in per-cluster
// itemization, line break opportunity objects, per-line visual order lists
// and bidi analysis lists; flat typed buffers reused across paragraphs
// would cut most of it.
// TODO(text-break-reshape): reshape the two sides of a break that falls
// where ShapedRun.unsafeToBreak is set, so joining and kerning across it
// are undone.
final class TextLayout {
  TextLayout(
    this.fonts,
    List<StyledText> spans, {
    this.maxWidth = double.infinity,
    this.align = LineAlignment.start,
    this.direction,
    TextShaper? shaper,
  }) : shaper = shaper ?? defaultShaper,
       _spans = List.unmodifiable(spans) {
    _layout();
  }

  /// The shaper layouts use unless given one: OpenType shaping with words
  /// cached across layouts.
  static final TextShaper defaultShaper = CachingShaper();

  final FontCollection fonts;
  final List<StyledText> _spans;
  final double maxWidth;
  final LineAlignment align;

  /// Every paragraph's base direction, or null to take each paragraph's
  /// from its first strong character, left to right when it has none.
  final WritingDirection? direction;

  final TextShaper shaper;

  List<StyledText> get spans => _spans;

  /// The source text, all spans joined.
  late final String text;

  late final List<TextLine> lines;
  late final List<GlyphRun> runs;

  /// The widest line's width.
  late final double width;

  late final double height;

  /// The number of glyphs in all runs.
  late final int glyphCount;

  /// Code points no face in [fonts] has, drawn as `.notdef`.
  late final Set<int> missingCodePoints;

  /// The outline of glyph [index] of [run], placed in layout units with y
  /// down.
  GlyphOutline placedOutline(GlyphRun run, int index) {
    final s = run.scale;
    return run.face
        .outline(run.glyphs[index])
        .transformed(
          s,
          0,
          0,
          -s,
          run.positions[index * 2],
          run.positions[index * 2 + 1],
        );
  }

  /// Every glyph's outline placed in layout units, y down, in glyph order.
  Iterable<GlyphOutline> outlines() sync* {
    for (final run in runs) {
      for (var i = 0; i < run.length; i++) {
        yield placedOutline(run, i);
      }
    }
  }

  late final List<int> _spanStarts;

  void _layout() {
    final buffer = StringBuffer();
    final spanStarts = <int>[];
    for (final span in _spans) {
      spanStarts.add(buffer.length);
      buffer.write(span.text);
    }
    text = buffer.toString();
    _spanStarts = spanStarts;
    final missing = <int>{};
    final primaries = <FontFace?>[
      for (final span in _spans)
        fonts.resolve(
          span.style.family,
          weight: span.style.weight,
          italic: span.style.italic,
        ),
    ];

    final outLines = <TextLine>[];
    final outRuns = <GlyphRun>[];
    final pending = <_Line>[];
    var y = 0.0;
    var glyphBase = 0;
    var paragraphStart = 0;
    while (true) {
      final (paragraphEnd, separator) = _paragraphEnd(paragraphStart);
      final bidi = BidiParagraph.analyze(
        text,
        start: paragraphStart,
        end: paragraphEnd,
        direction: direction,
      );
      final items = _itemize(
        paragraphStart,
        paragraphEnd,
        bidi,
        primaries,
        missing,
      );
      // The span an empty line takes its metrics from.
      final emptySpan = _spans.isEmpty
          ? -1
          : _spanAt(math.min(paragraphStart, math.max(0, text.length - 1)));

      // 1 where a line may break before the paragraph-relative index, 2
      // where it must.
      final breakKind = Uint8List(paragraphEnd - paragraphStart + 1);
      for (final o in lineBreaks(text, paragraphStart, paragraphEnd)) {
        breakKind[o.index - paragraphStart] = o.mandatory ? 2 : 1;
      }

      // Entries run in logical order, so right-to-left runs are read from
      // their last glyph back.
      var glyphTotal = 0;
      for (final item in items) {
        final shaped = shaper.shape(
          text,
          item.start,
          item.end,
          item.face,
          rightToLeft: item.level.isOdd,
          script: item.script,
          language: item.style.language,
        );
        item.shaped = shaped;
        glyphTotal += shaped.length;
      }
      final entries = _Entries(glyphTotal);
      for (var k = 0; k < items.length; k++) {
        final item = items[k];
        final shaped = item.shaped!;
        final scale = item.style.size / item.face.unitsPerEm;
        final n = shaped.length;
        var previous = -1;
        for (var i = 0; i < n; i++) {
          final g = item.level.isOdd ? n - 1 - i : i;
          final cluster = shaped.clusters[g];
          final unit = text.codeUnitAt(cluster);
          final firstOfCluster = cluster != previous;
          previous = cluster;
          final kind = firstOfCluster && cluster > paragraphStart
              ? breakKind[cluster - paragraphStart]
              : 0;
          entries.add(
            item: k,
            glyph: g,
            cluster: cluster,
            advance:
                shaped.advances[g] * scale +
                item.style.letterSpacing +
                (_isSpace(unit) ? item.style.wordSpacing : 0),
            space: _isSpace(unit) || _isLineEnd(unit),
            clusterStart: firstOfCluster,
            breakBefore: kind == 1,
            mandatoryBefore: kind == 2,
          );
        }
      }

      for (final range in _breakLines(entries)) {
        pending.add(
          _Line(
            items,
            entries,
            range.$1,
            range.$2,
            bidi: bidi,
            paragraphStart: paragraphStart,
            paragraphEnd: paragraphEnd,
            textStart: range.$1 < entries.length
                ? entries.cluster[range.$1]
                : paragraphStart,
            textEnd: range.$2 < entries.length
                ? entries.cluster[range.$2]
                : paragraphEnd + separator,
            emptyStyle: emptySpan < 0
                ? null
                : (_spans[emptySpan].style, primaries[emptySpan]),
          ),
        );
      }
      if (separator == 0) break;
      paragraphStart = paragraphEnd + separator;
    }

    var widest = 0.0;
    for (final line in pending) {
      widest = math.max(widest, line.width);
    }
    final alignWidth = maxWidth.isFinite ? maxWidth : widest;
    for (final line in pending) {
      final (ascent, descent, lineHeight, leading) = line.metrics();
      final rtl = line.bidi.level.isOdd;
      final left = switch (align) {
        LineAlignment.start => rtl ? alignWidth - line.width : 0.0,
        LineAlignment.center => (alignWidth - line.width) / 2,
        LineAlignment.end => rtl ? 0.0 : alignWidth - line.width,
      };
      final baseline = y + leading / 2 + ascent;
      final index = outLines.length;
      outLines.add(
        TextLine._(
          index: index,
          start: line.textStart,
          end: line.textEnd,
          left: left,
          top: y,
          baseline: baseline,
          height: lineHeight,
          width: line.width,
          ascent: ascent,
          descent: descent,
          rightToLeft: rtl,
        ),
      );
      // Trailing spaces take the paragraph's level (UAX #9 L1), so in a
      // right-to-left paragraph they hang off the line's left edge.
      var x = rtl ? left - line.trailingWidth : left;
      final order = line.visualOrder();
      var i = 0;
      while (i < order.length) {
        final itemIndex = line.entries.item[order[i]];
        final item = line.items[itemIndex];
        final shaped = item.shaped!;
        final scale = item.style.size / item.face.unitsPerEm;
        var j = i;
        while (j < order.length && line.entries.item[order[j]] == itemIndex) {
          j++;
        }
        final n = j - i;
        final runLeft = x;
        final glyphs = Int32List(n);
        final positions = Float64List(n * 2);
        final clusters = Int32List(n);
        for (var k = 0; k < n; k++) {
          final e = order[i + k];
          final g = line.entries.glyph[e];
          glyphs[k] = shaped.glyphs[g];
          clusters[k] = shaped.clusters[g];
          positions[k * 2] = x + shaped.offsets[g * 2] * scale;
          positions[k * 2 + 1] = baseline - shaped.offsets[g * 2 + 1] * scale;
          x += line.entries.advance[e];
        }
        outRuns.add(
          GlyphRun._(
            face: item.face,
            style: item.style,
            line: index,
            firstGlyph: glyphBase,
            glyphs: glyphs,
            positions: positions,
            clusters: clusters,
            left: runLeft,
            right: x,
            baseline: baseline,
            rightToLeft: item.level.isOdd,
          ),
        );
        glyphBase += n;
        i = j;
      }
      y += lineHeight;
    }
    lines = List.unmodifiable(outLines);
    runs = List.unmodifiable(outRuns);
    width = widest;
    height = y;
    glyphCount = glyphBase;
    missingCodePoints = Set.unmodifiable(missing);
  }

  int _spanAt(int i) {
    var lo = 0, hi = _spanStarts.length - 1;
    while (lo < hi) {
      final mid = (lo + hi + 1) >> 1;
      if (_spanStarts[mid] <= i) {
        lo = mid;
      } else {
        hi = mid - 1;
      }
    }
    return lo;
  }

  int _spanEnd(int span) =>
      span + 1 < _spanStarts.length ? _spanStarts[span + 1] : text.length;

  // The end of the paragraph starting at [start] and the length of the
  // separator after it (CR LF counts as one), zero at the end of the text.
  (int, int) _paragraphEnd(int start) {
    for (var i = start; i < text.length; i++) {
      final unit = text.codeUnitAt(i);
      if (unit == 0x0d) {
        final crlf = i + 1 < text.length && text.codeUnitAt(i + 1) == 0x0a;
        return (i, crlf ? 2 : 1);
      }
      if (unit == 0x0a ||
          unit == 0x85 ||
          unit == 0x2029 ||
          (unit >= 0x1c && unit <= 0x1e)) {
        return (i, 1);
      }
    }
    return (text.length, 0);
  }

  // Splits a paragraph into items of one span, bidi level, script and face.
  // A grapheme cluster takes one face that has every character of it; a
  // cluster of common characters (spaces, punctuation) stays in the face
  // before it when that face has them, so fallback does not split runs at
  // every space.
  List<_Item> _itemize(
    int start,
    int end,
    BidiParagraph bidi,
    List<FontFace?> primaries,
    Set<int> missing,
  ) {
    final scripts = _scriptRuns(start, end);
    final items = <_Item>[];
    _Item? current;
    final codePoints = <int>[];
    void place(int from, int to, int span) {
      final primary = primaries[span];
      if (primary == null) return;
      codePoints.clear();
      var common = true;
      for (var i = from; i < to;) {
        final cp = _codePointAt(i, to);
        codePoints.add(cp);
        final script = UnicodeProperties.script(cp);
        if (script != UnicodeScript.common &&
            script != UnicodeScript.inherited) {
          common = false;
        }
        i += cp > 0xffff ? 2 : 1;
      }
      final level = bidi.levels[from - start];
      final script = scripts[from - start];
      final emoji = _emojiPresentation(codePoints);
      // Emoji never stay in the face before them, and nothing else stays in
      // an emoji face.
      final sticky =
          current != null &&
          current!.span == span &&
          current!.level == level &&
          !emoji &&
          !current!.face.hasColorGlyphs &&
          (identical(current!.face, primary) || common);
      final face = sticky && _covers(current!.face, codePoints)
          ? current!.face
          : fonts.faceForAll(codePoints, primary, emoji: emoji);
      for (final cp in codePoints) {
        if (cp >= 0x20 &&
            face.glyphOf(cp) == 0 &&
            !UnicodeProperties.isDefaultIgnorable(cp)) {
          missing.add(cp);
        }
      }
      if (current == null ||
          current!.span != span ||
          !identical(current!.face, face) ||
          current!.level != level ||
          current!.script != script) {
        current = _Item(_spans[span].style, span, face, level, script, from);
        items.add(current!);
      }
      current!.end = to;
    }

    for (var clusterStart = start; clusterStart < end;) {
      final boundary = math.min(nextGraphemeBoundary(text, clusterStart), end);
      // A style change inside a cluster splits it.
      for (var from = clusterStart; from < boundary;) {
        final span = _spanAt(from);
        final to = math.min(boundary, _spanEnd(span));
        place(from, to, span);
        from = to;
      }
      clusterStart = boundary;
    }
    return items;
  }

  // Each code unit's script run, resolved through script extensions:
  // common and inherited characters join the run around them, and a run
  // keeps the scripts all of its characters share.
  // TODO(text-script-brackets): resolve paired brackets to the script of
  // their opening bracket, as UAX #24 suggests.
  List<UnicodeScript?> _scriptRuns(int start, int end) {
    final out = List<UnicodeScript?>.filled(end - start, null);
    var runStart = start;
    List<UnicodeScript>? shared;
    void close(int at) {
      final script = shared?.first;
      for (var i = runStart; i < at; i++) {
        out[i - start] = script;
      }
    }

    for (var i = start; i < end;) {
      final cp = _codePointAt(i, end);
      final scripts = UnicodeProperties.scriptExtensions(cp);
      final wildcard =
          scripts.length == 1 &&
          (scripts.first == UnicodeScript.common ||
              scripts.first == UnicodeScript.inherited);
      if (!wildcard) {
        final previous = shared;
        if (previous == null) {
          shared = scripts;
        } else if (identical(previous, scripts) ||
            (previous.length == 1 &&
                scripts.length == 1 &&
                previous.first == scripts.first)) {
          // The run continues in the same script.
        } else {
          final both = [
            for (final s in previous)
              if (scripts.contains(s)) s,
          ];
          if (both.isNotEmpty) {
            shared = both;
          } else {
            close(i);
            runStart = i;
            shared = scripts;
          }
        }
      }
      i += cp > 0xffff ? 2 : 1;
    }
    close(end);
    return out;
  }

  int _codePointAt(int i, int end) {
    final unit = text.codeUnitAt(i);
    if (unit >= 0xd800 && unit < 0xdc00 && i + 1 < end) {
      final low = text.codeUnitAt(i + 1);
      if (low >= 0xdc00 && low < 0xe000) {
        return 0x10000 + (unit - 0xd800) * 0x400 + (low - 0xdc00);
      }
    }
    return unit;
  }

  // Whether a grapheme cluster asks for emoji presentation (UTS #51):
  // VS15 asks for text and VS16 for emoji; keycaps, emoji ZWJ sequences,
  // modifiers, flags and tag sequences are emoji; otherwise the first
  // character's Emoji_Presentation property decides.
  static bool _emojiPresentation(List<int> codePoints) {
    if (codePoints.isEmpty) return false;
    var joined = false, pictographic = false;
    for (final cp in codePoints) {
      if (cp == 0xfe0e) return false;
      if (cp == 0xfe0f || cp == 0x20e3) return true;
      if (cp >= 0xe0020 && cp <= 0xe007f) return true;
      if (UnicodeProperties.isEmojiModifier(cp)) return true;
      if (cp == 0x200d) joined = true;
      if (UnicodeProperties.isExtendedPictographic(cp)) pictographic = true;
    }
    if (joined && pictographic) return true;
    final first = codePoints.first;
    if (first >= 0x1f1e6 && first <= 0x1f1ff) return true;
    return UnicodeProperties.isEmojiPresentation(first);
  }

  static bool _covers(FontFace face, List<int> codePoints) {
    for (final cp in codePoints) {
      if (face.glyphOf(cp) == 0 && !UnicodeProperties.isDefaultIgnorable(cp)) {
        return false;
      }
    }
    return true;
  }

  // Greedy line ranges of [entries] as (from, to) entry indices.
  List<(int, int)> _breakLines(_Entries entries) {
    final n = entries.length;
    if (n == 0) return const [(0, 0)];
    final out = <(int, int)>[];
    var lineStart = 0;
    var x = 0.0;
    var lastBreak = -1;
    for (var e = 0; e < n; e++) {
      if (entries.mandatoryBefore[e] && e > lineStart) {
        out.add((lineStart, e));
        lineStart = e;
        lastBreak = -1;
        x = 0;
      }
      if (entries.breakBefore[e] && e > lineStart) lastBreak = e;
      final advance = entries.advance[e];
      if (!entries.space[e] && e > lineStart && x + advance > maxWidth) {
        if (lastBreak > lineStart) {
          out.add((lineStart, lastBreak));
          lineStart = lastBreak;
        } else {
          // A word wider than the line breaks at the last cluster start.
          var at = e;
          while (at > lineStart && !entries.clusterStart[at]) {
            at--;
          }
          if (at == lineStart) at = e;
          out.add((lineStart, at));
          lineStart = at;
        }
        lastBreak = -1;
        x = 0;
        for (var k = lineStart; k < e; k++) {
          x += entries.advance[k];
        }
      }
      x += advance;
    }
    out.add((lineStart, n));
    return out;
  }

  static bool _isSpace(int unit) =>
      unit == 0x20 || unit == 0x09 || unit == 0xa0 || unit == 0x3000;

  // Forced line ends inside a paragraph, which hang like trailing spaces.
  static bool _isLineEnd(int unit) =>
      unit == 0x0b || unit == 0x0c || unit == 0x2028;
}

final class _Item {
  _Item(this.style, this.span, this.face, this.level, this.script, this.start)
    : end = start;

  final TextRunStyle style;
  final int span;
  final FontFace face;

  /// The bidi level, odd for right to left.
  final int level;

  /// The script run, or null when only common characters were seen.
  final UnicodeScript? script;
  final int start;
  int end;
  ShapedRun? shaped;
}

final class _Entries {
  _Entries(int capacity)
    : item = Int32List(capacity),
      glyph = Int32List(capacity),
      cluster = Int32List(capacity),
      advance = Float64List(capacity),
      space = List.filled(capacity, false),
      clusterStart = List.filled(capacity, false),
      breakBefore = List.filled(capacity, false),
      mandatoryBefore = List.filled(capacity, false);

  final Int32List item;
  final Int32List glyph;
  final Int32List cluster;
  final Float64List advance;
  final List<bool> space;
  final List<bool> clusterStart;
  final List<bool> breakBefore;
  final List<bool> mandatoryBefore;

  int length = 0;

  void add({
    required int item,
    required int glyph,
    required int cluster,
    required double advance,
    required bool space,
    required bool clusterStart,
    required bool breakBefore,
    required bool mandatoryBefore,
  }) {
    final at = length++;
    this.item[at] = item;
    this.glyph[at] = glyph;
    this.cluster[at] = cluster;
    this.advance[at] = advance;
    this.space[at] = space;
    this.clusterStart[at] = clusterStart;
    this.breakBefore[at] = breakBefore;
    this.mandatoryBefore[at] = mandatoryBefore;
  }
}

final class _Line {
  _Line(
    this.items,
    this.entries,
    this.from,
    this.to, {
    required this.bidi,
    required this.paragraphStart,
    required this.paragraphEnd,
    required this.textStart,
    required this.textEnd,
    required this.emptyStyle,
  });

  final List<_Item> items;
  final _Entries entries;
  final int from, to;
  final BidiParagraph bidi;
  final int paragraphStart, paragraphEnd;
  final int textStart, textEnd;
  final (TextRunStyle, FontFace?)? emptyStyle;

  /// The width of the spaces at the line's logical end.
  double get trailingWidth {
    var w = 0.0;
    for (var e = to; e > from && entries.space[e - 1]; e--) {
      w += entries.advance[e - 1];
    }
    return w;
  }

  /// The line's entries in visual order, from the bidi runs of its text.
  /// Entries are in logical order, sorted by cluster.
  List<int> visualOrder() {
    final order = <int>[];
    if (from == to) return order;
    final lineEnd = math.min(textEnd, paragraphEnd);
    // The first entry at or after [index], within the line.
    int lowerBound(int index) {
      var lo = from, hi = to;
      while (lo < hi) {
        final mid = (lo + hi) >> 1;
        if (entries.cluster[mid] < index) {
          lo = mid + 1;
        } else {
          hi = mid;
        }
      }
      return lo;
    }

    for (final run in bidi.lineRuns(
      textStart - paragraphStart,
      lineEnd - paragraphStart,
    )) {
      final a = lowerBound(paragraphStart + run.start);
      final b = lowerBound(paragraphStart + run.end);
      if (run.level.isOdd) {
        for (var e = b - 1; e >= a; e--) {
          order.add(e);
        }
      } else {
        for (var e = a; e < b; e++) {
          order.add(e);
        }
      }
    }
    return order;
  }

  /// The width without trailing spaces.
  double get width {
    var end = to;
    while (end > from && entries.space[end - 1]) {
      end--;
    }
    var w = 0.0;
    for (var e = from; e < end; e++) {
      w += entries.advance[e];
    }
    return w;
  }

  /// Ascent, descent, line height and leading, from every face on the line
  /// (or the paragraph's style for an empty line).
  (double, double, double, double) metrics() {
    var ascent = 0.0, descent = 0.0, gap = 0.0;
    double? fixedHeight;
    void take(TextRunStyle style, FontFace face) {
      final s = style.size / face.unitsPerEm;
      ascent = math.max(ascent, face.metrics.ascender * s);
      descent = math.max(descent, -face.metrics.descender * s);
      gap = math.max(gap, face.metrics.lineGap * s);
      final h = style.height;
      if (h != null) fixedHeight = math.max(fixedHeight ?? 0, h * style.size);
    }

    final seen = <int>{};
    for (var e = from; e < to; e++) {
      if (seen.add(entries.item[e])) {
        final item = items[entries.item[e]];
        take(item.style, item.face);
      }
    }
    if (seen.isEmpty) {
      final empty = emptyStyle;
      if (empty != null && empty.$2 != null) take(empty.$1, empty.$2!);
    }
    final natural = ascent + descent;
    final height = fixedHeight ?? natural + gap;
    return (ascent, descent, height, height - natural);
  }
}
