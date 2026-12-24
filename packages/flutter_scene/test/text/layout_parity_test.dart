@TestOn('vm')
library;

import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show TextAffinity, TextPosition;
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';
// ignore: implementation_imports
import 'package:scene_text/src/unicode/segmentation.dart';

// Lays the same text out with scene_text and with Flutter's paragraph, from
// one font, and compares lines, grapheme boxes, hit tests and placeholders.
// Each case's differences are listed when it fails.

final _bytes = File(
  '../scene_text/test/fonts/scene_text_layout.ttf',
).readAsBytesSync();
const _family = 'Scene Layout';
const _size = 10.0;

// A variable font with wght and opsz axes. Flutter's test paragraph keeps a
// face's default optical size, so cases give it the opsz scene_text picks.
final _opszBytes = File(
  '../scene_text/test/fonts/scene_text_layout_opsz.ttf',
).readAsBytesSync();
const _opszFamily = 'Scene Layout Opsz';

final class _Case {
  const _Case(
    this.name,
    this.text, {
    this.width = 200,
    this.rtl = false,
    this.align = LineAlignment.start,
    this.maxLines,
    this.ellipsis,
    this.placeholders = const {},
    this.family = _family,
    this.size = _size,
    this.fallback = false,
    this.variations = const {},
    this.flutterVariations = const {},
    this.tolerance = 1e-3,
    this.known = const [],
  });

  final String name, text;
  final double width;
  final bool rtl;
  final LineAlignment align;
  final int? maxLines;
  final String? ellipsis;

  /// Placeholders by the index of the U+FFFC they replace.
  final Map<int, TextPlaceholder> placeholders;

  final String family;
  final double size;

  /// Whether Flutter falls back to the variable font, as scene_text's
  /// collection does.
  final bool fallback;

  /// Axis values both layouts are given.
  final Map<String, double> variations;

  /// Axis values only Flutter is given, standing for what scene_text sets
  /// itself.
  final Map<String, double> flutterVariations;

  /// How far positions may differ, in layout units.
  final double tolerance;

  /// Differences this case is expected to show, as patterns, each a choice
  /// scene_text makes on purpose.
  final List<String> known;
}

// Flutter gives a line break a zero-width box at its line's end, and
// scene_text none.
const _breakBoxes =
    r'^boxes \[\d+, \d+\) \n: flutter \[[\d.]+\.\.[\d.]+\], scene \[\]$';

// Flutter 3.50 splits a ligature evenly, scene_text by its letters' own widths.
const _finBoxes =
    r'^boxes \[(7, 8\) f|8, 9\) i): flutter \[(34\.500\.\.37\.700|37\.700\.\.40\.900)\], ';
const _lamAlefBoxes =
    r'^boxes \[(1, 2\) \u0644|2, 3\) \u0627): flutter \[(192\.400\.\.196\.000|188\.800\.\.192\.400|17\.400\.\.21\.000|13\.800\.\.17\.400)\], ';

