// Times TextLayout on a paragraph, cold (a fresh word cache each time),
// warm (re-laid out at a new width with the shared cache) and uncached
// (whole runs through OpenTypeShaper). Skips fonts that are not installed.
//
//   dart compile exe tool/bench_layout.dart -o /tmp/bl && /tmp/bl
import 'dart:io';

import 'package:scene_text/scene_text.dart';

const _cases = [
  (
    'latin',
    '/Users/bdero/projects/flutter/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    'Sphinx of black quartz, judge my vow. The five boxing wizards jump '
        'quickly. Pack my box with five dozen liquor jugs! How vexingly '
        'quick daft zebras jump. The job requires extra pluck and zeal from '
        'every young wage earner. ',
  ),
  (
    'arabic',
    '/System/Library/Fonts/SFArabic.ttf',
    'اللغة العربية جميلة وتحتاج إلى تشكيل صحيح في النصوص المكتوبة. '
        'يكتب الناس الرسائل والكتب والمقالات كل يوم بهذه اللغة الغنية. ',
  ),
];

void main() {
  for (final (name, path, sentence) in _cases) {
    if (!File(path).existsSync()) {
      stdout.writeln('$name skipped, font absent');
      continue;
    }
    final fonts = FontCollection()..add(File(path).readAsBytesSync());
    final text = sentence * 4;
    final style = const TextRunStyle(size: 16);
    double time(TextShaper Function() shaper, {required bool vary}) {
      var width = 300.0;
      void run() {
        TextLayout(
          fonts,
          [StyledText(text, style)],
          maxWidth: width,
          shaper: shaper(),
        );
        if (vary) width = width >= 600 ? 300 : width + 7;
      }

      for (var i = 0; i < 50; i++) {
        run();
      }
      final stopwatch = Stopwatch()..start();
      var calls = 0;
      while (stopwatch.elapsedMilliseconds < 300) {
        run();
        calls++;
      }
      return stopwatch.elapsedMicroseconds / calls;
    }

    const whole = OpenTypeShaper();
    final shared = CachingShaper();
    final uncached = time(() => whole, vary: true);
    final cold = time(CachingShaper.new, vary: true);
    final warm = time(() => shared, vary: true);
    stdout.writeln(
      '${name.padRight(7)} ${text.length} chars  uncached '
      '${uncached.toStringAsFixed(0)} us  cold ${cold.toStringAsFixed(0)} us  '
      'warm ${warm.toStringAsFixed(0)} us',
    );
  }
}
