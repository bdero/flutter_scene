import 'dart:typed_data';

import 'package:scene_world_3d/src/texture/page_upload.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  // A 5 by 3 page of 2-byte texels, each texel's bytes its index and 100
  // more.
  final pixels = Uint8List(5 * 3 * 2);
  for (var i = 0; i < 15; i++) {
    pixels[i * 2] = i;
    pixels[i * 2 + 1] = 100 + i;
  }

  test('the whole page goes first', () {
    final upload = PageUpload(5, 3, 2);
    expect(upload.pendingBytes, 32);
    final staging = Uint8List(upload.pendingBytes);
    final copies = <List<int>>[];
    final end = upload.stage(
      pixels,
      staging,
      0,
      (o, l, x, y, w, h) => copies.add([o, l, x, y, w, h]),
    );
    expect(end, 32);
    expect(copies, [
      [0, 30, 0, 0, 5, 3],
    ]);
    expect(staging.sublist(0, 30), pixels);
    expect(upload.pendingBytes, 0);
  });

  test('then each marked rect, rows packed and offsets aligned', () {
    final upload = PageUpload(5, 3, 2);
    upload.stage(pixels, Uint8List(32), 0, (_, _, _, _, _, _) {});
    upload
      ..mark(1, 1, 3, 1)
      ..mark(3, 0, 2, 2);
    // 6 bytes rounded to 8, then 8.
    expect(upload.pendingBytes, 16);
    final staging = Uint8List(4 + upload.pendingBytes);
    final copies = <List<int>>[];
    final end = upload.stage(
      pixels,
      staging,
      4,
      (o, l, x, y, w, h) => copies.add([o, l, x, y, w, h]),
    );
    expect(end, 20);
    expect(copies, [
      [4, 6, 1, 1, 3, 1],
      [12, 8, 3, 0, 2, 2],
    ]);
    // Texels 6, 7, 8, then 3, 4, 8, 9.
    expect(staging.sublist(4, 10), [6, 106, 7, 107, 8, 108]);
    expect(staging.sublist(12, 20), [3, 103, 4, 104, 8, 108, 9, 109]);
  });

  test('a resent page goes whole again', () {
    final upload = PageUpload(5, 3, 2);
    upload.stage(pixels, Uint8List(32), 0, (_, _, _, _, _, _) {});
    upload
      ..mark(0, 0, 1, 1)
      ..resend();
    expect(upload.pendingBytes, 32);
  });
}
