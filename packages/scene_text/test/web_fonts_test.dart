@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:test/test.dart';

import 'support/text_sink.dart';

const _fixtures = 'test/fonts';
final _source = File('$_fixtures/scene_text_test.ttf').readAsBytesSync();

Uint8List _read(String name) => File('$_fixtures/$name').readAsBytesSync();

List<String> _tags(Uint8List bytes, {int index = 0}) {
  final data = FontBytes(ByteData.sublistView(bytes));
  final start = data.u32(0) == tagOf('ttcf') ? data.u32(12 + index * 4) : 0;
  return [
    for (var table = 0; table < data.u16(start + 4); table++)
      tagName(data.u32(start + 12 + table * 16)),
  ];
}

Uint8List _table(FontFace face, String tag) {
  final data = face.tableBytes(tag)!;
  return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

void _compare(
  Uint8List original,
  Uint8List encoded, {
  Set<String> transformed = const {'glyf', 'loca'},
  int index = 0,
}) {
  final decoded = decodeWebFont(encoded);
  final expected = FontFace.parse(original);
  final actual = FontFace.parse(decoded, index: index);
  final transparent = FontFace.parse(encoded, index: index);
  expect(actual.glyphCount, expected.glyphCount);
  expect(actual.familyName, expected.familyName);
  expect(actual.unitsPerEm, expected.unitsPerEm);
  expect(actual.hasOutlines, expected.hasOutlines);
  expect(_tags(decoded, index: index), _tags(original)..sort());
  for (final tag in _tags(original)) {
    if (!transformed.contains(tag)) {
      expect(_table(actual, tag), _table(expected, tag), reason: '$tag bytes');
    }
  }
  for (var glyph = 0; glyph < expected.glyphCount; glyph++) {
    expect(
      actual.advanceOf(glyph),
      expected.advanceOf(glyph),
      reason: 'glyph $glyph advance',
    );
    expect(
      transparent.advanceOf(glyph),
      expected.advanceOf(glyph),
      reason: 'transparent glyph $glyph advance',
    );
    if (expected.hasOutlines) {
      final outline = expected.outline(glyph);
      expect(
        actual.outline(glyph).verbs,
        outline.verbs,
        reason: 'glyph $glyph verbs',
      );
      expect(
        actual.outline(glyph).points,
        outline.points,
        reason: 'glyph $glyph points',
      );
      expect(
        outlineText(actual.outline(glyph)),
        outlineText(outline),
        reason: 'glyph $glyph outline dump',
      );
      expect(
        transparent.outline(glyph).points,
        outline.points,
        reason: 'transparent glyph $glyph outline',
      );
      expect(
        actual.overlaps(glyph),
        expected.overlaps(glyph),
        reason: 'glyph $glyph overlap',
      );
    }
  }
}

Uint8List _u32(Uint8List original, int offset, int value) {
  final bytes = Uint8List.fromList(original);
  ByteData.sublistView(bytes).setUint32(offset, value);
  return bytes;
}

void main([List<String> arguments = const []]) {
  if (arguments.length == 2 && arguments.first == '--benchmark') {
    final encoded = File(arguments[1]).readAsBytesSync();
    var bytes = 0;
    for (var iteration = 0; iteration < 10; iteration++) {
      bytes += decodeWebFont(encoded).length;
    }
    final watch = Stopwatch()..start();
    for (var iteration = 0; iteration < 100; iteration++) {
      bytes += decodeWebFont(encoded).length;
    }
    watch.stop();
    stdout.writeln(
      '100 decodes, ${watch.elapsedMicroseconds} microseconds total, '
      '${watch.elapsedMicroseconds / 100} microseconds per decode, '
      '$bytes output bytes including 10 warmups',
    );
    return;
  }
  test('plain sfnt and collection input retain their bytes', () {
    expect(identical(decodeWebFont(_source), _source), isTrue);
    final collection = decodeWebFont(_read('scene_text_collection.woff2'));
    expect(identical(decodeWebFont(collection), collection), isTrue);
  });

  for (final variant in ['.woff', '.woff2', '_hmtx.woff2', '_null.woff2']) {
    test(
      'synthetic $variant preserves all glyphs and untransformed tables',
      () {
        final encoded = _read('scene_text_test$variant');
        expect(FontFace.countIn(encoded), 1);
        _compare(
          _source,
          encoded,
          transformed: variant == '.woff' || variant == '_null.woff2'
              ? const {}
              : const {'glyf', 'loca'},
        );
      },
    );
  }

  test('WOFF has raw and compressed tables and ignores original checksums', () {
    final encoded = _read('scene_text_test.woff');
    final data = FontBytes(ByteData.sublistView(encoded));
    var raw = 0;
    var compressed = 0;
    for (var i = 0; i < data.u16(12); i++) {
      final entry = 44 + i * 20;
      if (data.u32(entry + 8) == data.u32(entry + 12)) {
        raw++;
      } else {
        compressed++;
      }
    }
    expect(raw, greaterThan(0));
    expect(compressed, greaterThan(0));
    _compare(_source, _u32(encoded, 60, 0), transformed: const {});
  });

  test('metadata and private blocks are ignored', () {
    for (final suffix in ['.woff', '.woff2']) {
      final original = _read('scene_text_test$suffix');
      final bytes = Uint8List(original.length + 8)..setAll(0, original);
      final header = ByteData.sublistView(bytes);
      final metadata = suffix == '.woff' ? 24 : 28;
      header
        ..setUint32(8, bytes.length)
        ..setUint32(metadata, original.length)
        ..setUint32(metadata + 4, 4)
        ..setUint32(metadata + 8, 1)
        ..setUint32(metadata + 12, original.length + 4)
        ..setUint32(metadata + 16, 4);
      _compare(
        _source,
        bytes,
        transformed: suffix == '.woff' ? const {} : const {'glyf', 'loca'},
      );
    }
  });

  test(
    'sfnt directories use sorted tags, aligned offsets and search fields',
    () {
      for (final name in ['scene_text_test.woff', 'scene_text_test.woff2']) {
        final decoded = decodeWebFont(_read(name));
        final data = FontBytes(ByteData.sublistView(decoded));
        final count = data.u16(4);
        var power = 1;
        var selector = 0;
        while (power * 2 <= count) {
          power *= 2;
          selector++;
        }
        expect(data.u16(6), power * 16);
        expect(data.u16(8), selector);
        expect(data.u16(10), count * 16 - power * 16);
        expect(_tags(decoded), _tags(decoded)..sort());
        for (var i = 0; i < count; i++) {
          final entry = 12 + i * 16;
          expect(data.u32(entry + 8) % 4, 0);
          expect(
            data.u32(entry + 8) + data.u32(entry + 12),
            lessThanOrEqualTo(decoded.length),
          );
        }
      }
    },
  );

  for (final name in [
    'scene_text_collection.woff2',
    'scene_text_collection_v2.woff2',
  ]) {
    test('$name restores two faces with shared tables', () {
      final encoded = _read(name);
      expect(FontFace.countIn(encoded), 2);
      for (var index = 0; index < 2; index++) {
        _compare(_source, encoded, index: index);
      }
      final decoded = decodeWebFont(encoded);
      final data = FontBytes(ByteData.sublistView(decoded));
      final first = data.u32(12);
      final second = data.u32(16);
      for (var table = 0; table < data.u16(first + 4); table++) {
        expect(
          data.u32(first + 20 + table * 16),
          data.u32(second + 20 + table * 16),
        );
      }
    });
  }

  for (final suffix in ['', '_hmtx_only', '_hmtx_1', '_hmtx_2']) {
    test('edge$suffix preserves long loca, overlap and omitted bearings', () {
      final original = decodeWebFont(_read('scene_text_edge.woff'));
      final encoded = _read('scene_text_edge$suffix.woff2');
      _compare(
        original,
        encoded,
        transformed: suffix == '_hmtx_only' ? const {} : const {'glyf', 'loca'},
      );
      final face = FontFace.parse(encoded);
      expect(FontBytes(face.tableBytes('head')!).i16(50), 1);
      expect(face.overlaps(0), isTrue);
      expect(face.hasTable('TEST'), isTrue);
      expect(face.advanceOf(10), 600);
      final glyphs = FontBytes(face.tableBytes('glyf')!);
      final locations = FontBytes(face.tableBytes('loca')!);
      final simple = locations.u32(0);
      final instructionLength = simple + 10 + glyphs.i16(simple) * 2;
      expect(glyphs.u16(instructionLength), 3);
      expect(
        [for (var i = 0; i < 3; i++) glyphs.u8(instructionLength + 2 + i)],
        [0xb0, 0, 0x2f],
      );
      final composite = locations.u32(7 * 4);
      var component = composite + 10;
      var flags = 0;
      do {
        flags = glyphs.u16(component);
        component += 4 + (flags & 1 != 0 ? 4 : 2);
        component += flags & 8 != 0
            ? 2
            : flags & 64 != 0
            ? 4
            : flags & 128 != 0
            ? 8
            : 0;
      } while (flags & 32 != 0);
      expect(flags & 256, 256);
      expect(glyphs.u16(component), 3);
      expect(
        [for (var i = 0; i < 3; i++) glyphs.u8(component + 2 + i)],
        [0xb0, 0, 0x2f],
      );
    });
  }

  test('malformed headers and table sizes throw FontFormatException', () {
    final woff = _read('scene_text_test.woff');
    final woff2 = _read('scene_text_test.woff2');
    for (final bytes in [
      _u32(woff, 8, woff.length + 1),
      _u32(woff, 16, 256 * 1024 * 1024 + 1),
      _u32(woff, 48, woff.length),
      _u32(woff, 52, 0xffffffff),
      _u32(woff2, 8, woff2.length + 1),
      _u32(woff2, 16, 256 * 1024 * 1024 + 1),
      _u32(woff2, 20, woff2.length),
      Uint8List.sublistView(woff, 0, 43),
      Uint8List.sublistView(woff2, 0, 47),
    ]) {
      expect(() => decodeWebFont(bytes), throwsA(isA<FontFormatException>()));
    }
  });

  test('WOFF rejects unfinished and reserved DEFLATE blocks', () {
    final encoded = Uint8List(76);
    ByteData.sublistView(encoded)
      ..setUint32(0, tagOf('wOFF'))
      ..setUint32(4, 0x00010000)
      ..setUint32(8, encoded.length)
      ..setUint16(12, 1)
      ..setUint32(16, 128)
      ..setUint32(44, tagOf('TEST'))
      ..setUint32(48, 64)
      ..setUint32(52, 12)
      ..setUint32(56, 100);
    encoded.setAll(64, [
      0x78,
      0x9c,
      0x63,
      0x60,
      0xa0,
      0x3d,
      0,
      0,
      0,
      0x64,
      0,
      1,
    ]);
    final decoded = decodeWebFont(encoded);
    expect(_tags(decoded), ['TEST']);
    expect(Uint8List.sublistView(decoded, 28), Uint8List(100));
    final unfinished = Uint8List.fromList(encoded)..[66] &= 0xfe;
    final reserved = Uint8List.fromList(encoded)..[66] |= 6;
    for (final malformed in [unfinished, reserved]) {
      expect(
        () => decodeWebFont(malformed),
        throwsA(isA<FontFormatException>()),
      );
    }
  });

  test('WOFF2 rejects invalid UIntBase128 and transform versions', () {
    final encoded = _read('scene_text_test.woff2');
    final leadingZero = Uint8List.fromList(encoded)..[49] = 0x80;
    final overflow = Uint8List.fromList(encoded)
      ..setRange(49, 54, [0x90, 0x80, 0x80, 0x80, 0]);
    final overlong = Uint8List.fromList(encoded)
      ..setRange(49, 55, [0x81, 0x80, 0x80, 0x80, 0x80, 0]);
    final unknownTransform = Uint8List.fromList(encoded)..[48] |= 0x40;
    for (final malformed in [
      leadingZero,
      overflow,
      overlong,
      unknownTransform,
    ]) {
      expect(
        () => decodeWebFont(malformed),
        throwsA(isA<FontFormatException>()),
      );
    }
  });

  final fixtures =
      Directory(_fixtures)
          .listSync()
          .whereType<File>()
          .where(
            (file) =>
                file.path.endsWith('.woff') || file.path.endsWith('.woff2'),
          )
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in fixtures) {
    final name = file.uri.pathSegments.last;
    test('$name tolerates 2000 corrupted copies', () {
      final random = math.Random(23);
      final original = file.readAsBytesSync();
      var accepted = 0;
      for (var trial = 0; trial < 2000; trial++) {
        final bytes = Uint8List.fromList(original);
        final edits = 1 + random.nextInt(8);
        for (var edit = 0; edit < edits; edit++) {
          bytes[random.nextInt(bytes.length)] = random.nextInt(256);
        }
        final corrupted = random.nextInt(10) == 0
            ? Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length))
            : bytes;
        try {
          final face = FontFace.parse(corrupted);
          for (var glyph = 0; glyph < face.glyphCount; glyph++) {
            face.outline(glyph);
            face.advanceOf(glyph);
          }
          accepted++;
        } on FontFormatException {
          // Malformed containers and outlines are rejected.
        }
      }
      expect(accepted, greaterThan(0));
      stdout.writeln('$name, 2000 mutations, $accepted parsed');
    }, timeout: const Timeout(Duration(minutes: 3)));
  }

  final systemDirectory = Platform.environment['SCENE_TEXT_WEB_FONTS'];
  final home = Platform.environment['HOME'] ?? '';
  final sources = {
    'Roboto-Regular':
        '$home/projects/flutter/flutter/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf',
    'Georgia': '/System/Library/Fonts/Supplemental/Georgia.ttf',
    'SFNS': '/System/Library/Fonts/SFNS.ttf',
    'STIXGeneral': '/System/Library/Fonts/Supplemental/STIXGeneral.otf',
  };
  for (final source in sources.entries) {
    for (final suffix in ['.woff', '.woff2', '_hmtx.woff2']) {
      final original = File(source.value);
      final encoded = File('${systemDirectory ?? ''}/${source.key}$suffix');
      final skip = !original.existsSync()
          ? 'System font is absent'
          : systemDirectory == null || !encoded.existsSync()
          ? 'Run tool/make_web_fonts.py and set SCENE_TEXT_WEB_FONTS'
          : false;
      test(
        '${source.key}$suffix matches every glyph and untransformed table',
        () {
          _compare(
            original.readAsBytesSync(),
            encoded.readAsBytesSync(),
            transformed: suffix == '.woff' ? const {} : const {'glyf', 'loca'},
          );
          final face = FontFace.parse(original.readAsBytesSync());
          stdout.writeln(
            '${source.key}$suffix, ${face.glyphCount} glyphs, '
            '${_tags(original.readAsBytesSync()).length} tables',
          );
        },
        skip: skip,
        timeout: const Timeout(Duration(minutes: 3)),
      );
    }
  }
}
