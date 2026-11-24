@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/shaping/engine/engine.dart';
import 'package:test/test.dart';

import '../tool/hb_tests/engine_adapter.dart';
import '../tool/hb_tests/harness.dart';

void main() {
  group('feature syntax', () {
    const end = ShapingFeature.globalEnd;
    final cases = <String, (String, int, int, int)>{
      'kern': ('kern', 1, 0, end),
      '+kern': ('kern', 1, 0, end),
      '-kern': ('kern', 0, 0, end),
      'kern=0': ('kern', 0, 0, end),
      'kern=1': ('kern', 1, 0, end),
      'aalt=2': ('aalt', 2, 0, end),
      'kern[]': ('kern', 1, 0, end),
      'kern[:]': ('kern', 1, 0, end),
      'kern[5:]': ('kern', 1, 5, end),
      'kern[:5]': ('kern', 1, 0, 5),
      'kern[3:5]': ('kern', 1, 3, 5),
      'kern[3]': ('kern', 1, 3, 4),
      'aalt[3:5]=2': ('aalt', 2, 3, 5),
      '"kern"': ('kern', 1, 0, end),
      '"kern" on': ('kern', 1, 0, end),
      "'kern' off": ('kern', 0, 0, end),
      '"aalt" 2': ('aalt', 2, 0, end),
      ' kern [ 3 : 5 ] = 0 ': ('kern', 0, 3, 5),
      'kern[3;5]': ('kern', 1, 3, 5),
    };
    for (final entry in cases.entries) {
      test(entry.key, () {
        final f = ShapingFeature.parse(entry.key);
        expect((f.tag, f.value, f.start, f.end), entry.value);
      });
    }
    test('rejects invalid tags and values', () {
      for (final value in [
        '',
        'abcde',
        'kern=no',
        'kern[',
        'kern=4294967296',
      ]) {
        expect(() => ShapingFeature.parse(value), throwsFormatException);
      }
    });
  });

  test('parses direction, script aliases and language', () {
    expect(parseDirection('Left-to-right'), ShapingDirection.ltr);
    expect(parseDirection('rtl'), ShapingDirection.rtl);
    expect(parseDirection('TTB'), ShapingDirection.ttb);
    expect(parseDirection('bottom'), ShapingDirection.btt);
    expect(parseDirection('unknown'), ShapingDirection.invalid);
    expect(parseScriptTag('lAtN'), 'Latn');
    expect(parseScriptTag('hans'), 'Hani');
    expect(parseScriptTag('jamo'), 'Hang');
    expect(parseScriptTag('Qaai'), 'Qaai');
    expect(parseScriptTag(''), isNull);
    expect(parseLanguage('EN_us.UTF-8'), 'en-us');
    expect(parseLanguage('zh_Hant_HK'), 'zh-hant-hk');
  });

  test('guesses properties after common and inherited characters', () {
    final buffer = ShapingBuffer()..addUtf16(' .\u0301A');
    buffer.guessSegmentProperties();
    expect(buffer.script, 'Latn');
    expect(buffer.direction, ShapingDirection.ltr);
    final arabic = ShapingBuffer()..addUtf16(' \u0627');
    arabic.guessSegmentProperties();
    expect(arabic.script, 'Arab');
    expect(arabic.direction, ShapingDirection.rtl);
    final explicit = ShapingBuffer()
      ..addUtf16('A')
      ..direction = ShapingDirection.ttb
      ..script = 'Grek'
      ..language = 'el';
    explicit.guessSegmentProperties();
    expect(
      (explicit.direction, explicit.script, explicit.language),
      (ShapingDirection.ttb, 'Grek', 'el'),
    );
  });

  test('retains context and source cluster units', () {
    final codepoints = ShapingBuffer()
      ..addCodePoints([0x41, 0x1f600, 0x56], itemOffset: 1, itemLength: 1);
    expect(codepoints.info.map((g) => g.cluster), [1]);
    expect(codepoints.context, [
      [0x41],
      [0x56],
    ]);
    final utf16 = ShapingBuffer()..addUtf16('A😀V');
    expect(utf16.info.map((g) => g.cluster), [0, 1, 3]);
  });

  final face = FontFace.parse(
    File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
  );
  test('bounds shaping work on mutated synthetic fonts', () {
    final original = File('test/fonts/scene_text_test.ttf').readAsBytesSync();
    final random = math.Random(739);
    var shaped = 0;
    for (var trial = 0; trial < 500; trial++) {
      final bytes = Uint8List.fromList(original);
      for (var edit = 0; edit < 1 + trial % 4; edit++) {
        bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      }
      final FontFace mutated;
      try {
        mutated = FontFace.parse(bytes);
      } on FontFormatException {
        continue;
      }
      final buffer = ShapingBuffer()..addUtf16('AV\u0308ATo');
      try {
        shape(ShapingFont(mutated), buffer);
        expect(buffer.pos.length, buffer.info.length);
        shaped++;
      } on ShapingNotSupported {
        // Corruption can introduce a script or table requiring another shaper.
      }
    }
    expect(shaped, greaterThan(0));
  });
  test('applies synthetic font kerning and feature ranges', () {
    final font = ShapingFont(face);
    final normal = ShapingBuffer()..addUtf16('AVATo TA');
    shape(font, normal);
    expect(normal.info.map((g) => g.glyph), [2, 3, 2, 4, 5, 1, 4, 2]);
    expect(normal.pos.map((p) => p.xAdvance), [
      520,
      530,
      600,
      550,
      600,
      250,
      550,
      600,
    ]);
    final range = ShapingBuffer()..addUtf16('AVA');
    shape(font, range, features: [ShapingFeature.parse('kern[0]=0')]);
    expect(range.pos.map((p) => p.xAdvance), [600, 530, 600]);
  });

  for (var level = 0; level <= 3; level++) {
    test('cluster level $level on a synthetic font', () {
      final buffer = ShapingBuffer()
        ..addUtf16('A\u0308V')
        ..clusterLevel = level;
      shape(ShapingFont(face), buffer);
      expect(
        buffer.info.map((g) => g.cluster),
        level == 0 || level == 3 ? [0, 0, 2] : [0, 1, 2],
      );
      expect(buffer.pos.length, buffer.info.length);
    });
  }

  test('retains Arabic joining boundaries without presentation glyphs', () {
    final buffer = ShapingBuffer()
      ..addCodePoints([0x0628, 0x0628, 0x0628])
      ..clusterLevel = 1
      ..flags =
          ShapingBuffer.flagProduceUnsafeToConcat |
          ShapingBuffer.flagProduceSafeToInsertTatweel;
    shape(ShapingFont(face), buffer);
    expect(buffer.info.map((g) => g.glyph), [0, 0, 0]);
    expect(buffer.info.map((g) => g.cluster), [2, 1, 0]);
    expect(buffer.info.map((g) => g.mask), [7, 7, 2]);
    expect(buffer.pos.map((p) => p.xAdvance), [500, 500, 500]);
  });

  test('positions Hebrew marks without Hebrew glyphs or layout', () {
    final buffer = ShapingBuffer()
      ..addCodePoints([0x05d0, 0x05b7, 0x05bc])
      ..clusterLevel = 1;
    shape(ShapingFont(face), buffer);
    expect(buffer.info.map((g) => g.glyph), [0, 0, 0]);
    expect(buffer.info.map((g) => g.cluster), [1, 1, 0]);
    expect(buffer.info.map((g) => g.mask), [1, 1, 0]);
    expect(buffer.pos.map((p) => p.xAdvance), [0, 0, 500]);
    expect(buffer.pos.map((p) => p.yOffset), [-762, 0, 0]);
  });

  for (final (name, offset) in [('Thai', 0), ('Lao', 0x80)]) {
    for (final level in [0, 1]) {
      test('$name sara am reorders without glyphs at cluster level $level', () {
        final buffer = ShapingBuffer()
          ..addCodePoints([0x0e01 + offset, 0x0e48 + offset, 0x0e33 + offset])
          ..clusterLevel = level;
        shape(ShapingFont(face), buffer);
        expect(buffer.info.map((g) => g.codepoint), [
          0x0e01 + offset,
          0x0e4d + offset,
          0x0e48 + offset,
          0x0e32 + offset,
        ]);
        expect(buffer.info.map((g) => g.glyph), [0, 0, 0, 0]);
        expect(
          buffer.info.map((g) => g.cluster),
          level == 0 ? [0, 0, 0, 0] : [0, 1, 1, 1],
        );
        expect(
          buffer.info.map((g) => g.mask),
          level == 0 ? [0, 0, 0, 0] : [0, 1, 1, 1],
        );
        expect(buffer.pos.map((p) => p.xAdvance), [500, 0, 0, 500]);
      });
    }
  }

  for (final level in [0, 1]) {
    test('Hangul jamo boundaries without glyphs at cluster level $level', () {
      final buffer = ShapingBuffer()
        ..addCodePoints([0x1100, 0x1161, 0x11a8])
        ..clusterLevel = level;
      shape(ShapingFont(face), buffer);
      expect(buffer.info.map((g) => g.glyph), [0, 0, 0]);
      expect(
        buffer.info.map((g) => g.cluster),
        level == 0 ? [0, 0, 0] : [0, 1, 2],
      );
      expect(
        buffer.info.map((g) => g.mask),
        level == 0 ? [0, 0, 0] : [0, 1, 1],
      );
      expect(buffer.pos.map((p) => p.xAdvance), [500, 500, 500]);
    });
  }

  test('Hangul tone moves before a syllable and retains its advance', () {
    final buffer = ShapingBuffer()
      ..addCodePoints([0x1100, 0x1161, 0x11a8, 0x302e])
      ..clusterLevel = 1;
    shape(ShapingFont(face), buffer);
    expect(buffer.info.map((g) => g.codepoint), [
      0x302e,
      0x1100,
      0x1161,
      0x11a8,
    ]);
    expect(buffer.info.map((g) => g.cluster), [0, 0, 0, 0]);
    expect(buffer.pos.map((p) => p.xAdvance), [500, 500, 500, 500]);
  });

  test('isolated Hangul tone survives an absent dotted circle', () {
    final buffer = ShapingBuffer()..addCodePoints([0x302e]);
    shape(ShapingFont(face), buffer);
    expect(buffer.info.map((g) => g.codepoint), [0x302e]);
    expect(buffer.pos.map((p) => p.xAdvance), [500]);
  });

  final data = Directory('tool/hb_tests/data');
  for (final name in [
    'simple.tests',
    'context-matching.tests',
    'mark-attachment.tests',
    'cluster.tests',
  ]) {
    test('reference $name', () {
      final paths = data
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('/$name'))
          .toList();
      expect(paths, isNotEmpty);
      final adapter = EngineAdapter();
      for (final file in paths) {
        final (cases, _) = parseTestFile(file.path);
        adapter.prepare(cases);
        for (final c in cases) {
          final result = runCase(c, adapter);
          expect(
            result.outcome,
            isNot(Outcome.fail),
            reason:
                '${c.location}\nexpected ${c.expected}\nactual ${result.got}',
          );
        }
      }
    }, skip: data.existsSync() ? false : 'reference data is absent');
  }

  final scriptPatterns = {
    'arabic-*.tests': RegExp(r'^arabic-.*\.tests$'),
    'hebrew-diacritics.tests': RegExp(r'^hebrew-diacritics\.tests$'),
    'sara-am.tests': RegExp(r'^sara-am\.tests$'),
    'hangul-*.tests': RegExp(r'^hangul-.*\.tests$'),
  };
  for (final entry in scriptPatterns.entries) {
    final paths = data.existsSync()
        ? (data
              .listSync(recursive: true)
              .whereType<File>()
              .where((file) => entry.value.hasMatch(file.uri.pathSegments.last))
              .toList()
            ..sort((a, b) => a.path.compareTo(b.path)))
        : <File>[];
    test('script reference ${entry.key}', () {
      final adapter = EngineAdapter();
      for (final file in paths) {
        final (cases, _) = parseTestFile(file.path);
        expect(cases, isNotEmpty);
        adapter.prepare(cases);
        for (final c in cases) {
          final result = runCase(c, adapter);
          expect(
            result.outcome,
            Outcome.pass,
            reason:
                '${c.location}\nexpected ${c.expected}\nactual ${result.got}'
                '\n${result.reason}',
          );
        }
      }
    }, skip: paths.isEmpty ? 'reference data is absent' : false);
  }
}
