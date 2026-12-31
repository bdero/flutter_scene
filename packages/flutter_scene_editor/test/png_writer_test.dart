// Covers the frame PNG encoder: a file Flutter's own decoder reads back to
// the same pixels, with straight alpha recovered from premultiplied input.
@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene_editor/flutter_scene_editor.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Uint8List gradient(int width, int height) {
    final rgba = Uint8List(width * height * 4);
    for (var y = 0; y < height; y++) {
      for (var x = 0; x < width; x++) {
        final o = (y * width + x) * 4;
        rgba[o] = (x * 255) ~/ (width - 1);
        rgba[o + 1] = (y * 255) ~/ (height - 1);
        rgba[o + 2] = (x * 7 + y * 13) & 0xFF;
        rgba[o + 3] = 255;
      }
    }
    return rgba;
  }

  Future<Uint8List> decode(WidgetTester tester, Uint8List png) async {
    final bytes = await tester.runAsync(() async {
      final codec = await ui.instantiateImageCodec(png);
      final frame = await codec.getNextFrame();
      final data = await frame.image.toByteData(
        format: ui.ImageByteFormat.rawStraightRgba,
      );
      frame.image.dispose();
      return data!.buffer.asUint8List();
    });
    return bytes!;
  }

  testWidgets('an opaque frame decodes to the same pixels', (tester) async {
    final rgba = gradient(17, 9);
    final png = encodePng(rgba, width: 17, height: 9);
    expect(png.sublist(0, 8), [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
    expect(await decode(tester, png), rgba);
  });

  testWidgets('premultiplied color comes back as straight alpha', (
    tester,
  ) async {
    // Half-transparent red, premultiplied, beside a clear pixel.
    final rgba = Uint8List.fromList([128, 0, 0, 128, 0, 0, 0, 0]);
    final decoded = await decode(tester, encodePng(rgba, width: 2, height: 1));
    expect(decoded.sublist(0, 4), [255, 0, 0, 128]);
    expect(decoded[7], 0);
  });

  test('the pixel data is one zlib stream of unfiltered scanlines', () {
    final rgba = gradient(4, 3);
    final png = encodePng(rgba, width: 4, height: 3, premultiplied: false);
    // Signature, then IHDR (25 bytes with length, type and CRC), then IDAT.
    final view = ByteData.sublistView(png);
    expect(view.getUint32(8), 13);
    expect(String.fromCharCodes(png.sublist(12, 16)), 'IHDR');
    expect(view.getUint32(16), 4);
    expect(view.getUint32(20), 3);
    final idatLength = view.getUint32(33);
    expect(String.fromCharCodes(png.sublist(37, 41)), 'IDAT');
    final raw = zlib.decode(png.sublist(41, 41 + idatLength));
    expect(raw.length, (4 * 4 + 1) * 3);
    for (var y = 0; y < 3; y++) {
      expect(raw[y * 17], 0, reason: 'filter type of row $y');
      expect(
        raw.sublist(y * 17 + 1, y * 17 + 17),
        rgba.sublist(y * 16, y * 16 + 16),
      );
    }
  });

  test('a wrong pixel count is refused', () {
    expect(
      () => encodePng(Uint8List(10), width: 2, height: 2),
      throwsArgumentError,
    );
  });

  test('the pixel hash is the 64-bit FNV-1a of the bytes', () {
    // Published FNV-1a test vectors.
    expect(pixelHash(Uint8List(0)), 'cbf29ce484222325');
    expect(pixelHash(Uint8List.fromList('a'.codeUnits)), 'af63dc4c8601ec8c');
    expect(
      pixelHash(Uint8List.fromList('foobar'.codeUnits)),
      '85944171f73967e8',
    );
  });
}
