import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/scene_pick.dart';
import 'package:vector_math/vector_math.dart';

Uint8List _image(int size, Map<(int, int), List<int>> texels) {
  final bytes = Uint8List(size * size * 4);
  for (final MapEntry(key: (x, y), value: rgba) in texels.entries) {
    bytes.setRange((y * size + x) * 4, (y * size + x) * 4 + 4, rgba);
  }
  return bytes;
}

void main() {
  test('the id image is odd and bounded', () {
    expect(pickImageSize(0, 1), 1);
    expect(pickImageSize(2, 1), 5);
    expect(pickImageSize(2, 2), 9);
    expect(pickImageSize(1000, 3), kMaxPickImageSize);
  });

  test('the window maps its pixels onto the clip volume', () {
    // A 5 pixel window around (30, 10) of a 100 by 50 view.
    final window = pickWindowMatrix(
      centerX: 30,
      centerY: 10,
      width: 100,
      height: 50,
      size: 5,
    );
    Vector4 ndcOf(double px, double py) =>
        window.transform(Vector4(px / 100 * 2 - 1, 1 - py / 50 * 2, 0.5, 1));
    final center = ndcOf(30, 10);
    expect(center.x, closeTo(0, 1e-5));
    expect(center.y, closeTo(0, 1e-5));
    expect(center.z, 0.5);
    // The window's left and top edges, 2.5 pixels from its center.
    expect(ndcOf(27.5, 10).x, closeTo(-1, 1e-5));
    expect(ndcOf(30, 7.5).y, closeTo(1, 1e-5));
    expect(ndcOf(32.5, 12.5).x, closeTo(1, 1e-5));
    expect(ndcOf(32.5, 12.5).y, closeTo(-1, 1e-5));
  });

  test('the window scales w with the offsets, as a clip transform must', () {
    final window = pickWindowMatrix(
      centerX: 75,
      centerY: 25,
      width: 100,
      height: 50,
      size: 1,
    );
    // The same point at twice the w lands on the same pixel.
    final a = window.transform(Vector4(0.5, 0.0, 0.2, 1.0));
    final b = window.transform(Vector4(1.0, 0.0, 0.4, 2.0));
    expect(a.x / a.w, closeTo(b.x / b.w, 1e-5));
    expect(a.x / a.w, closeTo(0, 1e-4));
  });

  test('decoding joins the two images into a slot and an index', () {
    const size = 5;
    // Element 0x12ABCD of slot 3 at the center.
    final high = _image(size, {
      (2, 2): [3, 0x12, 0xAB, 255],
    });
    final low = _image(size, {
      (2, 2): [3, 0xCD, 0, 255],
    });
    final pixel = nearestPickedPixel(high, low, size, reach: 2)!;
    expect(pixel.slot, 3);
    expect(pixel.element, 0x12ABCD);
    expect((pixel.dx, pixel.dy), (0, 0));
  });

  test('decoding prefers the pixel nearest the center', () {
    const size = 5;
    final high = _image(size, {
      (0, 0): [1, 0, 0, 255],
      (3, 2): [2, 0, 1, 255],
    });
    final low = _image(size, {
      (0, 0): [1, 7, 0, 255],
      (3, 2): [2, 9, 0, 255],
    });
    final pixel = nearestPickedPixel(high, low, size, reach: 3)!;
    expect(pixel.slot, 2);
    expect(pixel.element, 256 + 9);
    expect((pixel.dx, pixel.dy), (1, 0));
  });

  test('decoding ignores pixels past the reach and empty images', () {
    const size = 5;
    final high = _image(size, {
      (0, 0): [1, 0, 0, 255],
    });
    final low = _image(size, {
      (0, 0): [1, 7, 0, 255],
    });
    expect(nearestPickedPixel(high, low, size, reach: 1), isNull);
    expect(nearestPickedPixel(high, low, size, reach: 3), isNotNull);
    final empty = Uint8List(size * size * 4);
    expect(nearestPickedPixel(empty, empty, size, reach: 3), isNull);
  });

  test('a low image drawn by another slot keeps the high bytes only', () {
    const size = 1;
    final high = _image(size, {
      (0, 0): [4, 0, 2, 255],
    });
    final low = _image(size, {
      (0, 0): [5, 77, 0, 255],
    });
    expect(nearestPickedPixel(high, low, size, reach: 0)!.element, 512);
  });
}
