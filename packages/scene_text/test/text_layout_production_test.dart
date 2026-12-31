@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:scene_text/dictionaries/thai.dart';
import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

// The synthetic layout font, at 10 units per em, so a glyph advance of 400
// font units is 4. Its advances, from tool/make_layout_test_font.py, are a
// 4, b 4.4, c 4.8, d 5.2, e 5.6, f 4, g 4.4 and h 4.8, a space 2.5, an
// ellipsis 9, U+2010 3.1, Hebrew alef 5, bet 6 and gimel 7, and CJK 10.
final _bytes = File('test/fonts/scene_text_layout.ttf').readAsBytesSync();
final _fonts = FontCollection()..add(_bytes);
final _face = FontFace.parse(_bytes);
const _style = TextRunStyle(family: 'Scene Layout', size: 10);

TextLayout _layout(
  String text, {
  double maxWidth = double.infinity,
  int? maxLines,
  String? ellipsis,
  LineAlignment align = LineAlignment.start,
  WritingDirection? direction,
  TextRunStyle style = _style,
}) => TextLayout(
  _fonts,
  [StyledText(text, style)],
  maxWidth: maxWidth,
  maxLines: maxLines,
  ellipsis: ellipsis,
  align: align,
  direction: direction,
);

List<String> _lineTexts(TextLayout layout) => [
  for (final line in layout.lines) layout.text.substring(line.start, line.end),
];

List<String> _glyphNames(TextLayout layout, [int? line]) => [
  for (final run in layout.runs)
    if (line == null || run.line == line)
      for (final g in run.glyphs) _face.glyphName(g) ?? '$g',
];

Matcher _near(double x) => closeTo(x, 1e-9);

