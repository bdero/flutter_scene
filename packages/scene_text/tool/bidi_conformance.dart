import 'dart:io';

import 'package:scene_text/src/unicode/bidi.dart';

/// Counts and a bounded sample of failures from one conformance file.
typedef BidiConformanceResult = ({
  int lines,
  int cases,
  int failures,
  List<String> details,
});

const _representatives = <String, int>{
  'L': 0x0041,
  'R': 0x05d0,
  'AL': 0x0627,
  'EN': 0x0030,
  'ES': 0x002b,
  'ET': 0x0024,
  'AN': 0x0660,
  'CS': 0x002c,
  'NSM': 0x0300,
  'BN': 0x00ad,
  'B': 0x2029,
  'S': 0x0009,
  'WS': 0x0020,
  'ON': 0x0021,
  'LRE': 0x202a,
  'LRO': 0x202d,
  'RLE': 0x202b,
  'RLO': 0x202e,
  'PDF': 0x202c,
  'LRI': 0x2066,
  'RLI': 0x2067,
  'FSI': 0x2068,
  'PDI': 0x2069,
};

/// Runs every data line and selected direction in BidiTest.txt.
BidiConformanceResult runBidiTest(File file) {
  final result = _Results();
  var expectedLevels = <int>[];
  var expectedOrder = <int>[];
  var lineNumber = 0;
  for (final raw in file.readAsLinesSync()) {
    lineNumber++;
    final line = raw.split('#').first.trim();
    if (line.isEmpty) continue;
    if (line.startsWith('@Levels:')) {
      expectedLevels = _levels(line.substring('@Levels:'.length));
      continue;
    }
    if (line.startsWith('@Reorder:')) {
      expectedOrder = _integers(line.substring('@Reorder:'.length));
      continue;
    }
    if (line.startsWith('@')) continue;
    result.lines++;
    final fields = line.split(';');
    final codePoints = [
      for (final name in fields[0].trim().split(RegExp(r'\s+')))
        _representatives[name] ??
            (throw FormatException('Unknown bidi class $name')),
    ];
    final bitset = int.parse(fields[1].trim(), radix: 16);
    for (var direction = 0; direction < 3; direction++) {
      if (bitset & (1 << direction) == 0) continue;
      result.check(
        codePoints,
        direction == 0 ? null : WritingDirection.values[direction - 1],
        expectedLevels,
        expectedOrder,
        '${file.path} line $lineNumber direction $direction [$line]',
      );
    }
  }
  return result.finish();
}

/// Runs every data line in BidiCharacterTest.txt.
BidiConformanceResult runBidiCharacterTest(File file) {
  final result = _Results();
  var lineNumber = 0;
  for (final raw in file.readAsLinesSync()) {
    lineNumber++;
    final line = raw.split('#').first.trim();
    if (line.isEmpty) continue;
    result.lines++;
    final fields = line.split(';');
    final direction = int.parse(fields[1].trim());
    result.check(
      _integers(fields[0], radix: 16),
      direction == 2 ? null : WritingDirection.values[direction],
      _levels(fields[3]),
      _integers(fields[4]),
      '${file.path} line $lineNumber [$line]',
      paragraphLevel: int.parse(fields[2].trim()),
    );
  }
  return result.finish();
}

List<int> _integers(String value, {int radix = 10}) => value.trim().isEmpty
    ? []
    : [
        for (final item in value.trim().split(RegExp(r'\s+')))
          int.parse(item, radix: radix),
      ];

List<int> _levels(String value) => value.trim().isEmpty
    ? []
    : [
        for (final item in value.trim().split(RegExp(r'\s+')))
          item == 'x' ? -1 : int.parse(item),
      ];

bool _same(List<int> actual, List<int> expected) {
  if (actual.length != expected.length) return false;
  for (var i = 0; i < actual.length; i++) {
    if (actual[i] != expected[i]) return false;
  }
  return true;
}

final class _Results {
  int lines = 0;
  int cases = 0;
  int failures = 0;
  final List<String> details = [];

  void check(
    List<int> codePoints,
    WritingDirection? direction,
    List<int> expectedLevels,
    List<int> expectedOrder,
    String label, {
    int? paragraphLevel,
  }) {
    cases++;
    try {
      final text = String.fromCharCodes(codePoints);
      final paragraph = BidiParagraph.analyze(text, direction: direction);
      final starts = <int>[];
      var offset = 0;
      for (final cp in codePoints) {
        starts.add(offset);
        offset += cp > 0xffff ? 2 : 1;
      }
      final lineLevels = List<int>.filled(text.length, -1);
      for (final run in paragraph.lineRuns(0, text.length)) {
        lineLevels.fillRange(run.start, run.end, run.level);
      }
      final problems = <String>[];
      if (paragraphLevel != null && paragraph.level != paragraphLevel) {
        problems.add('paragraph ${paragraph.level}, expected $paragraphLevel');
      }
      for (var i = 0; i < codePoints.length; i++) {
        final width = codePoints[i] > 0xffff ? 2 : 1;
        for (var unit = 0; unit < width; unit++) {
          if (expectedLevels[i] >= 0 &&
              lineLevels[starts[i] + unit] != expectedLevels[i]) {
            problems.add(
              'levels $lineLevels, expected $expectedLevels by code point',
            );
            break;
          }
        }
        if (problems.isNotEmpty) break;
      }
      final order = paragraph.visualOrder(0, text.length);
      final expectedUnits = <int>[
        for (final i in expectedOrder) ...[
          starts[i],
          if (codePoints[i] > 0xffff) starts[i] + 1,
        ],
      ];
      if (!_same(order, expectedUnits)) {
        problems.add('order $order, expected $expectedUnits');
      }
      if (problems.isNotEmpty) {
        failures++;
        if (details.length < 12) details.add('$label\n${problems.join('\n')}');
      }
    } catch (error, stack) {
      failures++;
      if (details.length < 12) details.add('$label\n$error\n$stack');
    }
  }

  BidiConformanceResult finish() =>
      (lines: lines, cases: cases, failures: failures, details: details);
}

/// Runs both files, or the files named by [args], and reports complete counts.
void main(List<String> args) {
  final paths = args.isEmpty
      ? ['tool/ucd/BidiTest.txt', 'tool/ucd/BidiCharacterTest.txt']
      : args;
  for (final path in paths) {
    final file = File(path);
    final result = path.endsWith('BidiCharacterTest.txt')
        ? runBidiCharacterTest(file)
        : runBidiTest(file);
    stdout.writeln(
      '$path lines ${result.lines}, cases ${result.cases}, '
      'failures ${result.failures}',
    );
    for (final detail in result.details) {
      stdout.writeln(detail);
    }
    if (result.failures != 0) exitCode = 1;
  }
}
