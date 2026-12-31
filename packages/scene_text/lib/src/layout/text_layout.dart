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
import '../unicode/word_dictionary.dart';
import 'hyphenator.dart';

part 'text_layout_queries.dart';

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
    this.hyphenator,
    this.wordDictionaries = const [],
    this.variations = const {},
    this.opticalSizing = true,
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

  /// Where words may break with a hyphen, or null to break them only at
  /// soft hyphens (U+00AD).
  final Hyphenator? hyphenator;

  /// The words lines may break between in scripts written without spaces,
  /// such as Thai, Lao, Khmer and Burmese. A phrase in a script with no
  /// dictionary here breaks only where the whole phrase is wider than the
  /// line.
  final List<WordDictionary> wordDictionaries;

  /// Variable font axis values by tag, such as `wght` or `wdth`. A face
  /// without an axis ignores its value, and values are clamped to each
  /// axis's range. Each distinct set of values is an instance kept as long
  /// as its font.
  final Map<String, double> variations;

  /// Whether a face with an optical size axis (`opsz`) is set at the run's
  /// [size], unless [variations] sets the axis.
  ///
  /// The axis takes [size] in layout units, as browsers take CSS pixels,
  /// rounded to a quarter unit so nearby sizes share an instance. Turn it
  /// off, or set `opsz` in [variations], for layouts in other units.
  final bool opticalSizing;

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
    Hyphenator? hyphenator,
    List<WordDictionary>? wordDictionaries,
    Map<String, double>? variations,
    bool? opticalSizing,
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
    hyphenator: hyphenator ?? this.hyphenator,
    wordDictionaries: wordDictionaries ?? this.wordDictionaries,
    variations: variations ?? this.variations,
    opticalSizing: opticalSizing ?? this.opticalSizing,
  );
}

/// A string and the style it is set in, or a placeholder box.
final class StyledText {
  const StyledText(this.text, [this.style = const TextRunStyle()])
    : placeholder = null;

  /// A box lines make room for, as one U+FFFC in the layout's text.
  ///
  /// [style] gives the font whose metrics the box aligns to.
  const StyledText.placeholder(
    TextPlaceholder this.placeholder, [
    this.style = const TextRunStyle(),
  ]) : text = '\uFFFC';

  final String text;
  final TextRunStyle style;
  final TextPlaceholder? placeholder;
}

/// A box set inline with text, for an image, sprite or widget.
final class TextPlaceholder {
  const TextPlaceholder(
    this.width,
    this.height, {
    this.alignment = TextPlaceholderAlignment.baseline,
    this.baselineOffset,
  });

  final double width, height;
  final TextPlaceholderAlignment alignment;

  /// For [TextPlaceholderAlignment.baseline], the distance from the box's
  /// top down to the baseline, or null to rest its bottom on the baseline.
  final double? baselineOffset;
}

/// How a [TextPlaceholder] sits on its line.
enum TextPlaceholderAlignment {
  /// [TextPlaceholder.baselineOffset] below its top on the baseline.
  baseline,

  /// Its bottom on the baseline.
  aboveBaseline,

  /// Its top on the baseline.
  belowBaseline,

  /// Its top at the line's font ascent.
  top,

  /// Its bottom at the line's font descent.
  bottom,

  /// Centered between the line's font ascent and descent.
  middle,
}

/// Where a placeholder was placed, in layout units, y down.
final class PlaceholderBox {
  const PlaceholderBox._(
    this.index,
    this.span,
    this.offset,
    this.line,
    this.left,
    this.top,
    this.right,
    this.bottom,
  );

  /// The placeholder's place among the layout's placeholders, in text
  /// order.
  final int index;

  /// The index of its span.
  final int span;

  /// The UTF-16 index of its U+FFFC.
  final int offset;

  final int line;
  final double left, top, right, bottom;
}

/// Where lines sit horizontally in the layout's width. Start and end follow
/// each paragraph's direction; left and right do not.
enum LineAlignment {
  start,
  center,
  end,
  left,
  right,

  /// Lines stretch to the width at spaces, and between characters of
  /// Chinese and Japanese, except a paragraph's last line and a line ending
  /// at a forced break, which align to the start.
  justify,
}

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
    required this.hardBreak,
    required this.ellipsized,
  });

  final int index;

  /// The UTF-16 range of the source text on this line, trailing spaces and
  /// the line break included. An ellipsized line ends where its text was
  /// cut.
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

  /// The tallest ascent and deepest descent of the line's fonts and
  /// placeholders, positive.
  final double ascent, descent;

  /// Whether the line's paragraph runs right to left.
  final bool rightToLeft;

  /// Whether the line ends at a line or paragraph separator, so a caret
  /// after it belongs to the next line.
  final bool hardBreak;

  /// Whether the line ends with the layout's ellipsis, standing for all the
  /// text after [end].
  final bool ellipsized;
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
    required this.advances,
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

  /// Each glyph's advance in layout units, spacing and justification
  /// included.
  final Float64List advances;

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

/// Shapes and breaks styled text into lines of positioned glyph runs, and
/// answers hit tests, caret and selection geometry and cursor movement over
/// them.
///
/// Paragraphs end at line and paragraph separators. Each resolves its
/// bidirectional levels (UAX #9), splits into runs of one level, script and
/// font, choosing fonts per grapheme cluster, and shapes each run in its own
/// direction. Lines break greedily at line break opportunities (UAX #14),
/// at soft hyphens and a style's hyphenation points, between the words a
/// style's dictionaries find in scripts written without spaces, and inside
/// a word only when the word alone is wider than [maxWidth]. A line's ends
/// are shaped again where the break falls between glyphs that shaped
/// together, and its runs are then placed in visual order.
///
/// Text offsets are UTF-16 code units, as Flutter's text APIs count them.
// TODO(text-layout-speed): a warm re-layout spends its time in per-cluster
// itemization, line break opportunity objects, per-line visual order lists
// and bidi analysis lists; flat typed buffers reused across paragraphs
// would cut most of it.
// TODO(text-break-reshape-fit): a line whose ends grow when shaped again
// can overflow maxWidth; break such a line again at an earlier opportunity.
// TODO(text-knuth-plass): optimal paragraph breaking as an alternative to
// greedy breaking, with hyphen and looseness penalties.
// TODO(text-tabs): tab stops; a tab is set as the font's tab or space glyph.
// TODO(text-kashida): justify Arabic by elongating joins rather than spaces.
final class TextLayout {
  TextLayout(
    this.fonts,
    List<StyledText> spans, {
    this.maxWidth = double.infinity,
    this.maxLines,
    String? ellipsis,
    this.align = LineAlignment.start,
    this.direction,
    this.fallbackMetrics = false,
    TextShaper? shaper,
  }) : shaper = shaper ?? defaultShaper,
       ellipsis = ellipsis == null || ellipsis.isEmpty ? null : ellipsis,
       _spans = List.unmodifiable(spans) {
    if (maxLines != null && maxLines! < 1) {
      throw ArgumentError.value(maxLines, 'maxLines', 'must be at least 1');
    }
    _layout();
  }

