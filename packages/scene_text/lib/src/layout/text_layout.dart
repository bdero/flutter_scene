import 'dart:math' as math;
import 'dart:typed_data';

import '../font/font_collection.dart';
import '../font/font_face.dart';
import '../font/outline.dart';
import '../shaping/text_shaper.dart';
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
  );
}

/// A string and the style it is set in.
final class StyledText {
  const StyledText(this.text, [this.style = const TextRunStyle()]);

  final String text;
  final TextRunStyle style;
}

/// Where lines sit horizontally in the layout's width.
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

  int get length => glyphs.length;

  /// Layout units per font unit.
  double get scale => style.size / face.unitsPerEm;
}

/// Shapes and breaks styled text into lines of positioned glyph runs.
///
/// Lines break greedily after spaces and at `\n`, and inside a word only
/// when the word alone is wider than [maxWidth]. Text runs left to right.
// TODO(text-layout-unicode): break lines at UAX #14 opportunities, reorder
// runs by UAX #9, and add ellipsis, max lines and placeholders.
final class TextLayout {
  TextLayout(
    this.fonts,
    List<StyledText> spans, {
    this.maxWidth = double.infinity,
    this.align = LineAlignment.start,
    this.shaper = const OpenTypeShaper(),
  }) : _spans = List.unmodifiable(spans) {
    _layout();
  }

  final FontCollection fonts;
  final List<StyledText> _spans;
  final double maxWidth;
  final LineAlignment align;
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

