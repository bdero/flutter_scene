// Checks that CachingShaper, cold and warm, matches shaping whole runs for
// every face (word by word where canShapeWordByWord accepts the face, whole
// runs otherwise), over the reference test texts (joined with spaces so
// they split) and sample sentences in every installed system font. Also
// reports how many faces shape word by word.
//
//   dart run tool/check_word_shaping.dart
import 'dart:io';

import 'package:scene_text/scene_text.dart';
// ignore: implementation_imports
import 'package:scene_text/src/shaping/word_shaping.dart';

import 'hb_tests/harness.dart';

const _samples = [
  'The quick brown fox jumps over the lazy dog. Office affinity, fjord!',
  'AVA Tower Wave LTA "quoted" (parens) [brackets] 1,234.56 -- end',
  'Ελληνικά κείμενα και Кириллица тоже работает правильно',
  'مرحبا بالعالم هذا نص عربي للاختبار مع تشكيل: بِسْمِ اللَّهِ',
  'שלום עולם, זה טקסט בעברית עם ניקוד: בְּרֵאשִׁית',
  'यह एक सुंदर वाक्य है जिसे पढ़कर भाषा की मिठास महसूस होती है।',
  'ภาษาไทย เป็น ภาษา ที่ สวยงาม และ มี วรรณยุกต์',
  '汉字 是 世界 上 最 古老 的 文字 之一 ， 日本語 の テキスト も',
  'ខ្មែរ ភាសា မြန်မာ စာ ລາວ ພາສາ ᬩᬮᬶ ཀ་ཁ་ག',
];

void main() {
  final whole = const OpenTypeShaper();
  var faces = 0, safeFaces = 0, compared = 0, cachedHits = 0;
  final failures = <String>[];

  void compare(FontFace face, String label, String text, bool rtl) {
    final shaper = CachingShaper();
    final expected = whole.shape(text, 0, text.length, face, rightToLeft: rtl);
    for (var pass = 0; pass < 2; pass++) {
      final got = shaper.shape(text, 0, text.length, face, rightToLeft: rtl);
      compared++;
      if (pass == 1) cachedHits++;
      final problem = _difference(expected, got);
      if (problem != null && failures.length < 40) {
        failures.add('$label pass $pass: $problem\n    "$text"');
      }
    }
  }

  final seen = <String>{};
  void visit(String path, int index, Iterable<String> texts) {
    final key = '$path#$index';
    if (!seen.add(key)) return;
    final FontFace face;
    try {
      face = FontFace.parse(File(path).readAsBytesSync(), index: index);
    } on Object {
      return;
    }
    faces++;
    if (canShapeWordByWord(face)) safeFaces++;
    for (final text in texts) {
      for (final rtl in [false, true]) {
        compare(face, '${path.split('/').last}#$index', text, rtl);
      }
    }
  }

  // Reference test texts, each joined to itself with spaces.
  final data = Directory('tool/hb_tests');
  for (final file in data.listSync(recursive: true).whereType<File>()) {
    if (!file.path.endsWith('.tests')) continue;
    final (cases, _) = parseTestFile(file.path);
    final byFont = <String, List<String>>{};
    for (final c in cases) {
      if (c.unicodes.isEmpty) continue;
      final t = String.fromCharCodes(c.unicodes);
      byFont
          .putIfAbsent('${c.fontPath}#${c.options.faceIndex}', () => [])
          .add('$t $t  $t ');
    }
    for (final entry in byFont.entries) {
      final hash = entry.key.lastIndexOf('#');
      visit(
        entry.key.substring(0, hash),
        int.parse(entry.key.substring(hash + 1)),
        entry.value.take(200),
      );
    }
  }

  // Every installed system font, with the sample sentences.
  for (final dir in [
    '/System/Library/Fonts',
    '/System/Library/Fonts/Supplemental',
  ]) {
    final directory = Directory(dir);
    if (!directory.existsSync()) continue;
    for (final file in directory.listSync().whereType<File>()) {
      final lower = file.path.toLowerCase();
      if (!lower.endsWith('.ttf') &&
          !lower.endsWith('.otf') &&
          !lower.endsWith('.ttc')) {
        continue;
      }
      int count;
      try {
        count = FontFace.countIn(file.readAsBytesSync());
      } on Object {
        continue;
      }
      for (var i = 0; i < count && i < 8; i++) {
        visit(file.path, i, _samples);
      }
    }
  }

  stdout.writeln(
    'faces $faces, word-by-word $safeFaces, comparisons $compared '
    '($cachedHits from a warm cache), failures ${failures.length}',
  );
  for (final f in failures) {
    stdout.writeln('FAIL $f');
  }
  exitCode = failures.isEmpty ? 0 : 1;
}

String? _difference(ShapedRun a, ShapedRun b) {
  if (a.length != b.length) return 'length ${a.length} vs ${b.length}';
  for (var g = 0; g < a.length; g++) {
    if (a.glyphs[g] != b.glyphs[g] ||
        a.clusters[g] != b.clusters[g] ||
        a.advances[g] != b.advances[g] ||
        a.offsets[g * 2] != b.offsets[g * 2] ||
        a.offsets[g * 2 + 1] != b.offsets[g * 2 + 1]) {
      return 'glyph $g: ${a.glyphs[g]}@${a.clusters[g]}+${a.advances[g]} '
          'vs ${b.glyphs[g]}@${b.clusters[g]}+${b.advances[g]}';
    }
    if (a.unsafeToBreak(g) != b.unsafeToBreak(g)) {
      return 'unsafe to break at glyph $g';
    }
  }
  return null;
}
