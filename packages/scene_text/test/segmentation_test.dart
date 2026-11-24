@TestOn('vm')
library;

import 'dart:io';
import 'dart:math';

import 'package:scene_text/src/unicode/segmentation.dart';
import 'package:test/test.dart';

typedef _Boundaries = Iterable<int> Function(String, [int, int?]);

void main() {
  const algorithms = <String, _Boundaries>{
    'Grapheme': graphemeBoundaries,
    'Word': wordBoundaries,
    'Sentence': sentenceBoundaries,
  };

  for (final algorithm in algorithms.entries) {
    final name = '${algorithm.key}BreakTest.txt';
    final file = File('tool/ucd/auxiliary/$name');
    test('Unicode 18.0.0 $name every data line', () {
      final cases = _readCases(file);
      var failures = 0;
      final details = <String>[];
      for (final entry in cases) {
        String? failure;
        try {
          final actual = algorithm.value(entry.text).toList();
          if (!_equal(actual, entry.boundaries)) {
            failure = 'expected ${entry.boundaries}, got $actual';
          }
        } catch (error) {
          failure = 'threw $error';
        }
        if (failure != null) {
          failures++;
          if (details.length < 20) {
            details.add('line ${entry.line} $failure\n${entry.source}');
          }
        }
      }
      stdout.writeln('$name lines ${cases.length} failures $failures');
      expect(cases, isNotEmpty);
      expect(failures, 0, reason: details.join('\n'));
    }, skip: file.existsSync() ? false : 'Unicode conformance data absent');
  }

  final graphemeFile = File('tool/ucd/auxiliary/GraphemeBreakTest.txt');
  test(
    'caret movement agrees at every conformance UTF-16 index',
    () {
      final cases = _readCases(graphemeFile);
      var indices = 0;
      var failures = 0;
      final details = <String>[];
      for (final entry in cases) {
        final boundaries = graphemeBoundaries(entry.text).toList();
        for (var index = 0; index <= entry.text.length; index++) {
          indices++;
          final expectedNext = boundaries.firstWhere(
            (boundary) => boundary > index,
            orElse: () => entry.text.length,
          );
          final expectedPrevious = boundaries.lastWhere(
            (boundary) => boundary < index,
            orElse: () => 0,
          );
          String? failure;
          try {
            final next = nextGraphemeBoundary(entry.text, index);
            final previous = previousGraphemeBoundary(entry.text, index);
            if (next != expectedNext || previous != expectedPrevious) {
              failure =
                  'expected ($expectedPrevious, $expectedNext), '
                  'got ($previous, $next)';
            }
          } catch (error) {
            failure = 'threw $error';
          }
          if (failure != null) {
            failures++;
            if (details.length < 20) {
              details.add(
                'line ${entry.line} index $index $failure\n'
                '${entry.source}',
              );
            }
          }
        }
      }
      stdout.writeln(
        'Grapheme caret lines ${cases.length} indices $indices '
        'failures $failures',
      );
      expect(cases, isNotEmpty);
      expect(failures, 0, reason: details.join('\n'));
    },
    skip: graphemeFile.existsSync() ? false : 'Unicode conformance data absent',
  );

  test('emoji modifiers and ZWJ sequences stay together', () {
    const text = '\u{1f469}\u{1f3fd}\u200d\u{1f4bb}';
    expect(graphemeBoundaries(text), [0, 7]);
    expect(wordBoundaries(text), [0, 7]);
    expect(sentenceBoundaries(text), [0, 7]);
    _expectCaret(text, [0, 7]);
  });

  test('regional indicators pair with an odd one left over', () {
    const text = '\u{1f1fa}\u{1f1f8}\u{1f1e8}';
    expect(graphemeBoundaries(text), [0, 4, 6]);
    expect(wordBoundaries(text), [0, 4, 6]);
    _expectCaret(text, [0, 4, 6]);
  });

  test('GB9c joins a Devanagari conjunct and an initial linker', () {
    expect(graphemeBoundaries('\u0915\u094d\u0937'), [0, 3]);
    expect(graphemeBoundaries('\u094d\u0937'), [0, 2]);
    expect(graphemeBoundaries('\u0915\u094d\u0308\u0937'), [0, 4]);
    _expectCaret('\u0915\u094d\u0308\u0937', [0, 4]);
    _expectCaret('\u094d\u0937', [0, 2]);
  });

  test('CRLF is one grapheme and ends a sentence', () {
    const text = 'a\r\nb';
    expect(graphemeBoundaries(text), [0, 1, 3, 4]);
    expect(wordBoundaries(text), [0, 1, 3, 4]);
    expect(sentenceBoundaries(text), [0, 3, 4]);
    _expectCaret(text, [0, 1, 3, 4]);
  });

  test('words retain apostrophes and numeric punctuation', () {
    expect(wordBoundaries("can't 32.3"), [0, 5, 6, 10]);
    expect(sentenceBoundaries('Hello! Next?'), [0, 7, 12]);
  });

  test('ten thousand combining marks form one extended grapheme', () {
    final text = 'a${List.filled(10000, '\u0308').join()}b';
    expect(graphemeBoundaries(text), [0, 10001, 10002]);
    expect(wordBoundaries(text), [0, 10002]);
    expect(sentenceBoundaries(text), [0, 10002]);
    expect(nextGraphemeBoundary(text, 1), 10001);
    expect(previousGraphemeBoundary(text, 10001), 0);
    expect(previousGraphemeBoundary(text, 10000), 0);
  });

  test('empty input has one boundary and clamps caret movement', () {
    for (final algorithm in algorithms.values) {
      expect(algorithm(''), [0]);
      expect(algorithm('abc', 2, 2), [2]);
    }
    expect(nextGraphemeBoundary('', 0), 0);
    expect(previousGraphemeBoundary('', 0), 0);
  });

  test('ranges are independent and keep UTF-16 indices', () {
    const text = 'a\u0308b \u{1f600}x';
    for (final algorithm in algorithms.values) {
      for (var start = 0; start <= text.length; start++) {
        for (var end = start; end <= text.length; end++) {
          expect(
            algorithm(text, start, end),
            algorithm(text.substring(start, end)).map((index) => index + start),
            reason: 'range [$start, $end)',
          );
        }
        expect(
          algorithm(text, start),
          algorithm(text.substring(start)).map((index) => index + start),
        );
      }
    }
  });

  test('unpaired surrogates remain individual UTF-16 characters', () {
    final text = String.fromCharCodes([0x61, 0xd800, 0x62, 0xdc00, 0x63]);
    expect(graphemeBoundaries(text), [0, 1, 2, 3, 4, 5]);
    expect(wordBoundaries(text), [0, 1, 2, 3, 4, 5]);
    expect(sentenceBoundaries(text), [0, 5]);
    _expectCaret(text, [0, 1, 2, 3, 4, 5]);
    _expectCaret('a\u{1f600}b', [0, 1, 3, 4]);
  });

  test('seeded mixed classes agree between caret and streaming boundaries', () {
    const codePoints = [
      0x61,
      0x20,
      0x4e00,
      0xd800,
      0xdc00,
      0x0,
      0xa,
      0xd,
      0x308,
      0x34f,
      0x600,
      0x903,
      0x915,
      0x94d,
      0x937,
      0x1100,
      0x1161,
      0x11a8,
      0xac00,
      0xac01,
      0x1f469,
      0x1f4bb,
      0x1f3fd,
      0x200d,
      0x1f1e6,
      0x1f1e7,
    ];
    final random = Random(29);
    var indices = 0;
    for (var sample = 0; sample < 400; sample++) {
      final text = String.fromCharCodes([
        for (var i = random.nextInt(32); i > 0; i--)
          codePoints[random.nextInt(codePoints.length)],
      ]);
      _expectCaret(text, graphemeBoundaries(text).toList());
      indices += text.length + 1;
    }
    stdout.writeln(
      'Seeded grapheme caret samples 400 indices $indices failures 0',
    );
  });

  test('invalid ranges and caret indices throw RangeError', () {
    for (final algorithm in algorithms.values) {
      for (final (start, end) in [(-1, 2), (0, 4), (2, 1), (4, 4)]) {
        expect(() => algorithm('abc', start, end).toList(), throwsRangeError);
      }
    }
    for (final index in [-1, 4]) {
      expect(() => nextGraphemeBoundary('abc', index), throwsRangeError);
      expect(() => previousGraphemeBoundary('abc', index), throwsRangeError);
    }
  });
}