  /// The shaper layouts use unless given one: OpenType shaping with words
  /// cached across layouts.
  static final TextShaper defaultShaper = CachingShaper();

  final FontCollection fonts;
  final List<StyledText> _spans;
  final double maxWidth;

  /// The most lines laid out, or null for no limit.
  final int? maxLines;

  /// The string that ends the last line when text is cut, or null to cut
  /// without one.
  ///
  /// With [maxLines], the last line takes the rest of its paragraph without
  /// wrapping and is cut to fit at a grapheme boundary when more text
  /// follows it. Without, the first line that would wrap is the last.
  final String? ellipsis;

  final LineAlignment align;

  /// Every paragraph's base direction, or null to take each paragraph's
  /// from its first strong character, left to right when it has none.
  final WritingDirection? direction;

  /// Whether fallback faces' ascent, descent and line gap join the line box.
  /// When false a line takes its height from its spans' own fonts, so a
  /// fallback glyph (an emoji, another script) does not move the lines.
  final bool fallbackMetrics;

  final TextShaper shaper;

  List<StyledText> get spans => _spans;

  /// The source text, all spans joined.
  late final String text;

  late final List<TextLine> lines;
  late final List<GlyphRun> runs;

  /// Every placeholder that was laid out, in text order.
  late final List<PlaceholderBox> placeholders;

  /// The widest line's width.
  late final double width;

  late final double height;

  /// The number of glyphs in all runs.
  late final int glyphCount;

  /// Code points no face in [fonts] has, drawn as `.notdef`.
  late final Set<int> missingCodePoints;

  /// Whether text was left out, because of [maxLines] or because [ellipsis]
  /// ended the first line that wrapped.
  late final bool didExceedMaxLines;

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

  /// The caret position nearest the point ([x], [y]), on the line at [y]
  /// (the first or last line beyond them). The position attaches to the
  /// cluster under the point, so its caret draws on the side clicked even
  /// where the text changes direction.
  CaretPosition positionAt(double x, double y) {
    if (lines.isEmpty) return const CaretPosition(0);
    return _positionOnLine(this, _lineAtY(this, y), x);
  }

  /// Where the caret at [position] draws. Offsets inside a grapheme snap
  /// back to its start.
  CaretBox caretAt(CaretPosition position) => _caretAt(this, position);

  /// The index of the line [position] is on.
  int lineOf(CaretPosition position) =>
      _lineIndexOf(this, _snap(text, position.offset), position.affinity);

  /// Boxes covering the graphemes in the UTF-16 range [start] to [end], one
  /// per run of one direction on each line, in visual order.
  List<SelectionBox> selectionBoxes(int start, int end) =>
      _selectionBoxes(this, start, end);

  /// The grapheme cluster under or nearest the point ([x], [y]).
  TextCluster? clusterAt(double x, double y) =>
      lines.isEmpty ? null : _clusterOnLine(this, _lineAtY(this, y), x);

  /// The grapheme cluster that starts or contains [offset], or null where
  /// there is none (a line break, the end of the text).
  TextCluster? clusterOf(int offset) => _clusterOf(this, offset);

  /// The caret one grapheme to the left on screen, through text of either
  /// direction, onto the neighboring line at a line's edge.
  CaretPosition moveLeft(CaretPosition position) =>
      lines.isEmpty ? position : _moveVisually(this, position, false);

  /// The caret one grapheme to the right on screen.
  CaretPosition moveRight(CaretPosition position) =>
      lines.isEmpty ? position : _moveVisually(this, position, true);

  /// The caret one grapheme later in the text.
  CaretPosition moveForward(CaretPosition position) =>
      lines.isEmpty ? position : _moveLogically(this, position, true);

  /// The caret one grapheme earlier in the text.
  CaretPosition moveBackward(CaretPosition position) =>
      lines.isEmpty ? position : _moveLogically(this, position, false);

  /// The caret [count] lines down (up when negative) nearest [x], or the
  /// caret's own x. Past the first line it goes to the text's start, past
  /// the last to its end.
  CaretPosition moveVertically(CaretPosition position, int count, {double? x}) {
    if (lines.isEmpty) return position;
    final target = lineOf(position) + count;
    if (target < 0) return const CaretPosition(0);
    if (target >= lines.length) {
      return CaretPosition(_reachableEnd(this), CaretAffinity.upstream);
    }
    return _positionOnLine(this, target, x ?? caretAt(position).x);
  }

  /// The word segment (UAX #29) containing [offset]: a word, a run of
  /// spaces or a punctuation mark.
  ({int start, int end}) wordBoundary(int offset) =>
      _wordBoundary(this, offset);

  /// The end of the first word after [offset] with a letter or number in
  /// it, or the text's end.
  int nextWordEnd(int offset) => _nextWordEnd(this, offset);

  /// The start of the last word before [offset] with a letter or number in
  /// it, or zero.
  int previousWordStart(int offset) => _previousWordStart(this, offset);

  /// The text range of [position]'s line without its line break. A caret
  /// at its end takes [CaretAffinity.upstream] to stay on a wrapped line.
  ({int start, int end}) lineBoundary(CaretPosition position) =>
      lines.isEmpty ? (start: 0, end: 0) : _lineBoundary(this, position);

  late final List<int> _wordBreaks = wordBoundaries(text).toList();

