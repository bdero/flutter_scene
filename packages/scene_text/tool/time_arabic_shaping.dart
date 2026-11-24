// Measures a warmed Arabic shaping plan using the system Arabic font.
// Run with dart run tool/time_arabic_shaping.dart.
import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/shaping/engine/engine.dart';

void main() {
  final file = File('/System/Library/Fonts/SFArabic.ttf');
  if (!file.existsSync()) {
    stdout.writeln('Skipped, SFArabic.ttf is absent');
    return;
  }
  final font = ShapingFont(FontFace.parse(file.readAsBytesSync()));
  const text = 'اللغة العربية جميلة وتحتاج إلى تشكيل صحيح في النصوص المكتوبة';
  const iterations = 10000;
  void run() {
    final buffer = ShapingBuffer()..addUtf16(text);
    shape(font, buffer);
  }

  for (var i = 0; i < 1000; i++) {
    run();
  }
  final watch = Stopwatch()..start();
  for (var i = 0; i < iterations; i++) {
    run();
  }
  watch.stop();
  stdout.writeln(
    'SFArabic ${text.runes.length} characters, 1000 warmup calls, '
    '$iterations measured calls, ${watch.elapsedMicroseconds} us total, '
    '${watch.elapsedMicroseconds / iterations} us per call',
  );
}