void _expectCaret(String text, List<int> boundaries) {
  for (var index = 0; index <= text.length; index++) {
    expect(
      nextGraphemeBoundary(text, index),
      boundaries.firstWhere(
        (value) => value > index,
        orElse: () => text.length,
      ),
      reason: 'next at $index',
    );
    expect(
      previousGraphemeBoundary(text, index),
      boundaries.lastWhere((value) => value < index, orElse: () => 0),
      reason: 'previous at $index',
    );
  }
}

bool _equal(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

List<_BreakCase> _readCases(File file) {
  final lines = file.readAsLinesSync();
  expect(lines.take(10).join('\n'), contains('18.0.0'));
  final cases = <_BreakCase>[];
  for (var line = 0; line < lines.length; line++) {
    final source = lines[line];
    final data = source.split('#').first.trim();
    if (data.isEmpty) continue;
    final codePoints = <int>[];
    final boundaries = <int>[];
    var index = 0;
    for (final field in data.split(RegExp(r'\s+'))) {
      if (field == '÷') {
        boundaries.add(index);
      } else if (field != '×') {
        final codePoint = int.parse(field, radix: 16);
        codePoints.add(codePoint);
        index += codePoint > 0xffff ? 2 : 1;
      }
    }
    cases.add(
      _BreakCase(
        line + 1,
        String.fromCharCodes(codePoints),
        boundaries,
        source,
      ),
    );
  }
  return cases;
}

final class _BreakCase {
  const _BreakCase(this.line, this.text, this.boundaries, this.source);

  final int line;
  final String text;
  final List<int> boundaries;
  final String source;
}