  late final List<int> _spanStarts;
  late final bool _usesDictionaries = _spans.any(
    (span) => span.style.wordDictionaries.isNotEmpty,
  );
  late final List<_LineCells> _cells;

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
        switch (fonts.resolve(
          span.style.family,
          weight: span.style.weight,
          italic: span.style.italic,
        )) {
          final face? => _instanced(face, span.style),
          null => null,
        },
    ];

    final pending = <_Line>[];
    var exceeded = false;
    var paragraphStart = 0;
    paragraphs:
    while (true) {
      final (paragraphEnd, separator) = _paragraphEnd(paragraphStart);
      final paragraph = _Paragraph(
        this,
        paragraphStart,
        paragraphEnd,
        separator,
        primaries,
        missing,
      );
      final limit = maxLines == null ? null : maxLines! - pending.length;
      final (breaks, more) = paragraph.breakLines(
        limit: limit,
        stopAtWrap: ellipsis != null && maxLines == null,
      );
      for (var r = 0; r < breaks.length; r++) {
        final b = breaks[r];
        final cut =
            r == breaks.length - 1 &&
            (more ||
                (separator != 0 &&
                    maxLines != null &&
                    pending.length + 1 >= maxLines!));
        if (cut) {
          exceeded = true;
          pending.add(
            ellipsis == null ? paragraph.line(b) : paragraph.ellipsized(b),
          );
          break paragraphs;
        }
        pending.add(paragraph.line(b));
      }
      if (separator == 0) break;
      paragraphStart = paragraphEnd + separator;
    }
    _place(pending);
    didExceedMaxLines = exceeded;
    missingCodePoints = Set.unmodifiable(missing);
  }

  void _place(List<_Line> pending) {
    final outLines = <TextLine>[];
    final outRuns = <GlyphRun>[];
    final outBoxes = <PlaceholderBox>[];
    final cells = <_LineCells>[];
    var widest = 0.0;
    for (final line in pending) {
      widest = math.max(widest, line.width);
    }
    final alignWidth = maxWidth.isFinite ? maxWidth : widest;
    var y = 0.0;
    var glyphBase = 0;
    for (final line in pending) {
      final (ascent, descent, lineHeight, above) = line.metrics(
        fallbackMetrics,
      );
      final rtl = line.paragraph.level.isOdd;
      var width = line.width;
      if (align == LineAlignment.justify &&
          !line.hard &&
          !line.ellipsis &&
          !identical(line, pending.last)) {
        width = line.justify(alignWidth);
      }
      final startLeft = rtl ? alignWidth - width : 0.0;
      final left = switch (align) {
        LineAlignment.start || LineAlignment.justify => startLeft,
        LineAlignment.center => (alignWidth - width) / 2,
        LineAlignment.end => rtl ? 0.0 : alignWidth - width,
        LineAlignment.left => 0.0,
        LineAlignment.right => alignWidth - width,
      };
      final baseline = y + above;
      final index = outLines.length;
      outLines.add(
        TextLine._(
          index: index,
          start: line.textStart,
          end: line.ellipsis ? line.contentEnd : line.textEnd,
          left: left,
          top: y,
          baseline: baseline,
          height: lineHeight,
          width: width,
          ascent: ascent,
          descent: descent,
          rightToLeft: rtl,
          hardBreak: line.hard,
          ellipsized: line.ellipsis,
        ),
      );
      final entries = line.entries;
      final order = line.visualOrder();
      final lineCells = _LineCells(
        order.length,
        line.contentEnd,
        line.ellipsis ? text.length : line.contentEnd,
      );
      // Trailing spaces take the paragraph's level (UAX #9 L1), so in a
      // right-to-left paragraph they hang off the line's left edge.
      var x = rtl ? left - line.trailingWidth : left;
      var i = 0;
      while (i < order.length) {
        final itemIndex = entries.item[order[i]];
        final item = line.paragraph.items[itemIndex];
        final shaped = item.shaped!;
        final scale = item.style.size / item.face.unitsPerEm;
        var j = i;
        while (j < order.length && entries.item[order[j]] == itemIndex) {
          j++;
        }
        final n = j - i;
        final runLeft = x;
        final placeholder = item.placeholder;
        if (placeholder != null) {
          for (var k = 0; k < n; k++) {
            final e = order[i + k];
            final advance = entries.advance[e];
            final (pa, pd) = line.placeholderExtent(placeholder);
            outBoxes.add(
              PlaceholderBox._(
                outBoxes.length,
                item.span,
                entries.cluster[e],
                index,
                x,
                baseline - pa,
                x + advance,
                baseline + pd,
              ),
            );
            lineCells.add(
              entries.cluster[e],
              x,
              advance,
              item.level.isOdd,
              true,
            );
            x += advance;
          }
          i = j;
          continue;
        }
        final glyphs = Int32List(n);
        final positions = Float64List(n * 2);
        final advances = Float64List(n);
        final clusters = Int32List(n);
        final opaque = item.kind == _Item.ellipsisKind;
        final itemRtl = item.level.isOdd;
        for (var k = 0; k < n; k++) {
          final e = order[i + k];
          final g = entries.glyph[e];
          glyphs[k] = shaped.glyphs[g];
          clusters[k] = shaped.clusters[g];
          positions[k * 2] = x + shaped.offsets[g * 2] * scale;
          positions[k * 2 + 1] = baseline - shaped.offsets[g * 2 + 1] * scale;
          final advance = entries.advance[e];
          advances[k] = advance;
          lineCells.add(
            entries.cluster[e],
            x,
            advance,
            itemRtl,
            opaque,
            opaque ? null : item.face,
          );
          x += advance;
        }
        outRuns.add(
          GlyphRun._(
            face: item.face,
            style: item.style,
            line: index,
            firstGlyph: glyphBase,
            glyphs: glyphs,
            positions: positions,
            advances: advances,
            clusters: clusters,
            left: runLeft,
            right: x,
            baseline: baseline,
            rightToLeft: itemRtl,
          ),
        );
        glyphBase += n;
        i = j;
      }
      cells.add(lineCells);
      y += lineHeight;
      widest = math.max(widest, width);
    }
    lines = List.unmodifiable(outLines);
    runs = List.unmodifiable(outRuns);
    placeholders = List.unmodifiable(outBoxes);
    _cells = cells;
    width = widest;
    height = y;
    glyphCount = glyphBase;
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
      if (_isParagraphSeparator(unit)) return (i, 1);
    }
    return (text.length, 0);
  }

  static bool _isParagraphSeparator(int unit) =>
      unit == 0x0a ||
      unit == 0x0d ||
      unit == 0x85 ||
      unit == 0x2029 ||
      (unit >= 0x1c && unit <= 0x1e);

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

  static bool _isSpace(int unit) =>
      unit == 0x20 || unit == 0x09 || unit == 0xa0 || unit == 0x3000;

  // Forced line ends inside a paragraph, which hang like trailing spaces.
  static bool _isLineEnd(int unit) =>
      unit == 0x0b || unit == 0x0c || unit == 0x2028;
}

// Break kinds before an entry.
const int _noBreak = 0, _canBreak = 1, _mustBreak = 2, _hyphenBreak = 3;

