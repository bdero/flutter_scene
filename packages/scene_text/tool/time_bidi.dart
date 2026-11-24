// Measures paragraph analysis and fifty 40-character line layouts.
// Run with dart run tool/time_bidi.dart.
import 'dart:io';

import 'package:scene_text/src/unicode/bidi.dart';

void main() {
  const phrase = 'Scene text العربية 123 (مرحبا) English [العالم] ';
  final text = (phrase * (2000 ~/ phrase.length + 1)).substring(0, 2000);
  const warmup = 1000;
  const iterations = 5000;
  var runCount = 0;
  void run() {
    final paragraph = BidiParagraph.analyze(text);
    var count = 0;
    for (var start = 0; start < text.length; start += 40) {
      count += paragraph.lineRuns(start, start + 40).length;
    }
    runCount = count;
  }

  for (var i = 0; i < warmup; i++) {
    run();
  }
  final watch = Stopwatch()..start();
  for (var i = 0; i < iterations; i++) {
    run();
  }
  watch.stop();
  stdout.writeln(
    '${text.length} UTF-16 code units, ${text.runes.length} characters, '
    '50 lines, $runCount runs, $warmup warmup calls, '
    '$iterations measured calls, ${watch.elapsedMicroseconds} us total, '
    '${watch.elapsedMicroseconds / iterations} us per call',
  );
}
