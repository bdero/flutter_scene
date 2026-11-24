@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/src/unicode/bidi.dart';
import 'package:test/test.dart';

import '../tool/bidi_conformance.dart';

void main() {
  test('resolves mixed text and returns runs in visual order', () {
    final paragraph = BidiParagraph.analyze('abc אבג');
    expect(paragraph.level, 0);
    expect(paragraph.levels, [0, 0, 0, 0, 1, 1, 1]);
    expect(paragraph.visualOrder(0, 7), [0, 1, 2, 3, 6, 5, 4]);
    expect(_runs(paragraph, 0, 7), [(0, 4, 0), (4, 7, 1)]);
  });

  test('paragraph detection skips isolates and FSI skips nested isolates', () {
    final paragraph = BidiParagraph.analyze('\u2067א\u2069a');
    expect(paragraph.level, 0);
    expect(paragraph.levels, [0, 1, 0, 0]);
    final nested = BidiParagraph.analyze('\u2068\u2066a\u2069א\u2069b');
    expect(nested.level, 0);
    expect(nested.levels[2], 2);
    expect(nested.levels[4], 1);
    expect(nested.levels[6], 0);
  });

  test('nested isolates recover after exceeding explicit depth 125', () {
    const depth = 130;
    final text = '${'\u2067' * depth}Aא${'\u2069' * depth}b';
    final paragraph = BidiParagraph.analyze(text);
    expect(paragraph.level, 0);
    expect(paragraph.levels[depth], 126);
    expect(paragraph.levels[depth + 1], 125);
    expect(paragraph.levels.last, 0);
    expect(paragraph.levels, everyElement(lessThanOrEqualTo(126)));
    expect(
      paragraph.visualOrder(0, text.length).toSet(),
      List.generate(text.length, (i) => i).toSet(),
    );
  });

  test('unmatched PDI and PDF preserve the surrounding paragraph', () {
    final paragraph = BidiParagraph.analyze('\u2069A\u202cא');
    expect(paragraph.level, 0);
    expect(paragraph.levels[0], 0);
    expect(paragraph.levels[1], 0);
    expect(paragraph.levels[3], 1);
    expect(paragraph.visualOrder(0, 4), [0, 1, 3]);
  });

  test('explicit overrides reorder letters and remove X9 controls', () {
    final paragraph = BidiParagraph.analyze('\u202eabc\u202c');
    expect(paragraph.levels.sublist(1, 4), [1, 1, 1]);
    expect(paragraph.visualOrder(0, 5), [3, 2, 1]);
  });

  test('bracket pairs match canonical equivalents', () {
    for (final brackets in ['\u2329\u3009', '\u3008\u232a']) {
      final text = 'א${brackets[0]}א${brackets[1]}a';
      final paragraph = BidiParagraph.analyze(
        text,
        direction: WritingDirection.ltr,
      );
      expect(paragraph.levels, [1, 1, 1, 1, 0]);
      expect(paragraph.visualOrder(0, 5), [3, 2, 1, 0, 4]);
      expect(paragraph.mirrored(1), isTrue);
      expect(paragraph.mirrored(3), isTrue);
      expect(paragraph.mirrored(0), isFalse);
    }
  });

  test('BD16 overflow discards pairs matched before the stack overflow', () {
    BidiParagraph nested(int depth) => BidiParagraph.analyze(
      'א(א)a${'(' * depth}א',
      direction: WritingDirection.ltr,
    );
    final atLimit = nested(63);
    expect(atLimit.levels.sublist(0, 5), [1, 1, 1, 1, 0]);
    expect(atLimit.visualOrder(0, atLimit.levels.length).take(5), [
      3,
      2,
      1,
      0,
      4,
    ]);
    final overflow = nested(64);
    // Without a bracket pair, N1 and N2 give the closing bracket level 0.
    expect(overflow.levels.sublist(0, 5), [1, 1, 1, 0, 0]);
    expect(overflow.visualOrder(0, overflow.levels.length).take(5), [
      2,
      1,
      0,
      3,
      4,
    ]);
  });

  test('L4 includes mirrored glyphs without another code point', () {
    final rtl = BidiParagraph.analyze('(∫)', direction: WritingDirection.rtl);
    final ltr = BidiParagraph.analyze('(∫)', direction: WritingDirection.ltr);
    for (var index = 0; index < 3; index++) {
      expect(rtl.mirrored(index), isTrue);
      expect(ltr.mirrored(index), isFalse);
    }
  });

  test('surrogate halves share levels and retain their order', () {
    final paragraph = BidiParagraph.analyze('א😀ב');
    expect(paragraph.level, 1);
    expect(paragraph.levels, [1, 1, 1, 1]);
    expect(paragraph.visualOrder(0, 4), [3, 1, 2, 0]);
    final supplementary = BidiParagraph.analyze('\u{1e900}a');
    expect(supplementary.level, 1);
    expect(supplementary.levels, [1, 1, 2]);
    expect(supplementary.visualOrder(0, 3), [2, 0, 1]);
  });

  test('analyzes a slice with paragraph-relative indices', () {
    final paragraph = BidiParagraph.analyze('xxא😀בzz', start: 2, end: 6);
    expect(paragraph.level, 1);
    expect(paragraph.levels, [1, 1, 1, 1]);
    expect(paragraph.visualOrder(0, 4), [3, 1, 2, 0]);
    expect(_runs(paragraph, 0, 4), [(0, 4, 1)]);
  });

  test('analyzes an empty paragraph in either direction', () {
    for (final direction in [
      null,
      WritingDirection.ltr,
      WritingDirection.rtl,
    ]) {
      final paragraph = BidiParagraph.analyze('', direction: direction);
      expect(paragraph.level, direction == WritingDirection.rtl ? 1 : 0);
      expect(paragraph.levels, isEmpty);
      expect(paragraph.lineRuns(0, 0), isEmpty);
      expect(paragraph.visualOrder(0, 0), isEmpty);
    }
  });

  test('rejects invalid paragraph ranges and split surrogate pairs', () {
    const text = 'a😀b';
    for (final range in [
      (-1, 4),
      (0, 5),
      (5, 5),
      (0, -1),
      (3, 1),
      (2, 4),
      (0, 2),
      (2, 2),
    ]) {
      expect(
        () => BidiParagraph.analyze(text, start: range.$1, end: range.$2),
        throwsRangeError,
      );
    }
    expect(BidiParagraph.analyze(text, start: 1, end: 3).levels, [0, 0]);
    expect(() => BidiParagraph.analyze('a\nb'), throwsArgumentError);
    expect(BidiParagraph.analyze('a\nb', end: 2).levels, [0, 0]);
  });

  test('rejects invalid line ranges and mirrored indices', () {
    final paragraph = BidiParagraph.analyze('a😀b');
    for (final range in [
      (-1, 4),
      (0, 5),
      (5, 5),
      (0, -1),
      (3, 1),
      (2, 4),
      (0, 2),
      (2, 2),
    ]) {
      expect(() => paragraph.lineRuns(range.$1, range.$2), throwsRangeError);
      expect(() => paragraph.visualOrder(range.$1, range.$2), throwsRangeError);
    }
    expect(paragraph.visualOrder(1, 3), [1, 2]);
    expect(paragraph.mirrored(1), paragraph.mirrored(2));
    expect(() => paragraph.mirrored(-1), throwsRangeError);
    expect(() => paragraph.mirrored(4), throwsRangeError);
    expect(() => BidiParagraph.analyze('').mirrored(0), throwsRangeError);
  });

  test('resolved levels cannot be changed by callers', () {
    final paragraph = BidiParagraph.analyze('aא');
    expect(() => paragraph.levels[0] = 1, throwsUnsupportedError);
    expect(() => paragraph.levels.fillRange(0, 2, 1), throwsUnsupportedError);
    expect(paragraph.levels, [0, 1]);
    expect(paragraph.visualOrder(0, 2), [0, 1]);
  });

  test('L1 resets line-ending whitespace without changing I2 levels', () {
    final paragraph = BidiParagraph.analyze('a אב  גד');
    final original = paragraph.levels.toList();
    expect(original, [0, 0, 1, 1, 1, 1, 1, 1]);
    expect(_runs(paragraph, 0, 6), [(0, 2, 0), (2, 4, 1), (4, 6, 0)]);
    expect(paragraph.visualOrder(0, 6), [0, 1, 3, 2, 4, 5]);
    expect(_runs(paragraph, 6, 8), [(6, 8, 1)]);
    expect(paragraph.visualOrder(6, 8), [7, 6]);
    expect(paragraph.levels, original);
  });

  for (final entry in [
    ('BidiTest.txt', runBidiTest),
    ('BidiCharacterTest.txt', runBidiCharacterTest),
  ]) {
    final file = File('tool/ucd/${entry.$1}');
    test(
      'Unicode 18.0.0 ${entry.$1} complete conformance',
      () {
        final result = entry.$2(file);
        stdout.writeln(
          '${entry.$1} lines ${result.lines}, cases ${result.cases}, '
          'failures ${result.failures}',
        );
        expect(result.lines, greaterThan(0));
        expect(result.cases, greaterThanOrEqualTo(result.lines));
        expect(result.failures, 0, reason: result.details.join('\n\n'));
      },
      skip: file.existsSync() ? false : 'Unicode conformance data is absent',
      timeout: const Timeout(Duration(minutes: 5)),
    );
  }
}

List<(int, int, int)> _runs(BidiParagraph paragraph, int start, int end) => [
  for (final run in paragraph.lineRuns(start, end))
    (run.start, run.end, run.level),
];
