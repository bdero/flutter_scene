// Measures warmed Devanagari shaping with a system font.
// Run with dart run tool/time_indic_shaping.dart.
import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/shaping/engine/engine.dart';

void main() {
  final candidates = [
    File('/System/Library/Fonts/Supplemental/DevanagariMT.ttc'),
    File('/System/Library/Fonts/Kohinoor.ttc'),
  ];
  (File, FontFace)? selected;
  for (final file in candidates) {
    if (!file.existsSync()) continue;
    final face = FontFace.parse(file.readAsBytesSync());
    if (!face.hasTable('GSUB')) continue;
    selected = (file, face);
    break;
  }
  if (selected == null) {
    stdout.writeln('Skipped, no supported Devanagari system font is present');
    return;
  }
  final (file, face) = selected;
  final font = ShapingFont(face);
  const text = 'यह एक सुंदर वाक्य है जिसे पढ़कर भाषा की मिठास महसूस होती है।';
  const warmup = 1000;
  const iterations = 10000;
  if (text.runes.length != 60) {
    throw StateError('The timing sentence must contain 60 code points');
  }
  var glyphCount = 0;
  void run() {
    final buffer = ShapingBuffer()..addUtf16(text);
    shape(font, buffer);
    glyphCount = buffer.info.length;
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
    '${file.path}, ${text.runes.length} characters, $glyphCount glyphs, '
    '$warmup warmup calls, $iterations measured calls, '
    '${watch.elapsedMicroseconds} us total, '
    '${watch.elapsedMicroseconds / iterations} us per call',
  );
}