const _cases = [
  // Inside a ligature Flutter answers a component's start wherever the
  // point falls; scene_text splits each component at its middle.
  _Case(
    'one line',
    'AVA To find',
    known: [_finBoxes, r'^hit \(3[7-9][\d.]*, 5\.0\): flutter 8, scene 9\^$'],
  ),
  _Case('wrapping', 'the quick brown fox jumps over the lazy dog', width: 60),
  _Case('long word', 'abcdefghijklmnopqrstuvwxyz', width: 37),
  _Case('hard breaks', 'ab\ncd\n\nef', width: 60, known: [_breakBoxes]),
  _Case('hebrew in latin', 'ab אבג cd דהו ef', width: 200),
  _Case('hebrew wrapped', 'ab אבג cd דהו ef גבא', width: 30),
  _Case('rtl paragraph', 'אבג דהו זחט', rtl: true, width: 200),
  _Case('rtl wrapped', 'אבג דהו זחט יכל', rtl: true, width: 30),
  _Case('rtl with latin', 'אבג abc דהו 123 זח', rtl: true),
  _Case('numbers in rtl', 'אב 12 גד 3.5', rtl: true),
  _Case(
    'arabic',
    'بلا مهم بين',
    rtl: true,
    width: 200,
    known: [
      _lamAlefBoxes,
      r'^hit \(1(8[89]|9[01])[\d.]*, 5\.0\): flutter 2\^, scene 3\^$',
    ],
  ),
  _Case(
    'arabic wrapped',
    'بلا مهم بين نمس',
    rtl: true,
    width: 25,
    known: [
      _lamAlefBoxes,
      r'^hit \(1[3-6][\d.]*, 5\.0\): flutter 2\^, scene 3\^$',
    ],
  ),
  _Case('cjk', '一二三中文あい、一二三。', width: 45),
  _Case('marks', 'e\u0301te\u0301 cafe\u0301', width: 200),
  _Case('center', 'ab cd ef gh', width: 30, align: LineAlignment.center),
  _Case('end', 'ab cd ef gh', width: 30, align: LineAlignment.end),
  // On a justified line Flutter answers the line's end for any point past
  // its width, even over the left half of a hanging space.
  _Case(
    'justify',
    'ab cd ef gh ij kl mn',
    width: 40,
    align: LineAlignment.justify,
    known: [r'^hit \(40\.[\d]+, (5|15)\.0\): flutter (9|18)\^, scene (8|17)$'],
  ),
  // Flutter draws U+002D and leaves it out of the line's width; scene_text
  // draws U+2010 when the font has it (3.1 wide here, against 3.3) and
  // counts it, so a hyphenated line aligns by its ink.
  _Case(
    'soft hyphen',
    'soft\u00ADware and hard\u00ADware',
    width: 26,
    known: [
      r'^line [03] width: flutter [\d.]+, scene [\d.]+$',
      r'^boxes \[(4, 5|18, 19)\) \u00AD: flutter \[[\d.]+\.\.[\d.]+\], scene \[[\d.]+\.\.[\d.]+\]$',
      // Flutter's affinity here differs between releases.
      r'^hit \([\d.]+, (5|35)\.0\): flutter (5|19)\^?, scene (4|18)$',
    ],
  ),
  _Case('max lines', 'ab cd ef gh ij', width: 20, maxLines: 2),
  // Flutter leaves the ellipsis out of the line's width and joins its box
  // to the last cluster's; scene_text's ellipsis is a cluster of its own
  // standing for the text it hides.
  _Case(
    'ellipsis',
    'abcd efgh ijkl',
    width: 36,
    maxLines: 1,
    ellipsis: '\u2026',
    known: [
      r'^line 0 width: flutter 26\.(5|4999\d*), scene 35\.5$',
      r'^boxes \[5, 6\) e: flutter \[20\.900\.\.35\.500\], scene \[20\.900\.\.26\.500\]$',
      r'^hit \(3[1-5][\d.]*, 5\.0\): flutter 6\^?, scene 14\^$',
    ],
  ),
  _Case(
    'placeholders',
    'ab\uFFFCcd\uFFFC',
    placeholders: {
      2: TextPlaceholder(20, 30, baselineOffset: 25),
      5: TextPlaceholder(10, 12, alignment: TextPlaceholderAlignment.middle),
    },
  ),
  _Case(
    'optical size, small',
    'ab ba ab',
    family: _opszFamily,
    size: 8,
    width: 15,
    flutterVariations: {'opsz': 8},
  ),
  _Case(
    'optical size, between masters',
    'ab ba ab',
    family: _opszFamily,
    size: 16,
    width: 30,
    flutterVariations: {'opsz': 16},
  ),
  // Flutter's varied advances carry about 1e-5 em of fixed-point error,
  // which adds up past 0.001 at large sizes.
  _Case(
    'optical size, large',
    'ab ba',
    family: _opszFamily,
    size: 40,
    width: 400,
    flutterVariations: {'opsz': 40},
    tolerance: 5e-3,
  ),
  _Case(
    'optical size past the axis',
    'ab ba',
    family: _opszFamily,
    size: 100,
    width: 400,
    flutterVariations: {'opsz': 100},
    tolerance: 5e-3,
  ),
  _Case(
    'optical size with weight',
    'ab ba ab',
    family: _opszFamily,
    size: 8,
    width: 15,
    variations: {'wght': 900},
    flutterVariations: {'opsz': 8},
  ),
  _Case(
    'explicit optical size',
    'ab ba ab',
    family: _opszFamily,
    size: 8,
    width: 15,
    variations: {'opsz': 72},
  ),
  _Case(
    'optical size in a fallback',
    'ab \uE000\uE000b ab',
    size: 8,
    width: 15,
    fallback: true,
    flutterVariations: {'opsz': 8},
  ),
];