void main() {
  group('max lines and ellipsis', () {
    test('drops lines past maxLines', () {
      final layout = _layout('ab cd ef', maxWidth: 12, maxLines: 2);
      expect(_lineTexts(layout), ['ab ', 'cd ']);
      expect(layout.didExceedMaxLines, isTrue);
      expect(
        _layout('ab cd', maxWidth: 12, maxLines: 2).didExceedMaxLines,
        isFalse,
      );
    });

    test('cuts the last line mid-word to fit the ellipsis', () {
      // "abcd e" is 26.5 wide and the ellipsis 9.
      final layout = _layout(
        'abcd efgh ijkl',
        maxWidth: 36,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      expect(layout.lines, hasLength(1));
      final line = layout.lines.single;
      expect(line.ellipsized, isTrue);
      expect(layout.text.substring(line.start, line.end), 'abcd e');
      expect(_glyphNames(layout), [
        'a',
        'b',
        'c',
        'd',
        'space',
        'e',
        'ellipsis',
      ]);
      expect(line.width, _near(35.5));
      expect(layout.runs.last.positions[0], _near(26.5));
    });

    test('drops spaces before the ellipsis', () {
      final layout = _layout(
        'abcd efgh',
        maxWidth: 30,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      expect(_glyphNames(layout), ['a', 'b', 'c', 'd', 'ellipsis']);
      expect(layout.lines.single.width, _near(18.4 + 9));
    });

    test('ends a line cut at a hard break with the ellipsis', () {
      final layout = _layout('ab\ncd', maxLines: 1, ellipsis: '\u2026');
      expect(_glyphNames(layout), ['a', 'b', 'ellipsis']);
      expect(layout.didExceedMaxLines, isTrue);
    });

    test('stops a cut line at a forced break', () {
      // "ef" would fit on the line, but it follows the break.
      final layout = _layout(
        'ab cd\u2028ef gh',
        maxWidth: 50,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      expect(_glyphNames(layout), ['a', 'b', 'space', 'c', 'd', 'ellipsis']);
    });

    test('without maxLines, ends at the first line that wraps', () {
      final layout = _layout(
        'ab\ncdef ghij\nkl',
        maxWidth: 20,
        ellipsis: '\u2026',
      );
      expect(layout.lines, hasLength(2));
      expect(_glyphNames(layout, 1), ['c', 'd', 'ellipsis']);
      expect(layout.didExceedMaxLines, isTrue);
    });

    test('keeps only the ellipsis when nothing else fits', () {
      final layout = _layout(
        'abcd',
        maxWidth: 5,
        maxLines: 1,
        ellipsis: '\u2026x',
      );
      expect(_glyphNames(layout), ['ellipsis', 'x']);
    });

    test('puts the ellipsis on the left of a right-to-left line', () {
      // Alef, bet, gimel, space, dalet, he, vav.
      final layout = _layout(
        'אבג דהו',
        maxWidth: 30,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      final line = layout.lines.single;
      expect(line.rightToLeft, isTrue);
      final first = layout.runs.first;
      expect(_face.glyphName(first.glyphs.first), 'ellipsis');
      expect(first.positions[0], _near(line.left));
      expect(line.left + line.width, _near(30));
    });

    test('shapes a cut Arabic word again so its last letter is final', () {
      // Six meem, 25.9 wide joined; two fit with the ellipsis once the
      // second is final rather than medial.
      final layout = _layout(
        'مممممم',
        maxWidth: 20,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      expect(_glyphNames(layout), ['ellipsis', 'meem.fina', 'meem.init']);
      expect(layout.lines.single.width, _near(4.4 + 5.9 + 9));
    });
  });

  test('shapes both sides of an emergency break in a joined word', () {
    final layout = _layout('مممممم', maxWidth: 15);
    expect(layout.lines, hasLength(2));
    expect(_glyphNames(layout, 0), ['meem.fina', 'meem.medi', 'meem.init']);
    expect(_glyphNames(layout, 1), ['meem.fina', 'meem.medi', 'meem.init']);
    expect(layout.lines[0].width, _near(4.4 + 3.9 + 5.9));
  });

  group('justification', () {
    test('widens spaces on every line but the last', () {
      final layout = _layout(
        'ab cd ef gh',
        maxWidth: 40,
        align: LineAlignment.justify,
      );
      expect(_lineTexts(layout), ['ab cd ef ', 'gh']);
      final run = layout.runs.first;
      // Slack 7 over two spaces.
      expect(run.positions[3 * 2], _near(8.4 + 6));
      expect(run.positions[6 * 2], _near(8.4 + 6 + 10 + 6));
      expect(layout.lines[0].width, _near(40));
      expect(layout.lines[1].width, _near(9.2));
      expect(layout.lines[1].left, 0);
    });

    test('justifies between Chinese characters', () {
      final layout = _layout(
        '一二三中文',
        maxWidth: 32,
        align: LineAlignment.justify,
      );
      expect(_lineTexts(layout), ['一二三', '中文']);
      final run = layout.runs.first;
      expect([for (var g = 0; g < 3; g++) run.positions[g * 2]], [0, 11, 22]);
    });

    test('leaves lines ending at a forced break', () {
      final layout = _layout(
        'ab cd\nef gh ij',
        maxWidth: 25,
        align: LineAlignment.justify,
      );
      expect(_lineTexts(layout), ['ab cd\n', 'ef gh ', 'ij']);
      expect(layout.lines[0].width, _near(20.9));
      expect(layout.lines[1].width, _near(25));
    });
  });

  group('placeholders', () {
    List<StyledText> spans(TextPlaceholder p) => [
      const StyledText('ab', _style),
      StyledText.placeholder(p, _style),
      const StyledText('cd', _style),
    ];

    test('makes room on the line and grows it', () {
      final layout = TextLayout(
        _fonts,
        spans(const TextPlaceholder(20, 30, baselineOffset: 25)),
      );
      final box = layout.placeholders.single;
      final line = layout.lines.single;
      expect(line.height, _near(30));
      expect(line.baseline, _near(25));
      expect(
        [box.left, box.top, box.right, box.bottom],
        [_near(8.4), _near(0), _near(28.4), _near(30)],
      );
      expect(layout.runs.last.positions[0], _near(28.4));
      expect(box.offset, 2);
    });

    test('aligns to the line in each mode', () {
      for (final (alignment, baseline, height) in [
        (TextPlaceholderAlignment.aboveBaseline, 30.0, 32.0),
        (TextPlaceholderAlignment.belowBaseline, 8.0, 38.0),
        (TextPlaceholderAlignment.top, 8.0, 30.0),
        (TextPlaceholderAlignment.bottom, 28.0, 30.0),
        (TextPlaceholderAlignment.middle, 18.0, 30.0),
      ]) {
        final layout = TextLayout(
          _fonts,
          spans(TextPlaceholder(20, 30, alignment: alignment)),
        );
        final line = layout.lines.single;
        expect(line.baseline, _near(baseline), reason: '$alignment');
        expect(line.height, _near(height), reason: '$alignment');
        final box = layout.placeholders.single;
        expect(box.bottom - box.top, _near(30));
      }
    });

    test('breaks lines around a placeholder', () {
      final layout = TextLayout(
        _fonts,
        spans(const TextPlaceholder(20, 10)),
        maxWidth: 25,
      );
      // Too wide for either neighbor, so it takes a line of its own.
      expect(layout.lines, hasLength(3));
      expect(layout.placeholders.single.line, 1);
      expect(layout.placeholders.single.left, 0);
      expect(layout.lines[2].start, 3);
    });
  });

  test('takes line height from fallback faces only when asked', () {
    final fonts = FontCollection()
      ..add(_bytes)
      ..add(File('test/fonts/scene_text_test.ttf').readAsBytesSync());
    // U+2218 is only in the fallback, whose line is 11 tall at this size.
    final spans = [const StyledText('a∘b', _style)];
    expect(TextLayout(fonts, spans).lines.single.height, _near(10));
    expect(
      TextLayout(fonts, spans, fallbackMetrics: true).lines.single.height,
      _near(11),
    );
  });

  group('hyphens', () {
    test('draws a hyphen where a line breaks at a soft hyphen', () {
      final layout = _layout('soft\u00ADware', maxWidth: 25);
      expect(_lineTexts(layout), ['soft\u00AD', 'ware']);
      expect(_glyphNames(layout, 0), ['s', 'o', 'f', 't', 'hyphentwo']);
      expect(layout.lines[0].width, _near(20.4 + 3.1));
      final whole = _layout('soft\u00ADware');
      expect(_glyphNames(whole), isNot(contains('hyphentwo')));
    });

    // Liang's example patterns for "hyphenation".
    final hyphenator = Hyphenator(
      'hy3ph he2n hena4 hen5at 1na n2at 1tio 2io o2n',
    );

    test('finds the pattern breaks', () {
      expect(hyphenator.hyphenate('hyphenation'), [2, 6]);
      expect(hyphenator.hyphenate('Hyphenation'), [2, 6]);
      expect(hyphenator.hyphenate('hyphen-ation'), isEmpty);
      final exceptions = Hyphenator('', exceptions: 'ta-ble');
      expect(exceptions.hyphenate('table'), [2]);
    });

    test('breaks a word at a pattern break with a hyphen', () {
      final layout = _layout(
        'hyphenation',
        maxWidth: 34,
        style: _style.copyWith(hyphenator: hyphenator),
      );
      expect(_lineTexts(layout), ['hyphen', 'ation']);
      expect(_glyphNames(layout, 0).last, 'hyphentwo');
      expect(layout.lines[0].width, _near(30 + 3.1));
    });
  });

  // The font has no Thai, so every character is a missing glyph 5 wide.
  group('word dictionaries', () {
    // ฉัน, กิน, ข้าว, ที่ and บ้าน.
    const phrase = 'ฉันกินข้าวที่บ้าน';
    final thai = _style.copyWith(wordDictionaries: [thaiDictionary]);
    List<String> lines(List<StyledText> spans) =>
        _lineTexts(TextLayout(_fonts, spans, maxWidth: 40));

    test('break an unspaced phrase between its words', () {
      expect(lines([StyledText(phrase, thai)]), ['ฉันกิน', 'ข้าวที่', 'บ้าน']);
      // Without one the phrase is a single word, cut where the line ends.
      expect(lines([const StyledText(phrase, _style)]), [
        'ฉันกินข้',
        'าวที่บ้า',
        'น',
      ]);
    });

    test('leave other break opportunities alone', () {
      const text = 'ab ฉันกิน\nข้าว cd-ef';
      final plain = TextLayout(_fonts, [const StyledText(text, _style)]);
      final words = TextLayout(_fonts, [StyledText(text, thai)]);
      expect(_lineTexts(words), _lineTexts(plain));
      expect(lines([StyledText(text, thai)]), [
        'ab ฉัน',
        'กิน\n',
        'ข้าว cd-',
        'ef',
      ]);
    });

    test('split spans that share dictionaries as one run', () {
      final same = _style.copyWith(
        color: 0xffff0000,
        wordDictionaries: [thaiDictionary],
      );
      for (final cut in [6, 8]) {
        expect(
          lines([
            StyledText(phrase.substring(0, cut), thai),
            StyledText(phrase.substring(cut), same),
          ]),
          ['ฉันกิน', 'ข้าวที่', 'บ้าน'],
          reason: '$cut',
        );
      }
    });

    test('split only the spans that have one', () {
      expect(
        lines([
          const StyledText('ฉันกิน', _style),
          StyledText('ข้าวที่บ้าน', thai),
        ]),
        ['ฉันกินข้', 'าวที่', 'บ้าน'],
      );
    });
  });

  group('carets and hit testing', () {
    test('places carets between graphemes, splitting ligatures', () {
      // The f_i ligature, 6.4 wide, splits as f's 400 and i's 520 units.
      final layout = _layout('find');
      expect(_glyphNames(layout), ['f_i', 'n', 'd']);
      expect(
        [for (var k = 0; k <= 4; k++) layout.caretAt(CaretPosition(k)).x],
        [
          _near(0),
          _near(6.4 * 400 / 920),
          _near(6.4),
          _near(11.6),
          _near(16.8),
        ],
      );
      // A combining mark is part of its letter.
      final marked = _layout('e\u0301x');
      expect(marked.caretAt(const CaretPosition(1)).x, _near(0));
      expect(marked.caretAt(const CaretPosition(2)).x, _near(5.6));
      expect(marked.clusterOf(1)!.end, 2);
    });

    test('keeps a wrapped line end on its line upstream', () {
      final layout = _layout('ab cd', maxWidth: 10);
      expect(_lineTexts(layout), ['ab ', 'cd']);
      final up = layout.caretAt(const CaretPosition(3, CaretAffinity.upstream));
      expect([up.line, up.x], [0, _near(10.9)]);
      final down = layout.caretAt(const CaretPosition(3));
      expect([down.line, down.x], [1, _near(0)]);
      expect(
        layout.positionAt(50, 5),
        const CaretPosition(3, CaretAffinity.upstream),
      );
      expect(layout.positionAt(-5, 15), const CaretPosition(3));
      expect(layout.lineBoundary(const CaretPosition(3)), (start: 3, end: 5));
      expect(
        layout.lineBoundary(const CaretPosition(3, CaretAffinity.upstream)),
        (start: 0, end: 3),
      );
    });

    test('puts the caret after a hard break on the next line', () {
      final layout = _layout('ab\ncd\n');
      expect(layout.lines, hasLength(3));
      expect(layout.caretAt(const CaretPosition(2)).line, 0);
      final after = layout.caretAt(
        const CaretPosition(3, CaretAffinity.upstream),
      );
      expect([after.line, after.x], [1, _near(0)]);
      expect(layout.caretAt(const CaretPosition(6)).line, 2);
      expect(layout.lineBoundary(const CaretPosition(0)), (start: 0, end: 2));
      expect(layout.moveRight(const CaretPosition(2)), const CaretPosition(3));
    });

    test('draws a bidi boundary caret on the side it attaches to', () {
      // Visually a b space bet alef space c d.
      final layout = _layout('ab אב cd');
      double x(int k, [CaretAffinity a = CaretAffinity.downstream]) =>
          layout.caretAt(CaretPosition(k, a)).x;
      expect(x(3, CaretAffinity.upstream), _near(10.9));
      expect(x(3), _near(21.9));
      expect(x(5, CaretAffinity.upstream), _near(10.9));
      expect(x(5), _near(21.9));
      expect(x(4), _near(16.9));
      expect(layout.caretAt(const CaretPosition(3)).rightToLeft, isTrue);
      // Clicks on either side of the Hebrew land where clicked.
      expect(
        x(layout.positionAt(11, 5).offset, layout.positionAt(11, 5).affinity),
        _near(10.9),
      );
      expect(layout.positionAt(21, 5), const CaretPosition(3));
      expect(
        layout.positionAt(12, 5),
        const CaretPosition(5, CaretAffinity.upstream),
      );
    });

    test('moves visually through bidi text', () {
      final layout = _layout('ab אב cd');
      List<int> walk(bool right) {
        var p = right ? const CaretPosition(0) : const CaretPosition(8);
        final out = [p.offset];
        for (var i = 0; i < 12; i++) {
          final q = right ? layout.moveRight(p) : layout.moveLeft(p);
          if (q == p) break;
          out.add(q.offset);
          p = q;
        }
        return out;
      }

      expect(walk(true), [0, 1, 2, 3, 4, 3, 6, 7, 8]);
      expect(walk(false), [8, 7, 6, 5, 4, 5, 2, 1, 0]);
    });

    test('moves right toward the start of a right-to-left paragraph', () {
      final layout = _layout('אב גד', maxWidth: 14);
      expect(_lineTexts(layout), ['אב ', 'גד']);
      // From the right edge of the second line, onto the first line's end.
      var p = const CaretPosition(3);
      expect(layout.caretAt(p).line, 1);
      p = layout.moveRight(p);
      expect(layout.caretAt(p).line, 0);
      expect(p.offset, 2);
    });

    test('selects in visual boxes per direction run', () {
      final layout = _layout('ab אב cd');
      final boxes = layout.selectionBoxes(1, 4);
      expect(boxes, hasLength(2));
      expect([boxes[0].left, boxes[0].right], [_near(4), _near(10.9)]);
      expect([boxes[1].left, boxes[1].right], [_near(16.9), _near(21.9)]);
      expect(boxes[1].rightToLeft, isTrue);
    });

    test('moves by words and lines', () {
      final layout = _layout('hello, world ab cd', maxWidth: 60);
      expect(layout.wordBoundary(2), (start: 0, end: 5));
      expect(layout.wordBoundary(5), (start: 5, end: 6));
      expect(layout.nextWordEnd(0), 5);
      expect(layout.nextWordEnd(5), 12);
      expect(layout.previousWordStart(12), 7);
      expect(layout.previousWordStart(7), 0);
      final down = layout.moveVertically(const CaretPosition(1), 1);
      expect(layout.lineOf(down), 1);
      expect(
        layout.moveVertically(const CaretPosition(1), -1),
        const CaretPosition(0),
      );
    });

    test('treats an ellipsis as the text it stands for', () {
      final layout = _layout(
        'abcd efgh',
        maxWidth: 30,
        maxLines: 1,
        ellipsis: '\u2026',
      );
      final mark = layout.clusterAt(25, 5)!;
      expect([mark.start, mark.end], [4, 9]);
      expect(layout.caretAt(const CaretPosition(7)).x, _near(27.4));
      expect(layout.positionAt(26.5, 5).offset, 9);
      expect(layout.moveForward(const CaretPosition(4)).offset, 9);
      expect(layout.selectionBoxes(2, 6), hasLength(1));
    });
  });

  group('caret invariants on mixed text', () {
    const alphabet = [
      'a',
      'b',
      'c',
      'א',
      'ב',
      'ג',
      '1',
      '2',
      ' ',
      ' ',
      '.',
      '(',
      ')',
    ];
    final random = math.Random(7);
    final cases = <(String, WritingDirection?, double)>[];
    for (var i = 0; i < 120; i++) {
      final length = 1 + random.nextInt(24);
      final text = [
        for (var k = 0; k < length; k++)
          alphabet[random.nextInt(alphabet.length)],
      ].join();
      final direction = [
        null,
        WritingDirection.ltr,
        WritingDirection.rtl,
      ][i % 3];
      cases.add((text, direction, i.isEven ? double.infinity : 20 + i % 30));
    }

    for (final (text, direction, width) in cases) {
      test('"$text" $direction $width', () {
        final layout = _layout(text, maxWidth: width, direction: direction);
        // Moving right then left returns to the same spot on screen.
        final visited = <int>{};
        for (var k = 0; k <= text.length; k++) {
          for (final a in CaretAffinity.values) {
            final p = CaretPosition(k, a);
            final box = layout.caretAt(p);
            final r = layout.moveRight(p);
            final rb = layout.caretAt(r);
            if (rb.line == box.line && r != p) {
              expect(rb.x, greaterThan(box.x - 1e-9), reason: '$p -> $r');
              final back = layout.caretAt(layout.moveLeft(r));
              if (back.line == box.line) {
                expect(back.x, closeTo(box.x, 1e-9), reason: '$p -> $r');
              }
            }
          }
        }
        // Walking each way visits every grapheme boundary between them.
        for (final right in [true, false]) {
          var p = right
              ? layout.positionAt(-1, right ? -1 : 1e9)
              : layout.positionAt(1e9, 1e9);
          if (layout.lines.first.rightToLeft && right) {
            p = layout.positionAt(-1, 1e9);
          } else if (layout.lines.first.rightToLeft) {
            p = layout.positionAt(1e9, -1);
          }
          visited.add(p.offset);
          for (var i = 0; i < 4 * text.length + 4; i++) {
            final q = right ? layout.moveRight(p) : layout.moveLeft(p);
            if (q == p) break;
            visited.add(q.offset);
            p = q;
          }
        }
        expect(
          visited,
          containsAll([for (var k = 0; k <= text.length; k++) k]),
        );
        // A hit lands on the nearest caret stop of its line.
        for (final line in layout.lines) {
          final y = line.top + line.height / 2;
          for (
            var x = line.left - 3;
            x < line.left + line.width + 6;
            x += 0.7
          ) {
            final p = layout.positionAt(x, y);
            final caret = layout.caretAt(p);
            expect(caret.line, line.index, reason: 'x $x');
            final hit = layout.clusterAt(x, y);
            if (hit != null && x > hit.left && x < hit.right) {
              final nearest = (x - hit.left) < (hit.right - x)
                  ? hit.left
                  : hit.right;
              expect(caret.x, closeTo(nearest, 1e-9), reason: 'x $x');
            }
          }
        }
      });
    }
  });
}
