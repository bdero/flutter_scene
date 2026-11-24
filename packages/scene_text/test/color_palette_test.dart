import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/color/palette.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:test/test.dart';

import '../tool/paint_trace.dart';
import 'support/color_fixtures.dart';

void main() {
  test('CPAL versions share overlapping color records as unsigned ARGB', () {
    for (final version in [0, 1]) {
      final palettes = PaletteTable.parse(_palette(version));
      expect(palettes.palettes, [
        [0xff123456, 0x80765432],
        [0x80765432, 0x01abcdef],
      ]);
      expect(palettes.resolve(2, 0, 1, 0).argb, 0xff123456);
      expect(palettes.resolve(-1, 0, 1, 0).argb, 0xff123456);
      expect(palettes.resolve(1, 1, 1, 0).argb, 0x01abcdef);
    }
  });

  test('CPAL entries past the available records are truncated', () {
    final data = _palette(0);
    data.data.setUint16(12, 2);
    data.data.setUint16(14, 65535);
    final palettes = PaletteTable.parse(data);
    expect(palettes.palettes, [
      [0x01abcdef],
      <int>[],
    ]);
    final missing = palettes.resolve(1, 4, 0.75, 0xff123456);
    expect(missing.argb, 0);
    expect(missing.foreground, isFalse);
    expect(missing.paletteIndex, 4);
    expect(missing.alpha, 0.75);
  });

  test('paint opacity clamps the resolved byte while retaining its source', () {
    const palettes = PaletteTable.empty();
    final below = palettes.resolve(0, 65535, -0.25, 0x80123456);
    expect(below.argb, 0x00123456);
    expect(below.alpha, -0.25);
    expect(below.paletteIndex, isNull);
    expect(below.foreground, isTrue);
    final above = palettes.resolve(0, 65535, 1.25, 0x80123456);
    expect(above.argb, 0x80123456);
    expect(above.alpha, 1.25);
    final half = palettes.resolve(0, 65535, 0.5, 0xff123456);
    expect(half.argb, 0x80123456);
  });

  test('paint alpha rounding includes float32 addition at a half boundary', () {
    const palettes = PaletteTable.empty();
    final color = palettes.resolve(0, 65535, 0.4999999701976776, 0x01123456);
    expect(color.argb, 0x01123456);
    expect(color.alpha, 0.4999999701976776);
  });

  test('CPAL metadata offset ranges are checked independently', () {
    for (var field = 0; field < 3; field++) {
      final data = _palette(1);
      data.data.setUint32(16 + field * 4, data.length - 1);
      expect(
        () => PaletteTable.parse(data),
        throwsA(isA<FontFormatException>()),
      );
    }
    final emptyMetadata = _palette(1);
    for (var field = 0; field < 3; field++) {
      emptyMetadata.data.setUint32(16 + field * 4, 0);
    }
    expect(PaletteTable.parse(emptyMetadata).palettes, hasLength(2));
  });

  test('all CPAL truncations remain absent through the face API', () {
    for (final kind in ['colrv0', 'colrv1']) {
      final original = base64Decode(
        colorFontBase64['scene_text_color_$kind.ttf']!,
      );
      final file = FontBytes(ByteData.sublistView(original));
      var directory = 0;
      final count = file.u16(4);
      file.check(12, count * 16);
      for (var i = 0; i < count; i++) {
        final at = 12 + i * 16;
        if (file.u32(at) == tagOf('CPAL')) directory = at;
      }
      expect(directory, isNonZero);
      final length = file.u32(directory + 12);
      for (var cut = 0; cut < length; cut++) {
        final truncated = Uint8List.fromList(original);
        ByteData.sublistView(truncated).setUint32(directory + 12, cut);
        final face = FontFace.parse(truncated);
        expect(face.colorPalettes, isEmpty, reason: '$kind length $cut');
        expect(() => face.paintGlyph(2, PaintTracePainter()), returnsNormally);
      }
    }
  });
}

FontBytes _palette(int version) {
  final colors = version == 0 ? 16 : 28;
  final data = ByteData(colors + 12 + (version == 0 ? 0 : 16));
  data.setUint16(0, version);
  data.setUint16(2, 2);
  data.setUint16(4, 2);
  data.setUint16(6, 3);
  data.setUint32(8, colors);
  data.setUint16(12, 0);
  data.setUint16(14, 1);
  data.setUint32(colors, 0x563412ff);
  data.setUint32(colors + 4, 0x32547680);
  data.setUint32(colors + 8, 0xefcdab01);
  if (version != 0) {
    data.setUint32(16, colors + 12);
    data.setUint32(20, colors + 20);
    data.setUint32(24, colors + 24);
  }
  return FontBytes(data);
}
