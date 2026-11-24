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

  test('aligns a right-to-left paragraph from the right', () {
    final layout = TextLayout(
      fonts,
      [const StyledText('AV', style)],
      maxWidth: 30,
      direction: WritingDirection.rtl,
    );
    final line = layout.lines.single;
    expect(line.rightToLeft, isTrue);
    expect(line.left + line.width, closeTo(30, 1e-9));
    // Latin inside a right-to-left paragraph still reads left to right.
    expect(layout.runs.single.glyphs, [2, 3]);
    expect(layout.runs.single.rightToLeft, isFalse);
  });

  test('hangs trailing spaces off the left of a right-to-left line', () {
    final layout = TextLayout(
      fonts,
      [const StyledText('AA VV', style)],
      maxWidth: 13,
      direction: WritingDirection.rtl,
    );
    expect(lineTexts(layout), ['AA ', 'VV']);
    final line = layout.lines.first;
    final run = layout.runs.first;
    // The space is visually first, left of the line box, then A A.
    expect(run.clusters, [2, 0, 1]);
    expect(run.left, closeTo(line.left - 2.5, 1e-9));
    expect(run.positions[2], closeTo(line.left, 1e-9));
  });

  test('breaks at line separators and ends paragraphs at CR LF', () {
    expect(lineTexts(TextLayout(fonts, [const StyledText('AA VV', style)])), [
      'AA ',
      'VV',
    ]);
    expect(
      lineTexts(TextLayout(fonts, [const StyledText('AA\r\nVV\rT', style)])),
      ['AA\r\n', 'VV\r', 'T'],
    );
  });

  const hebrew = '/System/Library/Fonts/SFHebrew.ttf';
  test('places a right-to-left run inside a left-to-right line', () {
    final mixed = FontCollection()
      ..add(File('test/fonts/scene_text_test.ttf').readAsBytesSync())
      ..add(File(hebrew).readAsBytesSync());
    final layout = TextLayout(mixed, [const StyledText('AV אב TA', style)]);
    expect(layout.lines.single.rightToLeft, isFalse);
    expect(
      [for (final run in layout.runs) ...run.clusters],
      [
        0, 1, 2, 4, 3, 5, 6, 7, //
      ],
    );
    expect(
      [for (final run in layout.runs) run.rightToLeft],
      [false, true, false, false],
    );
    for (var r = 1; r < layout.runs.length; r++) {
      expect(layout.runs[r].left, closeTo(layout.runs[r - 1].right, 1e-9));
    }
  }, skip: File(hebrew).existsSync() ? false : 'system font is absent');

  const arabic = '/System/Library/Fonts/SFArabic.ttf';
  test('breaks and aligns an Arabic paragraph', () {
    final arabicFonts = FontCollection()..add(File(arabic).readAsBytesSync());
    const text = 'مرحبا بالعالم مرحبا';
    final layout = TextLayout(arabicFonts, [
      const StyledText(text, TextRunStyle(size: 20)),
    ], maxWidth: 120);
    expect(layout.lines.length, greaterThan(1));
    for (final line in layout.lines) {
      expect(line.rightToLeft, isTrue);
      expect(line.left + line.width, closeTo(120, 1e-9));
    }
    expect(lineTexts(layout).join(), text);
    for (final run in layout.runs) {
      expect(run.rightToLeft, isTrue);
      for (var g = 1; g < run.length; g++) {
        expect(run.clusters[g], lessThanOrEqualTo(run.clusters[g - 1]));
      }
    }
  }, skip: File(arabic).existsSync() ? false : 'system font is absent');

  group('emoji', () {
    final withEmoji = FontCollection()
      ..add(File('test/fonts/scene_text_test.ttf').readAsBytesSync())
      ..add(File('test/fonts/scene_text_emoji.ttf').readAsBytesSync());
    // Glyphs of the synthetic color font.
    const smiley = 5, heart = 6, flag = 11, technologist = 12;

    // Each run as its face's family and its glyphs.
    List<String> runsOf(String text) => [
      for (final run in TextLayout(withEmoji, [StyledText(text, style)]).runs)
        '${run.face.familyName} ${run.glyphs.join(',')}',
    ];

    test('draws emoji presentation from the color face', () {
      // The text face has its own smiley, but emoji presentation wins.
      expect(runsOf('A\u{1F600}'), [
        'Scene Test 2',
        'Scene Emoji Test $smiley',
      ]);
    });

    test('keeps text presentation in the text face', () {
      expect(runsOf('A\u{1F600}︎').single, startsWith('Scene Test '));
    });

    test('falls back to the color face only when nothing else has it', () {
      expect(runsOf('❤'), ['Scene Emoji Test $heart']);
      expect(runsOf('❤️').single, startsWith('Scene Emoji Test '));
    });

    test('forms ZWJ sequences and flags as one glyph', () {
      expect(runsOf('\u{1F469}‍\u{1F4BB}'), ['Scene Emoji Test $technologist']);
      expect(runsOf('\u{1F1FA}\u{1F1F8}'), ['Scene Emoji Test $flag']);
    });

    test('returns to the text face after an emoji', () {
      expect(runsOf('A\u{1F600} V'), [
        'Scene Test 2',
        'Scene Emoji Test $smiley',
        'Scene Test 1,3',
      ]);
    });
  });
}
