@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/dictionaries/burmese.dart';
import 'package:scene_text/dictionaries/khmer.dart';
import 'package:scene_text/dictionaries/lao.dart';
import 'package:scene_text/dictionaries/thai.dart';
import 'package:scene_text/src/unicode/line_break.dart';
import 'package:scene_text/src/unicode/unicode_properties.dart';
import 'package:test/test.dart';

void main() {
  final file = File('tool/ucd/auxiliary/LineBreakTest.txt');
  test('Unicode 18.0.0 LineBreakTest.txt every data line', () {
    final lines = file.readAsLinesSync();
    expect(lines.take(10).join('\n'), contains('18.0.0'));
    var cases = 0;
    var failures = 0;
    final details = <String>[];
    for (var line = 0; line < lines.length; line++) {
      final source = lines[line];
      final data = source.split('#').first.trim();
      if (data.isEmpty) continue;
      cases++;
      final codePoints = <int>[];
      final expected = <(int, bool)>[];
      var index = 0;
      var previous = -1;
      final fields = data.split(RegExp(r'\s+'));
      for (var field = 0; field < fields.length; field++) {
        if (fields[field] == '÷') {
          final category = UnicodeProperties.lineBreak(previous);
          final mandatory =
              field == fields.length - 1 ||
              category == LineBreakClass.mandatoryBreak ||
              category == LineBreakClass.carriageReturn ||
              category == LineBreakClass.lineFeed ||
              category == LineBreakClass.nextLine;
          expected.add((index, mandatory));
        } else if (fields[field] != '×') {
          previous = int.parse(fields[field], radix: 16);
          codePoints.add(previous);
          index += previous > 0xffff ? 2 : 1;
        }
      }
      String? failure;
      try {
        final actual = _opportunities(String.fromCharCodes(codePoints));
        if (!_equal(actual, expected)) {
          failure = 'expected $expected, got $actual';
        }
      } catch (error) {
        failure = 'threw $error';
      }
      if (failure != null) {
        failures++;
        if (details.length < 20) {
          details.add('line ${line + 1} $failure\n$source');
        }
      }
    }
    stdout.writeln('LineBreakTest.txt lines $cases failures $failures');
    expect(cases, greaterThan(0));
    expect(failures, 0, reason: details.join('\n'));
  }, skip: file.existsSync() ? false : 'Unicode conformance data absent');

  test('dictionaries only add breaks between complex context characters', () {
    final dictionaries = [
      thaiDictionary,
      laoDictionary,
      khmerDictionary,
      burmeseDictionary,
    ];
    var added = 0;
    for (final source in file.readAsLinesSync()) {
      final data = source.split('#').first.trim();
      if (data.isEmpty) continue;
      final text = String.fromCharCodes([
        for (final field in data.split(RegExp(r'\s+')))
          if (field != '÷' && field != '×') int.parse(field, radix: 16),
      ]);
      final plain = _opportunities(text);
      final words = [
        for (final o in lineBreaks(text, 0, null, dictionaries))
          (o.index, o.mandatory),
      ];
      expect(words, containsAllInOrder(plain), reason: source);
      for (final (index, mandatory) in words) {
        if (plain.contains((index, mandatory))) continue;
        added++;
        expect(mandatory, isFalse, reason: source);
        for (final unit in [index - 1, index]) {
          expect(
            UnicodeProperties.lineBreak(text.codeUnitAt(unit)),
            LineBreakClass.complexContext,
            reason: source,
          );
        }
      }
    }
    stdout.writeln('LineBreakTest.txt breaks added by dictionaries $added');
  }, skip: file.existsSync() ? false : 'Unicode conformance data absent');

  test('URL-like text can wrap after slashes', () {
    expect(_opportunities('https://example.com/a'), [
      (8, false),
      (20, false),
      (21, true),
    ]);
  });

  test('CRLF and paragraph separators give mandatory opportunities', () {
    expect(_opportunities('a\r\nb\nc\rd\u0085e\u2028f\u2029g'), [
      (3, true),
      (5, true),
      (7, true),
      (9, true),
      (11, true),
      (13, true),
      (14, true),
    ]);
    expect(_opportunities('\v\f'), [(1, true), (2, true)]);
    expect(_opportunities('a\r\n'), [(3, true)]);
  });

  test('emoji ZWJ sequences and regional indicator pairs stay together', () {
    expect(_opportunities('\u{1f469}\u{1f3fd}\u200d\u{1f4bb}'), [(7, true)]);
    expect(_opportunities('\u{1f1fa}\u{1f1f8}\u{1f1e8}'), [
      (4, false),
      (6, true),
    ]);
  });

  test('LB28a joins dotted-circle Brahmic orthographic syllables', () {
    // LineBreakTest.txt lines 1359, 1699, 19331, 19332 and 19333.
    for (final text in [
      '\u25cc\u1bf2',
      '\u{11003}\u25cc',
      '\u25cc\u1b44\u1b2c',
      '\u25cc\u1b44\u25cc\u1b44\u1b2c',
      '\u25cc\ua9b3\ua9c0\ua9a0',
    ]) {
      expect(_opportunities(text), [(text.length, true)]);
    }
    // LineBreakTest.txt line 19328, including LB28a's trailing virama rule.
    expect(
      _opportunities(
        '\u1bd7\u1bec\u1bd2\u1bea\u1bc9\u1bf3'
        '\u1bc2\u1be7\u1bc9\u1bf3',
      ),
      [(2, false), (6, false), (10, true)],
    );
  });

  test('LB19a quotes consider the East Asian width of both neighbors', () {
    // LineBreakTest.txt lines 19352 and 19353, quotation contexts.
    expect(_opportunities('\u65af\u201d\u53f7'), [(2, false), (3, true)]);
    expect(_opportunities('y\u201d\u5956'), [(3, true)]);
    expect(_opportunities('\u7684\u201cB'), [(3, true)]);
    expect(_opportunities('1\u201c\u83b1'), [(3, true)]);
  });

  test('LB30 distinguishes East Asian and narrow opening punctuation', () {
    // LineBreakTest.txt lines 1579, 1583, 19257 and 19124.
    expect(_opportunities('#\u2329'), [(1, false), (2, true)]);
    expect(_opportunities('#('), [(2, true)]);
    expect(_opportunities('ab\uff08\u30af'), [(2, false), (4, true)]);
    expect(_opportunities('(s)he'), [(5, true)]);
  });

  test('ten thousand combining marks retain the base line class', () {
    final marks = List.filled(10000, '\u0308').join();
    expect(_opportunities('a$marks b'), [(10002, false), (10003, true)]);
    expect(_opportunities(marks), [(10000, true)]);
  });

  test('empty input still ends with a mandatory opportunity', () {
    expect(_opportunities(''), [(0, true)]);
    expect(_opportunities('abc', 2, 2), [(2, true)]);
  });

  test('ranges are independent and keep UTF-16 indices', () {
    const text = 'a\u0308 \u{1f600}\r\nb';
    for (var start = 0; start <= text.length; start++) {
      for (var end = start; end <= text.length; end++) {
        expect(
          _opportunities(text, start, end),
          _opportunities(
            text.substring(start, end),
          ).map((value) => (value.$1 + start, value.$2)),
          reason: 'range [$start, $end)',
        );
      }
      expect(
        _opportunities(text, start),
        _opportunities(
          text.substring(start),
        ).map((value) => (value.$1 + start, value.$2)),
      );
    }
  });

  test(
    'surrogate pairs stay together and unpaired surrogates are valid input',
    () {
      expect(_opportunities('a\u{1f600}b'), [
        (1, false),
        (3, false),
        (4, true),
      ]);
      final text = String.fromCharCodes([0x61, 0xd800, 0x62, 0xdc00, 0x63]);
      expect(_opportunities(text), [(5, true)]);
    },
  );

  test('invalid ranges throw RangeError', () {
    for (final (start, end) in [(-1, 2), (0, 4), (2, 1), (4, 4)]) {
      expect(() => lineBreaks('abc', start, end), throwsRangeError);
    }
  });
}

List<(int, bool)> _opportunities(String text, [int start = 0, int? end]) =>
    lineBreaks(
      text,
      start,
      end,
    ).map((opportunity) => (opportunity.index, opportunity.mandatory)).toList();

bool _equal(List<(int, bool)> a, List<(int, bool)> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}