/// One paragraph's items, shaped, and its entries, one per glyph in
/// logical order.
final class _Paragraph {
  _Paragraph(
    this.layout,
    this.start,
    this.end,
    this.separator,
    List<FontFace?> primaries,
    Set<int> missing,
  ) : bidi = BidiParagraph.analyze(
        layout.text,
        start: start,
        end: end,
        direction: layout.direction,
      ) {
    final text = layout.text;
    _itemize(primaries, missing);
    final spans = layout._spans;
    final emptySpan = spans.isEmpty
        ? -1
        : layout._spanAt(math.min(start, math.max(0, text.length - 1)));
    emptyStyle = emptySpan < 0
        ? null
        : (spans[emptySpan].style, primaries[emptySpan]);

    // 1 where a line may break before the paragraph-relative index, 2
    // where it must, 3 where it may with a hyphen.
    breakKind = Uint8List(end - start + 1);
    for (final o in lineBreaks(text, start, end)) {
      final at = o.index;
      breakKind[at - start] = o.mandatory
          ? _mustBreak
          : at > start && text.codeUnitAt(at - 1) == 0xad
          ? _hyphenBreak
          : _canBreak;
    }
    if (layout._usesDictionaries) _breakWords();
    for (final item in items) {
      final hyphenator = item.style.hyphenator;
      if (hyphenator == null || item.placeholder != null) continue;
      _hyphenate(item, hyphenator);
    }

    var glyphTotal = 0;
    for (final item in items) {
      final placeholder = item.placeholder;
      item.shaped = placeholder != null
          ? ShapedRun(
              face: item.face,
              glyphs: Int32List(1),
              advances: Float64List(1),
              offsets: Float64List(2),
              clusters: Int32List(1)..[0] = item.start,
            )
          : layout.shaper.shape(
              text,
              item.start,
              item.end,
              item.face,
              rightToLeft: item.level.isOdd,
              script: item.script,
              language: item.style.language,
            );
      glyphTotal += item.shaped!.length;
    }
    entries = _Entries(glyphTotal);
    for (var k = 0; k < items.length; k++) {
      appendEntries(entries, k);
    }
  }

  final TextLayout layout;
  final int start, end, separator;
  final BidiParagraph bidi;
  final List<_Item> items = [];
  late final Uint8List breakKind;
  late final _Entries entries;
  late final (TextRunStyle, FontFace?)? emptyStyle;
  final Map<_Item, _Item?> _hyphens = {};
  final Map<_Item, _Item?> _ellipses = {};

  int get level => bidi.level;

  /// Appends the entries of item [k] to [out] in logical order, so a
  /// right-to-left run is read from its last glyph back.
  void appendEntries(_Entries out, int k) {
    final item = items[k];
    final text = layout.text;
    final shaped = item.shaped!;
    final placeholder = item.placeholder;
    if (placeholder != null) {
      out.add(
        item: k,
        glyph: 0,
        cluster: item.start,
        advance: placeholder.width,
        space: false,
        clusterStart: true,
        breakKind: item.start > start ? breakKind[item.start - start] : 0,
      );
      return;
    }
    final scale = item.style.size / item.face.unitsPerEm;
    final n = shaped.length;
    final synthetic = item.kind != _Item.textKind;
    var previous = -1;
    for (var i = 0; i < n; i++) {
      final g = item.level.isOdd ? n - 1 - i : i;
      final cluster = shaped.clusters[g];
      final unit = synthetic ? 0 : text.codeUnitAt(cluster);
      final firstOfCluster = cluster != previous;
      previous = cluster;
      final kind = !synthetic && firstOfCluster && cluster > start
          ? breakKind[cluster - start]
          : _noBreak;
      final space = TextLayout._isSpace(unit);
      out.add(
        item: k,
        glyph: g,
        cluster: cluster,
        advance:
            shaped.advances[g] * scale +
            item.style.letterSpacing +
            (space ? item.style.wordSpacing : 0),
        space: space || TextLayout._isLineEnd(unit),
        clusterStart: firstOfCluster,
        breakKind: kind,
      );
    }
  }

  // Marks the boundaries the styles' dictionaries find between words.
  // Neighboring spans with the same dictionaries are split as one, so a
  // boundary can fall where only the style changes.
  void _breakWords() {
    final text = layout.text;
    final spans = layout._spans;
    for (var from = start; from < end;) {
      var span = layout._spanAt(from);
      final dictionaries = spans[span].style.wordDictionaries;
      while (layout._spanEnd(span) < end &&
          _sameDictionaries(
            spans[span + 1].style.wordDictionaries,
            dictionaries,
          )) {
        span++;
      }
      final to = math.min(layout._spanEnd(span), end);
      for (final at in dictionaryBreaks(text, from, to, dictionaries)) {
        if (breakKind[at - start] != _noBreak) continue;
        breakKind[at - start] = _canBreak;
      }
      from = to;
    }
  }

  static bool _sameDictionaries(
    List<WordDictionary> a,
    List<WordDictionary> b,
  ) {
    if (identical(a, b)) return true;
    if (a.length != b.length) return false;
    for (var i = 0; i < a.length; i++) {
      if (!identical(a[i], b[i])) return false;
    }
    return true;
  }

  // Marks the hyphenation points of the words in [item].
  void _hyphenate(_Item item, Hyphenator hyphenator) {
    final text = layout.text;
    var wordStart = item.start;
    for (final boundary in wordBoundaries(text, item.start, item.end)) {
      if (boundary <= wordStart) continue;
      final word = text.substring(wordStart, boundary);
      for (final point in hyphenator.hyphenate(word)) {
        final at = wordStart + point - start;
        if (breakKind[at] == _noBreak) breakKind[at] = _hyphenBreak;
      }
      wordStart = boundary;
    }
  }

