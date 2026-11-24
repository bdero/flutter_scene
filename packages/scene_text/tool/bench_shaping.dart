// Times OpenTypeShaper on representative text in system fonts, and prints a
// digest of every result so a speed change that alters output shows up.
// Skips fonts that are not installed.
//
//   dart compile exe tool/bench_shaping.dart -o /tmp/bench && /tmp/bench
//   dart run tool/bench_shaping.dart --hb   (also times hb-shape -n)
import 'dart:io';

import 'package:scene_text/scene_text.dart';

const _sentence =
    'Sphinx of black quartz, judge my vow. The five boxing '
    'wizards jump quickly. Pack my box with five dozen liquor jugs! ';

final _cases = <(String, String, String, bool)>[
  (
    'latin 44',
    '/System/Library/Fonts/SFNS.ttf',
    'The quick brown fox jumps over the lazy dog.',
    false,
  ),
  (
    'latin 580',
    '/Users/bdero/projects/flutter/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    _sentence * 5,
    false,
  ),
  (
    'arabic 60',
    '/System/Library/Fonts/SFArabic.ttf',
    'اللغة العربية جميلة وتحتاج إلى تشكيل صحيح في النصوص المكتوبة',
    true,
  ),
  (
    'hebrew 40',
    '/System/Library/Fonts/SFHebrew.ttf',
    'בְּרֵאשִׁית בָּרָא אֱלֹהִים אֵת הַשָּׁמַיִם',
    true,
  ),
  (
    'devanagari 60',
    '/System/Library/Fonts/Kohinoor.ttc',
    'यह एक सुंदर वाक्य है जिसे पढ़कर भाषा की मिठास महसूस होती है।',
    false,
  ),
  (
    'thai 40',
    '/System/Library/Fonts/Supplemental/Ayuthaya.ttf',
    'ภาษาไทยเป็นภาษาที่สวยงามและมีวรรณยุกต์',
    false,
  ),
  (
    'han 40',
    '/System/Library/Fonts/Hiragino Sans GB.ttc',
    '汉字是世界上最古老的文字之一，至今仍在广泛使用。我们每天都会读写很多汉字。',
    false,
  ),
];

void main(List<String> args) {
  final withReference = args.contains('--hb');
  const shaper = OpenTypeShaper();
  var digest = 0;
  for (final (name, path, text, rtl) in _cases) {
    final file = File(path);
    if (!file.existsSync()) {
      stdout.writeln('${name.padRight(14)} skipped, font absent');
      continue;
    }
    final face = FontFace.parse(file.readAsBytesSync());
    ShapedRun run() =>
        shaper.shape(text, 0, text.length, face, rightToLeft: rtl);
    for (var i = 0; i < 300; i++) {
      run();
    }
    // Calls in a batch of about 100 ms, best of five batches.
    final stopwatch = Stopwatch()..start();
    var calls = 0;
    while (stopwatch.elapsedMilliseconds < 100) {
      run();
      calls++;
    }
    var best = double.infinity;
    for (var batch = 0; batch < 5; batch++) {
      stopwatch
        ..reset()
        ..start();
      for (var i = 0; i < calls; i++) {
        run();
      }
      final us = stopwatch.elapsedMicroseconds / calls;
      if (us < best) best = us;
    }
    final result = run();
    var hash = 17;
    for (var g = 0; g < result.length; g++) {
      hash = (hash * 31 + result.glyphs[g]) & 0x3fffffff;
      hash = (hash * 31 + result.clusters[g]) & 0x3fffffff;
      hash = (hash * 31 + result.advances[g].round()) & 0x3fffffff;
      hash = (hash * 31 + result.offsets[g * 2].round()) & 0x3fffffff;
      hash = (hash * 31 + result.offsets[g * 2 + 1].round()) & 0x3fffffff;
    }
    digest = (digest * 31 + hash) & 0x3fffffff;
    var line =
        '${name.padRight(14)} ${best.toStringAsFixed(2).padLeft(9)} us  '
        '${(best * 1000 / text.length).toStringAsFixed(0).padLeft(6)} ns/char  '
        '${result.length} glyphs  hash $hash';
    if (withReference) line += '  hb ${_reference(path, text, rtl)}';
    stdout.writeln(line);
  }
  stdout.writeln('digest $digest');
}

// hb-shape's time per iteration, from two runs of different lengths so
// process startup and font loading cancel.
String _reference(String path, String text, bool rtl) {
  double time(int n) {
    final stopwatch = Stopwatch()..start();
    Process.runSync('hb-shape', [
      path,
      text,
      '-n',
      '$n',
      if (rtl) '--direction=rtl',
      '-o',
      '/dev/null',
    ]);
    return stopwatch.elapsedMicroseconds.toDouble();
  }

  final per = (time(20000) - time(2000)) / 18000;
  return '${per.toStringAsFixed(2)} us';
}