  void _layout() {
    final buffer = StringBuffer();
    final spanStarts = <int>[];
    for (final span in _spans) {
      spanStarts.add(buffer.length);
      buffer.write(span.text);
    }
    text = buffer.toString();
    final missing = <int>{};
    final primaries = <FontFace?>[
      for (final span in _spans)
        fonts.resolve(
          span.style.family,
          weight: span.style.weight,
          italic: span.style.italic,
        ),
    ];
    int spanAt(int i) {
      var lo = 0, hi = spanStarts.length - 1;
      while (lo < hi) {
        final mid = (lo + hi + 1) >> 1;
        if (spanStarts[mid] <= i) {
          lo = mid;
        } else {
          hi = mid - 1;
        }
      }
      return lo;
    }

    final outLines = <TextLine>[];
    final outRuns = <GlyphRun>[];
    final pending = <_Line>[];
    var y = 0.0;
    var glyphBase = 0;
    var paragraphStart = 0;
    while (paragraphStart <= text.length) {
      var paragraphEnd = text.indexOf('\n', paragraphStart);
      final hasBreak = paragraphEnd >= 0;
      if (!hasBreak) paragraphEnd = text.length;
      final lineEnd = hasBreak ? paragraphEnd + 1 : paragraphEnd;

      final items = _itemize(
        paragraphStart,
        paragraphEnd,
        spanAt,
        primaries,
        missing,
      );
      // The span an empty line takes its metrics from.
      final emptySpan = _spans.isEmpty
          ? -1
          : spanAt(math.min(paragraphStart, math.max(0, text.length - 1)));
      final entries = _Entries();
      for (var k = 0; k < items.length; k++) {
        final item = items[k];
        // TODO(text-itemization): shape each bidi, script and language run
        // in its own direction and reorder lines visually; until then every
        // run is left to right.
        final shaped = shaper.shape(text, item.start, item.end, item.face);
        item.shaped = shaped;
        final scale = item.style.size / item.face.unitsPerEm;
        for (var g = 0; g < shaped.length; g++) {
          final cluster = shaped.clusters[g];
          final space = _isSpace(text.codeUnitAt(cluster));
          final firstOfCluster = g == 0 || shaped.clusters[g - 1] != cluster;
          entries.add(
            item: k,
            glyph: g,
            cluster: cluster,
            advance:
                shaped.advances[g] * scale +
                item.style.letterSpacing +
                (space ? item.style.wordSpacing : 0),
            space: space,
            clusterStart: firstOfCluster,
            breakBefore:
                firstOfCluster &&
                !space &&
                cluster > paragraphStart &&
                _isSpace(text.codeUnitAt(cluster - 1)),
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
            textStart: range.$1 < entries.length
                ? entries.cluster[range.$1]
                : paragraphStart,
            textEnd: range.$2 < entries.length
                ? entries.cluster[range.$2]
                : lineEnd,
            emptyStyle: emptySpan < 0
                ? null
                : (_spans[emptySpan].style, primaries[emptySpan]),
          ),
        );
      }
      paragraphStart = paragraphEnd + 1;
      if (!hasBreak) break;
    }

    var widest = 0.0;
    for (final line in pending) {
      widest = math.max(widest, line.width);
    }
    final alignWidth = maxWidth.isFinite ? maxWidth : widest;
    for (final line in pending) {
      final (ascent, descent, lineHeight, leading) = line.metrics();
      final left = switch (align) {
        LineAlignment.start => 0.0,
        LineAlignment.center => (alignWidth - line.width) / 2,
        LineAlignment.end => alignWidth - line.width,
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
        ),
      );
      var x = left;
      var e = line.from;
      while (e < line.to) {
        final item = line.items[line.entries.item[e]];
        final shaped = item.shaped!;
        final scale = item.style.size / item.face.unitsPerEm;
        var runEnd = e;
        while (runEnd < line.to &&
            line.entries.item[runEnd] == line.entries.item[e]) {
          runEnd++;
        }
        final n = runEnd - e;
        final runLeft = x;
        final glyphs = Int32List(n);
        final positions = Float64List(n * 2);
        final clusters = Int32List(n);
        for (var k = 0; k < n; k++) {
          final g = line.entries.glyph[e + k];
          glyphs[k] = shaped.glyphs[g];
          clusters[k] = shaped.clusters[g];
          positions[k * 2] = x + shaped.offsets[g * 2] * scale;
          positions[k * 2 + 1] = baseline - shaped.offsets[g * 2 + 1] * scale;
          x += line.entries.advance[e + k];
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
          ),
        );
        glyphBase += n;
        e = runEnd;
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

  // Splits a paragraph into items of one span and one face each. Spaces and
  // marks stay in the item before them when its face covers them, so a
  // fallback face does not split runs at every space.
  List<_Item> _itemize(
    int start,
    int end,
    int Function(int) spanAt,
    List<FontFace?> primaries,
    Set<int> missing,
  ) {
    final items = <_Item>[];
    _Item? current;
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
      final span = spanAt(i);
      final primary = primaries[span];
      if (primary == null) {
        i += width;
        continue;
      }
      // A space or mark stays in the item before it when that face has it,
      // as does any text while the item is in the span's own face.
      final FontFace face;
      if (current != null &&
          current.span == span &&
          current.face.glyphOf(cp) != 0 &&
          (identical(current.face, primary) || _isSpace(unit) || _isMark(cp))) {
        face = current.face;
      } else {
        face = fonts.faceFor(cp, primary);
      }
      if (face.glyphOf(cp) == 0 && cp >= 0x20) missing.add(cp);
      if (current == null ||
          current.span != span ||
          !identical(current.face, face)) {
        current = _Item(span, _spans[span].style, face, i);
        items.add(current);
      }
      i += width;
      current.end = i;
    }
    return items;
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

  // Marks stay with their base's face.
  static bool _isMark(int cp) =>
      switch (UnicodeProperties.generalCategory(cp)) {
        GeneralCategory.nonspacingMark ||
        GeneralCategory.spacingMark ||
        GeneralCategory.enclosingMark => true,
        _ => false,
      };

  static bool _isSpace(int unit) =>
      unit == 0x20 || unit == 0x09 || unit == 0xa0 || unit == 0x3000;
}

final class _Item {
  _Item(this.span, this.style, this.face, this.start) : end = start;

  final int span;
  final TextRunStyle style;
  final FontFace face;
  final int start;
  int end;
  ShapedRun? shaped;
}

final class _Entries {
  final List<int> item = [];
  final List<int> glyph = [];
  final List<int> cluster = [];
  final List<double> advance = [];
  final List<bool> space = [];
  final List<bool> clusterStart = [];
  final List<bool> breakBefore = [];

  int get length => item.length;

  void add({
    required int item,
    required int glyph,
    required int cluster,
    required double advance,
    required bool space,
    required bool clusterStart,
    required bool breakBefore,
  }) {
    this.item.add(item);
    this.glyph.add(glyph);
    this.cluster.add(cluster);
    this.advance.add(advance);
    this.space.add(space);
    this.clusterStart.add(clusterStart);
    this.breakBefore.add(breakBefore);
  }
}

final class _Line {
  _Line(
    this.items,
    this.entries,
    this.from,
    this.to, {
    required this.textStart,
    required this.textEnd,
    required this.emptyStyle,
  });

  final List<_Item> items;
  final _Entries entries;
  final int from, to;
  final int textStart, textEnd;
  final (TextRunStyle, FontFace?)? emptyStyle;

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
