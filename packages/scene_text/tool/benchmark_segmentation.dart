// Run with dart run tool/benchmark_segmentation.dart.
import 'dart:convert';
import 'dart:io';

import 'package:scene_text/src/unicode/line_break.dart';
import 'package:scene_text/src/unicode/segmentation.dart';

void main() {
  const pattern =
      'Latin words, 123.45 and cafe\u0301. 中文文字日本語 '
      'ภาษาไทยภาษาไทย 👩🏽‍💻 🇺🇸 👨‍👩‍👧‍👦\n';
  final points = pattern.runes.toList();
  final paragraph = String.fromCharCodes([
    for (var i = 0; i < 10000; i++) points[i % points.length],
  ]);
  const warmup = 100;
  const iterations = 300;
  const batches = 5;
  final operations = <String, int Function()>{
    'grapheme': () => graphemeBoundaries(paragraph).length,
    'word': () => wordBoundaries(paragraph).length,
    'sentence': () => sentenceBoundaries(paragraph).length,
    'line': () => lineBreaks(paragraph).length,
  };
  stdout.writeln(
    jsonEncode({
      'code_points': paragraph.runes.length,
      'utf16_units': paragraph.length,
      'warmup_calls': warmup,
      'calls_per_batch': iterations,
      'batches': batches,
    }),
  );
  for (final entry in operations.entries) {
    _measure('mixed', entry.key, entry.value, warmup, iterations, batches);
  }
  for (final count in [5000, 10000, 20000]) {
    final marks = 'a${'\u0308' * count}b';
    final markOperations = <String, int Function()>{
      'grapheme': () => graphemeBoundaries(marks).length,
      'word': () => wordBoundaries(marks).length,
      'sentence': () => sentenceBoundaries(marks).length,
      'line': () => lineBreaks(marks).length,
      'next': () => nextGraphemeBoundary(marks, 0),
      'previous': () => previousGraphemeBoundary(marks, count + 1),
    };
    for (final entry in markOperations.entries) {
      _measure(
        'marks_$count',
        entry.key,
        entry.value,
        warmup,
        iterations,
        batches,
      );
    }
  }
}

void _measure(
  String input,
  String operation,
  int Function() run,
  int warmup,
  int iterations,
  int batches,
) {
  var checksum = 0;
  for (var i = 0; i < warmup; i++) {
    checksum += run();
  }
  final samples = <double>[];
  for (var batch = 0; batch < batches; batch++) {
    final watch = Stopwatch()..start();
    for (var i = 0; i < iterations; i++) {
      checksum += run();
    }
    watch.stop();
    samples.add(watch.elapsedMicroseconds / iterations);
  }
  samples.sort();
  stdout.writeln(
    jsonEncode({
      'input': input,
      'operation': operation,
      'median_microseconds_per_call': samples[batches ~/ 2],
      'microseconds_per_call': samples,
      'result_per_call': run(),
      'checksum': checksum,
    }),
  );
}