  // Splits the paragraph into items of one span, bidi level, script and
  // face. A grapheme cluster takes one face that has every character of it;
  // a cluster of common characters (spaces, punctuation) stays in the face
  // before it when that face has them, so fallback does not split runs at
  // every space. A placeholder is an item of its own.
  void _itemize(List<FontFace?> primaries, Set<int> missing) {
    final text = layout.text;
    final fonts = layout.fonts;
    final spans = layout._spans;
    final scripts = _scriptRuns();
    _Item? current;
    final codePoints = <int>[];
    void place(int from, int to, int span) {
      final primary = primaries[span];
      if (primary == null) return;
      final level = bidi.levels[from - start];
      final placeholder = spans[span].placeholder;
      if (placeholder != null) {
        current = null;
        items.add(
          _Item(
            spans[span].style,
            span,
            primary,
            primary,
            level,
            null,
            from,
            placeholder: placeholder,
          )..end = to,
        );
        return;
      }
      codePoints.clear();
      var common = true;
      for (var i = from; i < to;) {
        final cp = layout._codePointAt(i, to);
        codePoints.add(cp);
        final script = UnicodeProperties.script(cp);
        if (script != UnicodeScript.common &&
            script != UnicodeScript.inherited) {
          common = false;
        }
        i += cp > 0xffff ? 2 : 1;
      }
      final script = scripts[from - start];
      final emoji = TextLayout._emojiPresentation(codePoints);
      // Emoji never stay in the face before them, and nothing else stays in
      // an emoji face.
      final sticky =
          current != null &&
          current!.span == span &&
          current!.level == level &&
          !emoji &&
          !current!.face.hasColorGlyphs &&
          (identical(current!.face, primary) || common);
      var face = sticky && TextLayout._covers(current!.face, codePoints)
          ? current!.face
          : fonts.faceForAll(codePoints, primary, emoji: emoji);
      // A fallback face takes the span's variations too.
      if (!identical(face, primary) &&
          !(current?.span == span && identical(face, current!.face))) {
        face = _instanced(face, spans[span].style);
      }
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
        current = _Item(
          spans[span].style,
          span,
          face,
          primary,
          level,
          script,
          from,
        );
        items.add(current!);
      }
      current!.end = to;
    }

