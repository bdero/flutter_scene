import 'dart:typed_data';

import 'package:scene_text/src/font/cmap.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:test/test.dart';

void main() {
  for (final format in [12, 13]) {
    test('decoded cmap format $format retains ranges and large glyphs', () {
      final map = CharacterMap.parse(FontBytes(_groups(format)))!;
      final expected = {
        -1: 0,
        0x1f: 0,
        0x20: 3,
        0x21: format == 12 ? 4 : 3,
        0x25: format == 12 ? 8 : 3,
        0x26: 0,
        0xffff: 0,
        0x10000: 0xfffffffe,
        0x10001: format == 12 ? 0xffffffff : 0xfffffffe,
        0x10002: format == 12 ? 4294967296 : 0xfffffffe,
        0x10003: 0,
        0x10ffff: 50,
        0x110000: 0,
      };
      for (var repeat = 0; repeat < 2; repeat++) {
        for (final entry in expected.entries) {
          expect(map.glyphOf(entry.key), entry.value);
        }
      }
    });
  }

  test('truncated group data retains readable mappings', () {
    final data = _groups(12);
    for (var length = 48; length < data.lengthInBytes; length++) {
      final map = CharacterMap.parse(
        FontBytes(ByteData.sublistView(data, 0, length)),
      )!;
      expect(map.glyphOf(0x21), 4);
      expect(() => map.glyphOf(0x10ffff), throwsA(isA<FontFormatException>()));
    }
  });

  test('group count cannot allocate beyond available data', () {
    final data = _groups(12)..setUint32(24, 0xffffffff);
    final map = CharacterMap.parse(FontBytes(data))!;
    expect(() => map.glyphOf(0x20), throwsA(isA<FontFormatException>()));
  });
}

ByteData _groups(int format) {
  final data = ByteData(64)
    ..setUint16(2, 1)
    ..setUint16(4, 3)
    ..setUint16(6, 10)
    ..setUint32(8, 12)
    ..setUint16(12, format)
    ..setUint32(16, 52)
    ..setUint32(24, 3);
  const groups = [
    (0x20, 0x25, 3),
    (0x10000, 0x10002, 0xfffffffe),
    (0x10ffff, 0x10ffff, 50),
  ];
  for (var i = 0; i < groups.length; i++) {
    final offset = 28 + i * 12;
    data
      ..setUint32(offset, groups[i].$1)
      ..setUint32(offset + 4, groups[i].$2)
      ..setUint32(offset + 8, groups[i].$3);
  }
  return data;
}
