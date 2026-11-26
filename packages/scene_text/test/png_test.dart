import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/color/bitmap.dart';
import 'package:test/test.dart';

import 'support/color_fixtures.dart';

// A PNG of one IHDR, optional PLTE and tRNS, and the rows zlib-compressed
// as one IDAT; each row is prefixed with filter 0.
Uint8List _png(
  int width,
  int height,
  int depth,
  int type,
  List<List<int>> rows, {
  List<int>? palette,
  List<int>? transparency,
  bool truncate = false,
}) {
  final out = BytesBuilder()..add([137, 80, 78, 71, 13, 10, 26, 10]);
  void chunk(String tag, List<int> body) {
    final length = ByteData(4)..setUint32(0, body.length);
    out
      ..add(length.buffer.asUint8List())
      ..add(ascii.encode(tag))
      ..add(body)
      ..add([0, 0, 0, 0]); // CRCs are not checked.
  }

  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, depth)
    ..setUint8(9, type);
  chunk('IHDR', header.buffer.asUint8List());
  if (palette != null) chunk('PLTE', palette);
  if (transparency != null) chunk('tRNS', transparency);
  final raw = [
    for (final row in rows) ...[0, ...row],
  ];
  final data = const ZLibEncoder().encodeBytes(raw);
  chunk('IDAT', truncate ? data.sublist(0, data.length ~/ 2) : data);
  chunk('IEND', const []);
  return out.toBytes();
}

void main() {
  test('decodes eight-bit RGBA', () {
    final pixels = decodePng(
      _png(2, 2, 8, 6, [
        [255, 0, 0, 255, 0, 255, 0, 128],
        [0, 0, 255, 0, 10, 20, 30, 40],
      ]),
    )!;
    expect([pixels.width, pixels.height], [2, 2]);
    const red = [255, 0, 0, 255], green = [0, 255, 0, 128];
    const blue = [0, 0, 255, 0], other = [10, 20, 30, 40];
    expect(pixels.rgba, [...red, ...green, ...blue, ...other]);
  });

  test('decodes palettes with transparency and low bit depths', () {
    // Two-bit indices 0, 1, 2 and 1, packed high bits first.
    final pixels = decodePng(
      _png(
        4,
        1,
        2,
        3,
        [
          [0x19],
        ],
        palette: [10, 20, 30, 40, 50, 60, 70, 80, 90],
        transparency: [0, 128],
      ),
    )!;
    expect(pixels.rgba, [
      10, 20, 30, 0, //
      40, 50, 60, 128,
      70, 80, 90, 255,
      40, 50, 60, 128,
    ]);
    // One-bit gray scales to 0 and 255.
    final gray = decodePng(
      _png(3, 1, 1, 0, [
        [0xa0],
      ]),
    )!;
    expect(gray.rgba, [255, 255, 255, 255, 0, 0, 0, 255, 255, 255, 255, 255]);
  });

  test('rejects malformed and oversized images', () {
    final good = _png(1, 1, 8, 6, [
      [1, 2, 3, 4],
    ]);
    expect(decodePng(good), isNotNull);
    expect(decodePng(Uint8List.fromList([0, ...good.skip(1)])), isNull);
    expect(decodePng(good.sublist(0, 30)), isNull);
    expect(
      decodePng(
        _png(1, 1, 8, 6, [
          [1, 2, 3, 4],
        ], truncate: true),
      ),
      isNull,
    );
    // Bit depth 3 does not exist.
    expect(
      decodePng(
        _png(1, 1, 3, 0, [
          [0],
        ]),
      ),
      isNull,
    );
    // Larger than kMaxPngPixels, refused before inflating.
    expect(
      decodePng(
        _png(1 << 16, 1 << 16, 8, 6, [
          [0, 0, 0, 0],
        ]),
      ),
      isNull,
    );
  });

  test("decodes an sbix glyph's image", () {
    final face = FontFace.parse(
      base64Decode(colorFontBase64['scene_text_color_sbix.ttf']!),
    );
    // The generator paints the 20 ppem strike's glyph 1 in (40, 20, 90).
    final image = BitmapTables(face).sbixImage(1, 20)!;
    final pixels = image.decode()!;
    expect([pixels.width, pixels.height], [image.width, image.height]);
    for (var p = 0; p < pixels.width * pixels.height; p++) {
      expect(pixels.rgba.sublist(p * 4, p * 4 + 4), [40, 20, 90, 255]);
    }
  });
}