    for (var clusterStart = start; clusterStart < end;) {
      final boundary = math.min(nextGraphemeBoundary(text, clusterStart), end);
      // A style change inside a cluster splits it.
      for (var from = clusterStart; from < boundary;) {
        final span = layout._spanAt(from);
        final to = math.min(boundary, layout._spanEnd(span));
        place(from, to, span);
        from = to;
      }
      clusterStart = boundary;
    }
  }

  // Each code unit's script run, resolved through script extensions:
  // common and inherited characters join the run around them, and a run
  // keeps the scripts all of its characters share.
  // TODO(text-script-brackets): resolve paired brackets to the script of
  // their opening bracket, as UAX #24 suggests.
  List<UnicodeScript?> _scriptRuns() {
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
      final cp = layout._codePointAt(i, end);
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

  /// Greedy line ranges over [entries]. Stops after [limit] lines, or after
  /// the first line that wraps when [stopAtWrap], and says whether the
  /// paragraph continues past the last range.
  (List<_Break>, bool) breakLines({int? limit, bool stopAtWrap = false}) {
    final n = entries.length;
    final hardEnd = separator != 0;
    if (n == 0) return ([_Break(0, 0, hard: hardEnd)], false);
    final maxWidth = layout.maxWidth;
    final out = <_Break>[];
    var lineStart = 0;
    var x = 0.0;
    var lastBreak = -1;
    var lastHyphen = false;
    bool full() => limit != null && out.length >= limit;
    for (var e = 0; e < n; e++) {
      final kind = entries.breakKind[e];
      if (kind == _mustBreak && e > lineStart) {
        out.add(_Break(lineStart, e, hard: true));
        lineStart = e;
        lastBreak = -1;
        x = 0;
        if (full()) return (out, true);
      }
      if (e > lineStart && kind == _canBreak) {
        lastBreak = e;
        lastHyphen = false;
      } else if (e > lineStart && kind == _hyphenBreak) {
        final hyphen = hyphenFor(items[entries.item[e - 1]]);
        if (x + (hyphen?.$2 ?? 0) <= maxWidth) {
          lastBreak = e;
          lastHyphen = hyphen != null;
        }
      }
      final advance = entries.advance[e];
      if (!entries.isSpace(e) && e > lineStart && x + advance > maxWidth) {
        if (lastBreak > lineStart) {
          out.add(_Break(lineStart, lastBreak, hyphen: lastHyphen));
          lineStart = lastBreak;
        } else {
          // A word wider than the line breaks at the last cluster start.
          var at = e;
          while (at > lineStart && !entries.isClusterStart(at)) {
            at--;
          }
          if (at == lineStart) at = e;
          out.add(_Break(lineStart, at));
          lineStart = at;
        }
        if (stopAtWrap || full()) return (out, true);
        lastBreak = -1;
        x = 0;
        for (var k = lineStart; k < e; k++) {
          x += entries.advance[k];
        }
      }
      x += advance;
    }
    out.add(_Break(lineStart, n, hard: hardEnd));
    return (out, false);
  }

  int textAt(int e) => e < entries.length ? entries.cluster[e] : end;

  /// The line of [b], its ends shaped again where the break falls between
  /// glyphs that shaped together, and a hyphen added at a hyphen break.
  _Line line(_Break b) {
    final lineEntries = _Entries.copyOf(entries, b.from, b.to);
    final textStart = b.from < entries.length ? entries.cluster[b.from] : start;
    final textEnd = b.to < entries.length
        ? entries.cluster[b.to]
        : end + separator;
    final contentEnd = math.min(textEnd, end);
    var edges = lineEntries;
    if (b.from > 0 && b.from < entries.length && _unsafe(entries, b.from)) {
      edges = _reshapeHead(edges, textStart, contentEnd);
    }
    if (b.to < entries.length && b.to > b.from && _unsafe(entries, b.to)) {
      edges = _reshapeTail(edges, textStart, contentEnd);
    }
    if (b.hyphen) edges = _addHyphen(edges);
    return _Line(
      this,
      edges,
      textStart: textStart,
      textEnd: textEnd,
      contentEnd: contentEnd,
      hard: b.hard,
    );
  }

  /// The line from [b]'s start to the paragraph's end, cut at the last
  /// grapheme boundary where it and the ellipsis fit.
  _Line ellipsized(_Break b) {
    final maxWidth = layout.maxWidth;
    final textStart = b.from < entries.length ? entries.cluster[b.from] : start;
    // The rest of the paragraph, up to a forced break inside it.
    var stop = b.from + 1;
    while (stop < entries.length && entries.breakKind[stop] != _mustBreak) {
      stop++;
    }
    stop = math.min(stop, entries.length);
    final restEnd = stop < entries.length ? entries.cluster[stop] : end;
    var all = _Entries.copyOf(entries, b.from, stop);
    if (b.from > 0 && b.from < entries.length && _unsafe(entries, b.from)) {
      all = _reshapeHead(all, textStart, restEnd);
    }
    final n = all.length;
    final prefix = Float64List(n + 1);
    for (var e = 0; e < n; e++) {
      prefix[e + 1] = prefix[e] + all.advance[e];
    }
    // Candidate cuts from the end, each with its trailing spaces dropped.
    var kept = all;
    var keep = 0;
    _Item? source;
    for (var c = n; c >= 0; c--) {
      if (c < n && !all.isClusterStart(c)) continue;
      var k = c;
      while (k > 0 && all.isSpace(k - 1)) {
        k--;
      }
      final item = k > 0 ? items[all.item[k - 1]] : null;
      final mark = ellipsisFor(item ?? (n > 0 ? items[all.item[0]] : null));
      final room = maxWidth - (mark?.$2 ?? 0);
      if (prefix[k] > room && k > 0) continue;
      var candidate = _Entries.copyOf(all, 0, k);
      if (k > 0 && k < n && _unsafe(all, k)) {
        candidate = _reshapeTail(candidate, textStart, all.cluster[k]);
        if (candidate.width() > room) continue;
      }
      kept = candidate;
      keep = k;
      source = mark?.$1;
      break;
    }
    final cut = keep < n ? all.cluster[keep] : restEnd;
    if (source != null) {
      final synthetic = _synthetic(source, _Item.ellipsisKind, cut, level);
      final k = items.length;
      items.add(synthetic);
      appendEntries(kept, k);
    }
    return _Line(
      this,
      kept,
      textStart: textStart,
      textEnd: cut,
      contentEnd: cut,
      hard: false,
      ellipsis: true,
    );
  }

  bool _unsafe(_Entries list, int e) =>
      items[list.item[e]].shaped!.unsafeToBreak(list.glyph[e]);

  // Shapes the piece of the first entry's item that starts the line again,
  // with the line as its only context.
  _Entries _reshapeHead(_Entries list, int lineStart, int lineEnd) {
    final k = list.item[0];
    var count = 0;
    while (count < list.length && list.item[count] == k) {
      count++;
    }
    final item = items[k];
    final pieceEnd = math.min(item.end, lineEnd);
    return _replace(
      list,
      0,
      count,
      item,
      lineStart,
      pieceEnd,
      lineStart,
      lineEnd,
    );
  }

  // Shapes the piece of the last entry's item that ends the line again.
  _Entries _reshapeTail(_Entries list, int lineStart, int lineEnd) {
    final k = list.item[list.length - 1];
    var first = list.length;
    while (first > 0 && list.item[first - 1] == k) {
      first--;
    }
    final item = items[k];
    final pieceStart = math.max(item.start, lineStart);
    return _replace(
      list,
      first,
      list.length,
      item,
      pieceStart,
      lineEnd,
      lineStart,
      lineEnd,
    );
  }

  _Entries _replace(
    _Entries list,
    int from,
    int to,
    _Item item,
    int pieceStart,
    int pieceEnd,
    int contextStart,
    int contextEnd,
  ) {
    if (pieceEnd <= pieceStart || item.kind != _Item.textKind) return list;
    final context = layout.text.substring(contextStart, contextEnd);
    final shaped = layout.shaper.shape(
      context,
      pieceStart - contextStart,
      pieceEnd - contextStart,
      item.face,
      rightToLeft: item.level.isOdd,
      script: item.script,
      language: item.style.language,
    );
    final n = shaped.length;
    final clusters = Int32List(n);
    final unsafe = Uint8List(n);
    for (var g = 0; g < n; g++) {
      clusters[g] = shaped.clusters[g] + contextStart;
      if (shaped.unsafeToBreak(g)) unsafe[g] = 1;
    }
    final piece =
        _Item(
            item.style,
            item.span,
            item.face,
            item.primary,
            item.level,
            item.script,
            pieceStart,
          )
          ..end = pieceEnd
          ..shaped = ShapedRun(
            face: item.face,
            glyphs: shaped.glyphs,
            advances: shaped.advances,
            offsets: shaped.offsets,
            clusters: clusters,
            unsafeToBreak: unsafe,
          );
    final k = items.length;
    items.add(piece);
    final out = _Entries(list.length - (to - from) + n);
    out.addRange(list, 0, from);
    appendEntries(out, k);
    out.addRange(list, to, list.length);
    return out;
  }

  // Puts a hyphen at the end of [list]: in place of a soft hyphen, or after
  // the last cluster at a hyphenation point.
  _Entries _addHyphen(_Entries list) {
    if (list.length == 0) return list;
    final last = list.length - 1;
    final item = items[list.item[last]];
    final hyphen = hyphenFor(item);
    if (hyphen == null) return list;
    final cluster = list.cluster[last];
    final soft = layout.text.codeUnitAt(cluster) == 0xad;
    final synthetic = _synthetic(
      hyphen.$1,
      _Item.hyphenKind,
      cluster,
      item.level,
    );
    final k = items.length;
    items.add(synthetic);
    final out = _Entries(list.length + synthetic.shaped!.length);
    out.addRange(list, 0, soft ? last : list.length);
    appendEntries(out, k);
    return out;
  }

  /// The hyphen item for text set like [item], and its width.
  (_Item, double)? hyphenFor(_Item item) => _measure(
    _hyphens.putIfAbsent(item, () {
      final face = item.face;
      final dash = face.glyphOf(0x2010) != 0 ? '\u2010' : '-';
      return _shapeString(dash, item, item.level);
    }),
  );

  /// The ellipsis item for text set like [item], and its width.
  (_Item, double)? ellipsisFor(_Item? item) {
    if (item == null) {
      final empty = emptyStyle;
      if (empty == null || empty.$2 == null) return null;
      item = _Item(empty.$1, 0, empty.$2!, empty.$2!, level, null, start);
    }
    final source = item;
    return _measure(
      _ellipses.putIfAbsent(
        source,
        () => _shapeString(layout.ellipsis!, source, level),
      ),
    );
  }

  (_Item, double)? _measure(_Item? item) {
    if (item == null) return null;
    final shaped = item.shaped!;
    final scale = item.style.size / item.face.unitsPerEm;
    var w = 0.0;
    for (var g = 0; g < shaped.length; g++) {
      w += shaped.advances[g] * scale + item.style.letterSpacing;
    }
    return (item, w);
  }

  // [s] shaped alone in [source]'s face, or a fallback face that has it.
  _Item? _shapeString(String s, _Item source, int level) {
    final codePoints = s.runes.toList();
    var face = TextLayout._covers(source.face, codePoints)
        ? source.face
        : layout.fonts.faceForAll(codePoints, source.primary);
    if (!identical(face, source.face) && !identical(face, source.primary)) {
      face = _instanced(face, source.style);
    }
    final shaped = layout.shaper.shape(
      s,
      0,
      s.length,
      face,
      rightToLeft: level.isOdd,
      language: source.style.language,
    );
    return _Item(
      source.style,
      source.span,
      face,
      source.primary,
      level,
      null,
      0,
    )..shaped = shaped;
  }

  // A copy of shaped string [template] standing at text offset [cluster].
  _Item _synthetic(_Item template, int kind, int cluster, int level) {
    final shaped = template.shaped!;
    final clusters = Int32List(shaped.length)
      ..fillRange(0, shaped.length, cluster);
    return _Item(
        template.style,
        template.span,
        template.face,
        template.primary,
        level,
        null,
        cluster,
        kind: kind,
      )
      ..end = cluster
      ..shaped = ShapedRun(
        face: shaped.face,
        glyphs: shaped.glyphs,
        advances: shaped.advances,
        offsets: shaped.offsets,
        clusters: clusters,
      );
  }
}