ui.Paragraph _flutter(_Case c) {
  final style = ui.TextStyle(
    fontFamily: c.family,
    fontFamilyFallback: c.fallback ? const [_opszFamily] : null,
    fontSize: c.size,
    fontVariations: [
      for (final MapEntry(:key, :value) in {
        ...c.variations,
        ...c.flutterVariations,
      }.entries)
        ui.FontVariation(key, value),
    ],
  );
  final builder = ui.ParagraphBuilder(
    ui.ParagraphStyle(
      textDirection: c.rtl ? ui.TextDirection.rtl : ui.TextDirection.ltr,
      textAlign: switch (c.align) {
        LineAlignment.start => ui.TextAlign.start,
        LineAlignment.center => ui.TextAlign.center,
        LineAlignment.end => ui.TextAlign.end,
        LineAlignment.left => ui.TextAlign.left,
        LineAlignment.right => ui.TextAlign.right,
        LineAlignment.justify => ui.TextAlign.justify,
      },
      maxLines: c.maxLines,
      ellipsis: c.ellipsis,
    ),
  )..pushStyle(style);
  var from = 0;
  for (final MapEntry(key: at, value: p) in c.placeholders.entries) {
    builder.addText(c.text.substring(from, at));
    builder.addPlaceholder(
      p.width,
      p.height,
      switch (p.alignment) {
        TextPlaceholderAlignment.baseline => ui.PlaceholderAlignment.baseline,
        TextPlaceholderAlignment.aboveBaseline =>
          ui.PlaceholderAlignment.aboveBaseline,
        TextPlaceholderAlignment.belowBaseline =>
          ui.PlaceholderAlignment.belowBaseline,
        TextPlaceholderAlignment.top => ui.PlaceholderAlignment.top,
        TextPlaceholderAlignment.bottom => ui.PlaceholderAlignment.bottom,
        TextPlaceholderAlignment.middle => ui.PlaceholderAlignment.middle,
      },
      baseline: ui.TextBaseline.alphabetic,
      baselineOffset: p.baselineOffset ?? p.height,
    );
    from = at + 1;
  }
  builder.addText(c.text.substring(from));
  return builder.build()..layout(ui.ParagraphConstraints(width: c.width));
}

TextLayout _scene(FontCollection fonts, _Case c) {
  final style = TextRunStyle(
    family: c.family,
    size: c.size,
    variations: c.variations,
  );
  final spans = <StyledText>[];
  var from = 0;
  for (final MapEntry(key: at, value: p) in c.placeholders.entries) {
    spans.add(StyledText(c.text.substring(from, at), style));
    spans.add(StyledText.placeholder(p, style));
    from = at + 1;
  }
  spans.add(StyledText(c.text.substring(from), style));
  return TextLayout(
    fonts,
    spans,
    maxWidth: c.width,
    direction: c.rtl ? WritingDirection.rtl : WritingDirection.ltr,
    align: c.align,
    maxLines: c.maxLines,
    ellipsis: c.ellipsis,
  );
}

