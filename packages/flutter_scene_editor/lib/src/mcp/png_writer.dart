/// A PNG encoder for frames read back from the GPU.
///
/// The format is the PNG specification, second edition (ISO/IEC 15948),
/// sections 5 (datastream structure), 9 (filtering) and 11 (chunks). Only
/// what a frame needs is written, 8-bit truecolor with alpha, filter type 0
/// on every scanline, one IDAT chunk.
library;

import 'dart:io';
import 'dart:typed_data';

/// Encodes [rgba] (8-bit RGBA, rows from the top) as a PNG file.
///
/// [premultiplied] says the color channels are already scaled by alpha, as
/// a frame read back from the GPU is. PNG stores straight alpha, so they are
/// divided back out.
Uint8List encodePng(
  Uint8List rgba, {
  required int width,
  required int height,
  bool premultiplied = true,
}) {
  if (rgba.length != width * height * 4) {
    throw ArgumentError(
      'Expected ${width * height * 4} bytes for ${width}x$height, got '
      '${rgba.length}',
    );
  }
  final stride = width * 4;
  // Each scanline leads with its filter type, 0 for none.
  final raw = Uint8List((stride + 1) * height);
  for (var y = 0; y < height; y++) {
    final out = y * (stride + 1) + 1;
    final row = y * stride;
    if (!premultiplied) {
      raw.setRange(out, out + stride, rgba, row);
      continue;
    }
    for (var x = 0; x < stride; x += 4) {
      final a = rgba[row + x + 3];
      if (a == 255 || a == 0) {
        raw[out + x] = rgba[row + x];
        raw[out + x + 1] = rgba[row + x + 1];
        raw[out + x + 2] = rgba[row + x + 2];
      } else {
        raw[out + x] = _unpremultiply(rgba[row + x], a);
        raw[out + x + 1] = _unpremultiply(rgba[row + x + 1], a);
        raw[out + x + 2] = _unpremultiply(rgba[row + x + 2], a);
      }
      raw[out + x + 3] = a;
    }
  }

  final header = ByteData(13)
    ..setUint32(0, width)
    ..setUint32(4, height)
    ..setUint8(8, 8) // bit depth
    ..setUint8(9, 6) // truecolor with alpha
    ..setUint8(10, 0) // deflate
    ..setUint8(11, 0) // adaptive filtering
    ..setUint8(12, 0); // no interlace
  final out = BytesBuilder(copy: false)
    ..add(const [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]);
  _chunk(out, 'IHDR', header.buffer.asUint8List());
  _chunk(out, 'IDAT', Uint8List.fromList(ZLibEncoder(level: 6).convert(raw)));
  _chunk(out, 'IEND', Uint8List(0));
  return out.takeBytes();
}

int _unpremultiply(int channel, int alpha) {
  final straight = (channel * 255 + alpha ~/ 2) ~/ alpha;
  return straight > 255 ? 255 : straight;
}

void _chunk(BytesBuilder out, String type, Uint8List data) {
  final typed = Uint8List(4 + data.length)
    ..setRange(0, 4, type.codeUnits)
    ..setRange(4, 4 + data.length, data);
  out
    ..add((ByteData(4)..setUint32(0, data.length)).buffer.asUint8List())
    ..add(typed)
    ..add((ByteData(4)..setUint32(0, _crc32(typed))).buffer.asUint8List());
}

final Uint32List _crcTable = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    table[n] = c;
  }
  return table;
}();

int _crc32(Uint8List bytes) {
  var crc = 0xFFFFFFFF;
  for (final byte in bytes) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) & 0xFFFFFFFF;
}