// Variable instances by their base face, keyed by axis values, so runs in
// one style share a face, as do the glyph caches keyed by face.
final _instances = Expando<Map<String, FontFace>>('TextLayout instances');
final _bases = Expando<FontFace>('TextLayout instance base');

// [face] instanced at [style]'s variations and optical size, or its default
// face when every axis stays at its default.
// TODO(text-variation-instances): instances live as long as their base face;
// evict unused ones once the glyph caches can forget a face.
// TODO(text-weight-axis): set wght, wdth and slnt from the style's weight and
// slant when the family has no face nearer them, as CSS font matching does.
FontFace _instanced(FontFace face, TextRunStyle style) {
  final base = _bases[face] ?? face;
  final axes = base.axes;
  if (axes.isEmpty) return base;
  final variations = style.variations;
  final optical =
      style.opticalSizing &&
      style.size.isFinite &&
      !variations.containsKey('opsz');
  final coordinates = <String, double>{};
  final key = StringBuffer();
  for (final axis in axes) {
    var value = variations[axis.tag];
    if (value == null && optical && axis.tag == 'opsz') {
      value = (style.size.clamp(axis.minValue, axis.maxValue) * 4).round() / 4;
    }
    if (value == null) continue;
    if (value.isNaN) {
      throw ArgumentError.value(value, 'variations', 'NaN for ${axis.tag}');
    }
    coordinates[axis.tag] = value;
    final clamped = value.clamp(axis.minValue, axis.maxValue);
    if (clamped != axis.defaultValue) key.write('${axis.tag}=$clamped ');
  }
  if (key.isEmpty) return base;
  return (_instances[base] ??= {}).putIfAbsent(key.toString(), () {
    final instance = base.instance(coordinates);
    _bases[instance] = base;
    return instance;
  });
}

final class _Break {
  const _Break(this.from, this.to, {this.hard = false, this.hyphen = false});

  /// The entry range.
  final int from, to;

  /// Whether the line ends at a forced break or a paragraph separator.
  final bool hard;

  /// Whether the line ends with a hyphen.
  final bool hyphen;
}

final class _Item {
  _Item(
    this.style,
    this.span,
    this.face,
    this.primary,
    this.level,
    this.script,
    this.start, {
    this.placeholder,
    this.kind = textKind,
  }) : end = start;

  static const int textKind = 0, hyphenKind = 1, ellipsisKind = 2;

  final TextRunStyle style;
  final int span;
  final FontFace face;

  /// The span's own face, which the line box takes its metrics from.
  final FontFace primary;

  /// The bidi level, odd for right to left.
  final int level;

  /// The script run, or null when only common characters were seen.
  final UnicodeScript? script;
  final int start;
  int end;
  ShapedRun? shaped;
  final TextPlaceholder? placeholder;
  final int kind;
}

/// Glyph entries in logical order, each with the item and glyph it comes
/// from, its cluster's start in the text, its advance and its flags.
final class _Entries {
  _Entries(int capacity)
    : item = Int32List(capacity),
      glyph = Int32List(capacity),
      cluster = Int32List(capacity),
      advance = Float64List(capacity),
      flags = Uint8List(capacity),
      breakKind = Uint8List(capacity);

  factory _Entries.copyOf(_Entries source, int from, int to) =>
      _Entries(to - from)..addRange(source, from, to);

  Int32List item;
  Int32List glyph;
  Int32List cluster;
  Float64List advance;
  Uint8List flags;
  Uint8List breakKind;

  int length = 0;

  static const int _space = 1, _clusterStart = 2;

  bool isSpace(int e) => flags[e] & _space != 0;
  bool isClusterStart(int e) => flags[e] & _clusterStart != 0;

  double width() {
    var w = 0.0;
    for (var e = 0; e < length; e++) {
      w += advance[e];
    }
    return w;
  }

  void _grow(int need) {
    if (need <= item.length) return;
    final capacity = math.max(need, item.length * 2);
    item = Int32List(capacity)..setRange(0, length, item);
    glyph = Int32List(capacity)..setRange(0, length, glyph);
    cluster = Int32List(capacity)..setRange(0, length, cluster);
    advance = Float64List(capacity)..setRange(0, length, advance);
    flags = Uint8List(capacity)..setRange(0, length, flags);
    breakKind = Uint8List(capacity)..setRange(0, length, breakKind);
  }

  void add({
    required int item,
    required int glyph,
    required int cluster,
    required double advance,
    required bool space,
    required bool clusterStart,
    required int breakKind,
  }) {
    _grow(length + 1);
    final at = length++;
    this.item[at] = item;
    this.glyph[at] = glyph;
    this.cluster[at] = cluster;
    this.advance[at] = advance;
    flags[at] = (space ? _space : 0) | (clusterStart ? _clusterStart : 0);
    this.breakKind[at] = breakKind;
  }

  void addRange(_Entries source, int from, int to) {
    final n = to - from;
    if (n <= 0) return;
    _grow(length + n);
    item.setRange(length, length + n, source.item, from);
    glyph.setRange(length, length + n, source.glyph, from);
    cluster.setRange(length, length + n, source.cluster, from);
    advance.setRange(length, length + n, source.advance, from);
    flags.setRange(length, length + n, source.flags, from);
    breakKind.setRange(length, length + n, source.breakKind, from);
    length += n;
  }
}

final class _Line {
  _Line(
    this.paragraph,
    this.entries, {
    required this.textStart,
    required this.textEnd,
    required this.contentEnd,
    required this.hard,
    this.ellipsis = false,
  });

  final _Paragraph paragraph;