List<String> _compare(
  FontCollection fonts,
  _Case c, {
  double tolerance = 1e-3,
}) {
  final out = <String>[];
  final flutter = _flutter(c);
  final scene = _scene(fonts, c);
  bool near(double a, double b) => (a - b).abs() <= tolerance;

  final metrics = flutter.computeLineMetrics();
  if (metrics.length != scene.lines.length) {
    out.add('lines: flutter ${metrics.length}, scene ${scene.lines.length}');
  }
  for (var i = 0; i < metrics.length && i < scene.lines.length; i++) {
    final m = metrics[i], l = scene.lines[i];
    if (!near(m.baseline, l.baseline)) {
      out.add('line $i baseline: flutter ${m.baseline}, scene ${l.baseline}');
    }
    if (!near(m.height, l.height)) {
      out.add('line $i height: flutter ${m.height}, scene ${l.height}');
    }
    if (!near(m.left, l.left)) {
      out.add('line $i left: flutter ${m.left}, scene ${l.left}');
    }
    if (!near(m.width, l.width)) {
      out.add('line $i width: flutter ${m.width}, scene ${l.width}');
    }
    final range = flutter.getLineBoundary(TextPosition(offset: l.start));
    if (range.start != l.start) {
      out.add('line $i start: flutter ${range.start}, scene ${l.start}');
    }
  }
  if (flutter.didExceedMaxLines != scene.didExceedMaxLines) {
    out.add(
      'didExceedMaxLines: flutter ${flutter.didExceedMaxLines}, '
      'scene ${scene.didExceedMaxLines}',
    );
  }

  // Each grapheme's boxes.
  final starts = graphemeBoundaries(c.text).toList();
  final visibleEnd = scene.lines.isEmpty ? 0 : scene.lines.last.end;
  for (var g = 0; g + 1 < starts.length; g++) {
    final a = starts[g], b = starts[g + 1];
    if (b > visibleEnd) break;
    if (c.placeholders.containsKey(a)) continue;
    final fb = flutter.getBoxesForRange(a, b);
    final sb = scene.selectionBoxes(a, b);
    final fs = [
      for (final box in fb)
        '${box.left.toStringAsFixed(3)}..${box.right.toStringAsFixed(3)}',
    ];
    final ss = [
      for (final box in sb)
        '${box.left.toStringAsFixed(3)}..${box.right.toStringAsFixed(3)}',
    ];
    var same = fb.length == sb.length;
    for (var k = 0; same && k < fb.length; k++) {
      same = near(fb[k].left, sb[k].left) && near(fb[k].right, sb[k].right);
    }
    if (!same) {
      out.add(
        'boxes [$a, $b) ${c.text.substring(a, b)}: flutter $fs, scene $ss',
      );
    }
  }

  // Placeholders.
  final fp = flutter.getBoxesForPlaceholders();
  if (fp.length != scene.placeholders.length) {
    out.add(
      'placeholders: flutter ${fp.length}, scene ${scene.placeholders.length}',
    );
  } else {
    for (var k = 0; k < fp.length; k++) {
      final f = fp[k], s = scene.placeholders[k];
      if (!near(f.left, s.left) ||
          !near(f.top, s.top) ||
          !near(f.right, s.right) ||
          !near(f.bottom, s.bottom)) {
        out.add(
          'placeholder $k: flutter (${f.left}, ${f.top}, ${f.right}, ${f.bottom}), '
          'scene (${s.left}, ${s.top}, ${s.right}, ${s.bottom})',
        );
      }
    }
  }

  // Hit tests on a grid, away from cluster midpoints where either answer
  // is right, comparing the caret each answer draws.
  for (final line in scene.lines) {
    final y = line.top + line.height / 2;
    // Within the width, since past an RTL line's right edge Flutter answers the
    // offset before the line's start.
    for (var x = 0.01; x < c.width; x += 0.37) {
      final hit = scene.clusterAt(x, y);
      if (hit != null) {
        final mid = (hit.left + hit.right) / 2;
        if ((x - mid).abs() < 0.05) continue;
      }
      final f = flutter.getPositionForOffset(ui.Offset(x, y));
      final s = scene.positionAt(x, y);
      if (f.offset == s.offset) continue;
      // Flutter can answer inside a grapheme (between a letter and its
      // combining mark), which no caret can take.
      if (!starts.contains(f.offset)) continue;
      // Two answers drawing one caret (the two offsets of a stop where the
      // direction changes) agree.
      final fc = scene.caretAt(
        CaretPosition(
          f.offset,
          f.affinity == TextAffinity.upstream
              ? CaretAffinity.upstream
              : CaretAffinity.downstream,
        ),
      );
      final sc = scene.caretAt(s);
      if (fc.line == sc.line && near(fc.x, sc.x)) continue;
      out.add(
        'hit ($x, $y): flutter ${f.offset}${f.affinity == TextAffinity.upstream ? '^' : ''}, '
        'scene ${s.offset}${s.affinity == CaretAffinity.upstream ? '^' : ''}',
      );
      break;
    }
  }
  return out;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final fonts = FontCollection()
    ..add(_bytes)
    ..add(_opszBytes);

  setUpAll(() async {
    await ui.loadFontFromList(_bytes, fontFamily: _family);
    await ui.loadFontFromList(_opszBytes, fontFamily: _opszFamily);
  });

  for (final c in _cases) {
    test(c.name, () {
      final differences = [
        for (final d in _compare(fonts, c, tolerance: c.tolerance))
          if (!c.known.any((k) => RegExp(k).hasMatch(d))) d,
      ];
      expect(differences, isEmpty, reason: differences.join('\n'));
    });
  }
}
