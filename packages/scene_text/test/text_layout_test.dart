@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

void main() {
  final fonts = FontCollection()
    ..add(File('test/fonts/scene_text_test.ttf').readAsBytesSync());
  // 10 units per em, so a glyph advance of 600 font units is 6.
  const style = TextRunStyle(family: 'Scene Test', size: 10);

  List<String> lineTexts(TextLayout layout) => [
    for (final line in layout.lines)
      layout.text.substring(line.start, line.end),
  ];

  test('lays out one line with kerning and the font metrics', () {
    final layout = TextLayout(fonts, [const StyledText('AVAT', style)]);
    expect(layout.lines, hasLength(1));
    final line = layout.lines.single;
    // A V kerned -80, V A -70, A T unkerned.
    expect(line.width, closeTo(5.2 + 5.3 + 6 + 6, 1e-9));
    expect(line.ascent, closeTo(8, 1e-9));
    expect(line.descent, closeTo(2, 1e-9));
    expect(line.height, closeTo(11, 1e-9));
    expect(line.baseline, closeTo(0.5 + 8, 1e-9));
    final run = layout.runs.single;
    expect(run.glyphs, [2, 3, 2, 4]);
    expect(run.positions[2], closeTo(5.2, 1e-9));
    expect(run.positions[1], closeTo(8.5, 1e-9));
    expect(layout.glyphCount, 4);
  });

  test('breaks after spaces, hanging trailing spaces', () {
    final layout = TextLayout(fonts, [
      const StyledText('AA VV TT', style),
    ], maxWidth: 13);
    expect(lineTexts(layout), ['AA ', 'VV ', 'TT']);
    expect(layout.lines[0].width, closeTo(12, 1e-9));
    expect(layout.lines[1].top, closeTo(11, 1e-9));
    expect(layout.height, closeTo(33, 1e-9));
  });

  test('breaks inside a word wider than the line', () {
    final layout = TextLayout(fonts, [
      const StyledText('TTTTT', style),
    ], maxWidth: 13);
    expect(lineTexts(layout), ['TT', 'TT', 'T']);
  });

  test('keeps empty paragraphs as lines', () {
    final layout = TextLayout(fonts, [const StyledText('A\n\nV', style)]);
    expect(lineTexts(layout), ['A\n', '\n', 'V']);
    expect(layout.lines[1].height, closeTo(11, 1e-9));
    expect(layout.runs.map((r) => r.line), [0, 2]);
  });

  test('aligns lines in the layout width', () {
    final center = TextLayout(fonts, [
      const StyledText('A\nAA', style),
    ], align: LineAlignment.center);
    expect(center.lines[0].left, closeTo(3, 1e-9));
    expect(center.lines[1].left, 0);
    final end = TextLayout(
      fonts,
      [const StyledText('A', style)],
      maxWidth: 20,
      align: LineAlignment.end,
    );
    expect(end.lines.single.left, closeTo(14, 1e-9));
  });

  test('applies spans, spacing and reports missing code points', () {
    final layout = TextLayout(fonts, [
      const StyledText('A', style),
      StyledText('A B', style.copyWith(size: 20, letterSpacing: 1)),
    ]);
    expect(layout.runs, hasLength(2));
    expect(layout.runs[1].scale, closeTo(0.02, 1e-12));
    expect(layout.runs[1].positions[0], closeTo(6, 1e-9));
    expect(layout.runs[1].positions[2], closeTo(6 + 12 + 1, 1e-9));
    expect(layout.missingCodePoints, {0x42});
    expect(layout.lines.single.ascent, closeTo(16, 1e-9));
  });

  test('places outlines in layout units, y down', () {
    final layout = TextLayout(fonts, [const StyledText('VA', style)]);
    final outlines = layout.outlines().toList();
    expect(outlines, hasLength(2));
    final a = outlines[1].controlBounds;
    // A starts after V's kerned advance of 5.3, its apex 7 above the baseline.
    expect(a.left, closeTo(5.3, 1e-9));
    expect(a.bottom, closeTo(8.5 - 7, 1e-9));
    expect(a.top, closeTo(8.5, 1e-9));
  });

  test('gives runs their pen extent and baseline', () {
    final layout = TextLayout(fonts, [
      const StyledText('AV', style),
      StyledText('A', style.copyWith(underline: true)),
    ]);
    final first = layout.runs[0], second = layout.runs[1];
    expect(first.left, 0);
    // A kerned against V, but V keeps its full advance, since kerning does
    // not cross the style change.
    expect(first.right, closeTo(5.2 + 6, 1e-9));
    expect(second.left, closeTo(first.right, 1e-9));
    expect(second.right, closeTo(first.right + 6, 1e-9));
    expect(second.baseline, closeTo(8.5, 1e-9));
    expect(second.style.underline, isTrue);
  });
}