  /// The line's own entries in logical order, its reshaped ends, hyphen and
  /// ellipsis included.
  final _Entries entries;

  /// The text range, the line break included, and its end without it.
  final int textStart, textEnd, contentEnd;
  final bool hard;
  final bool ellipsis;

  List<_Item> get items => paragraph.items;

  /// The width of the spaces at the line's logical end.
  double get trailingWidth {
    var w = 0.0;
    for (var e = entries.length; e > 0 && entries.isSpace(e - 1); e--) {
      w += entries.advance[e - 1];
    }
    return w;
  }

  /// The width without trailing spaces.
  double get width {
    var end = entries.length;
    while (end > 0 && entries.isSpace(end - 1)) {
      end--;
    }
    var w = 0.0;
    for (var e = 0; e < end; e++) {
      w += entries.advance[e];
    }
    return w;
  }

  /// Widens the line to [target] at its justification opportunities and
  /// returns its width. Opportunities fall after each space and on either side of a Chinese
  /// or Japanese character, never after the last cluster before trailing
  /// spaces.
  double justify(double target) {
    final natural = width;
    if (!(target > natural)) return natural;
    var end = entries.length;
    while (end > 0 && entries.isSpace(end - 1)) {
      end--;
    }
    final text = paragraph.layout.text;
    int unitAt(int e) {
      final item = items[entries.item[e]];
      return item.kind == _Item.textKind && item.placeholder == null
          ? text.codeUnitAt(entries.cluster[e])
          : 0;
    }

    // The last entry of each cluster with an opportunity after it. A
    // space's opportunity widens the space itself, in either direction.
    final at = <int>[];
    var e = 0;
    while (e < end) {
      var last = e;
      while (last + 1 < end && !entries.isClusterStart(last + 1)) {
        last++;
      }
      if (last + 1 >= end) break;
      final unit = unitAt(e);
      if (unit == 0x20 ||
          unit == 0xa0 ||
          _isWide(unit) ||
          _isWide(unitAt(last + 1))) {
        at.add(last);
      }
      e = last + 1;
    }
    if (at.isEmpty) return natural;
    final extra = (target - natural) / at.length;
    for (final e in at) {
      entries.advance[e] += extra;
    }
    return target;
  }

  // Han, kana, Bopomofo, Hangul syllables and CJK punctuation, justified
  // between characters rather than only at spaces.
  static bool _isWide(int unit) =>
      (unit >= 0x2e80 && unit <= 0x9fff) ||
      (unit >= 0xac00 && unit <= 0xd7af) ||
      (unit >= 0xf900 && unit <= 0xfaff) ||
      (unit >= 0xff00 && unit <= 0xffef);

  /// The line's entries in visual order, from the bidi runs of its text.
  /// Entries are in logical order, sorted by cluster; an ellipsis goes at
  /// the line's end in the paragraph's direction.
  List<int> visualOrder() {
    final order = <int>[];
    final n = entries.length;
    if (n == 0) return order;
    final bidi = paragraph.bidi;
    final paragraphStart = paragraph.start;
    final lineEnd = math.min(textEnd, paragraph.end);
    // The first entry at or after [index].
    int lowerBound(int index) {
      var lo = 0, hi = n;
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

    final content = ellipsis ? lowerBound(contentEnd) : n;
    if (ellipsis && paragraph.level.isOdd) {
      for (var e = n - 1; e >= content; e--) {
        order.add(e);
      }
    }
    if (lineEnd > textStart) {
      final lineStart = textStart - paragraphStart;
      final runs = bidi.lineRuns(lineStart, lineEnd - paragraphStart);
      // Characters X9 removed (soft hyphens, joiners) fall between runs;
      // each rides with the run before it, as UAX #9 section 5.2 retains
      // them, so their glyphs keep a place.
      final starts = [for (final run in runs) run.start]..sort();
      for (final run in runs) {
        final k = starts.indexOf(run.start);
        final from = k == 0 ? lineStart : run.start;
        final to = k + 1 < starts.length
            ? starts[k + 1]
            : lineEnd - paragraphStart;
        final a = lowerBound(paragraphStart + from);
        final b = math.min(lowerBound(paragraphStart + to), content);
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
    }
    if (ellipsis && paragraph.level.isEven) {
      for (var e = content; e < n; e++) {
        order.add(e);
      }
    }
    return order;
  }

  double _textAscent = 0, _textDescent = 0;

  /// Ascent, descent, line height and the baseline's distance below the
  /// line's top, from the fonts of the line's spans (and their fallbacks
  /// when [fallback]), the paragraph's style for an empty line, and its
  /// placeholders.
  (double, double, double, double) metrics(bool fallback) {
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
    var placeholders = false;
    for (var e = 0; e < entries.length; e++) {
      if (!seen.add(entries.item[e])) continue;
      final item = items[entries.item[e]];
      take(item.style, item.primary);
      if (fallback && !identical(item.face, item.primary)) {
        take(item.style, item.face);
      }
      if (item.placeholder != null) placeholders = true;
    }
    if (seen.isEmpty) {
      final empty = paragraph.emptyStyle;
      if (empty != null && empty.$2 != null) take(empty.$1, empty.$2!);
    }
    _textAscent = ascent;
    _textDescent = descent;
    final natural = ascent + descent;
    final height = fixedHeight ?? natural + gap;
    var above = (height - natural) / 2 + ascent;
    var below = height - above;
    var lineAscent = ascent, lineDescent = descent;
    if (placeholders) {
      for (final k in seen) {
        final placeholder = items[k].placeholder;
        if (placeholder == null) continue;
        final (pa, pd) = placeholderExtent(placeholder);
        above = math.max(above, pa);
        below = math.max(below, pd);
        lineAscent = math.max(lineAscent, pa);
        lineDescent = math.max(lineDescent, pd);
      }
    }
    return (lineAscent, lineDescent, above + below, above);
  }

  /// How far [p] reaches above and below the baseline, against the line's
  /// font ascent and descent from [metrics].
  (double, double) placeholderExtent(TextPlaceholder p) {
    final h = p.height;
    final above = switch (p.alignment) {
      TextPlaceholderAlignment.baseline => p.baselineOffset ?? h,
      TextPlaceholderAlignment.aboveBaseline => h,
      TextPlaceholderAlignment.belowBaseline => 0.0,
      TextPlaceholderAlignment.top => _textAscent,
      TextPlaceholderAlignment.bottom => h - _textDescent,
      TextPlaceholderAlignment.middle =>
        (_textAscent - _textDescent) / 2 + h / 2,
    };
    return (above, h - above);
  }
}
