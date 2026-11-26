// PNG decoding for bitmap color glyphs, following ISO/IEC 15948:2003 (PNG,
// Second Edition): every color type and bit depth (11.2.2), palettes and
// tRNS transparency (11.2.3, 11.3.2.1), the five scanline filters (9.2) and
// Adam7 interlacing (8.2). Ancillary color chunks (gAMA, cHRM, iCCP, sRGB)
// are ignored, as for an sRGB image.
import 'dart:typed_data';

import 'package:archive/archive.dart';

/// Decoded pixels: straight-alpha RGBA, eight bits a channel, top row
/// first.
final class GlyphPixels {
  /// Creates pixels of the given size.
  const GlyphPixels(this.width, this.height, this.rgba);

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// `width * height * 4` bytes.
  final Uint8List rgba;
}

/// The largest image decoded, in pixels, so a hostile font cannot ask for
/// unbounded memory.
const int kMaxPngPixels = 4096 * 4096;

/// Decodes [bytes] as a PNG, or returns null when they are not a well-formed
/// PNG of at most [kMaxPngPixels] pixels.
GlyphPixels? decodePng(Uint8List bytes) {
  try {
    return _decode(bytes);
  } on _PngException {
    return null;
  } on RangeError {
    return null;
  }
}

final class _PngException implements Exception {}

const _signature = [137, 80, 78, 71, 13, 10, 26, 10];

// Adam7 passes as (x0, y0, dx, dy).
const _adam7 = [
  (0, 0, 8, 8),
  (4, 0, 8, 8),
  (0, 4, 4, 8),
  (2, 0, 4, 4),
  (0, 2, 2, 4),
  (1, 0, 2, 2),
  (0, 1, 1, 2),
];

GlyphPixels _decode(Uint8List bytes) {
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != _signature[i]) throw _PngException();
  }
  final data = ByteData.sublistView(bytes);
  int? width, height, depth, type, interlace;
  Uint8List? palette;
  Uint8List? transparency;
  final idat = BytesBuilder(copy: false);
  var at = 8;
  while (true) {
    final length = data.getUint32(at);
    final tag = String.fromCharCodes(bytes, at + 4, at + 8);
    final start = at + 8;
    if (length > bytes.length - start - 4) throw _PngException();
    final body = Uint8List.sublistView(bytes, start, start + length);
    at = start + length + 4;
    if (tag == 'IHDR') {
      if (length != 13 || width != null) throw _PngException();
      final h = ByteData.sublistView(body);
      width = h.getUint32(0);
      height = h.getUint32(4);
      depth = body[8];
      type = body[9];
      interlace = body[12];
      if (body[10] != 0 || body[11] != 0 || interlace > 1) {
        throw _PngException();
      }
    } else if (width == null) {
      throw _PngException();
    } else if (tag == 'PLTE') {
      if (length % 3 != 0 || length > 768) throw _PngException();
      palette = body;
    } else if (tag == 'tRNS') {
      transparency = body;
    } else if (tag == 'IDAT') {
      idat.add(body);
    } else if (tag == 'IEND') {
      break;
    }
  }
  if (width == 0 || height! == 0) throw _PngException();
  if (width * height > kMaxPngPixels) throw _PngException();
  final channels = switch (type) {
    0 => 1,
    2 => 3,
    3 => 1,
    4 => 2,
    6 => 4,
    _ => throw _PngException(),
  };
  final allowed = switch (type) {
    0 => const [1, 2, 4, 8, 16],
    3 => const [1, 2, 4, 8],
    _ => const [8, 16],
  };
  if (!allowed.contains(depth)) throw _PngException();
  if (type == 3 && palette == null) throw _PngException();
  final bitsPerPixel = channels * depth!;
  final filterBytes = bitsPerPixel < 8 ? 1 : bitsPerPixel ~/ 8;

  final passes = interlace == 1 ? _adam7 : const [(0, 0, 1, 1)];
  var expected = 0;
  for (final (x0, y0, dx, dy) in passes) {
    final pw = width > x0 ? (width - x0 + dx - 1) ~/ dx : 0;
    final ph = height > y0 ? (height - y0 + dy - 1) ~/ dy : 0;
    if (pw > 0 && ph > 0) expected += ph * (1 + (pw * bitsPerPixel + 7) ~/ 8);
  }
  final raw = _inflate(idat.takeBytes(), expected);

  final rgba = Uint8List(width * height * 4);
  final maxSample = (1 << depth) - 1;
  var offset = 0;
  for (final (x0, y0, dx, dy) in passes) {
    final pw = width > x0 ? (width - x0 + dx - 1) ~/ dx : 0;
    final ph = height > y0 ? (height - y0 + dy - 1) ~/ dy : 0;
    if (pw == 0 || ph == 0) continue;
    final rowBytes = (pw * bitsPerPixel + 7) ~/ 8;
    var prior = Uint8List(rowBytes);
    for (var y = 0; y < ph; y++) {
      final filter = raw[offset];
      final row = Uint8List.sublistView(raw, offset + 1, offset + 1 + rowBytes);
      offset += 1 + rowBytes;
      _unfilter(filter, row, prior, filterBytes);
      prior = row;
      for (var x = 0; x < pw; x++) {
        final o = (((y0 + y * dy) * width) + x0 + x * dx) * 4;
        // A sample of this pixel, scaled to eight bits for non-indices.
        int sample(int c) {
          final i = x * channels + c;
          if (depth == 8) return row[i];
          if (depth == 16) return row[i * 2];
          final bit = i * depth!;
          final v = (row[bit >> 3] >> (8 - depth - (bit & 7))) & maxSample;
          return type == 3 ? v : v * 255 ~/ maxSample;
        }

        // The sample at the image's own depth, for tRNS keys.
        int full(int c) {
          final i = x * channels + c;
          if (depth == 16) return row[i * 2] << 8 | row[i * 2 + 1];
          if (depth == 8) return row[i];
          final bit = i * depth!;
          return (row[bit >> 3] >> (8 - depth - (bit & 7))) & maxSample;
        }

        switch (type) {
          case 0:
            final g = sample(0);
            rgba[o] = rgba[o + 1] = rgba[o + 2] = g;
            rgba[o + 3] = _keyed(transparency, [full(0)]) ? 0 : 255;
          case 2:
            rgba[o] = sample(0);
            rgba[o + 1] = sample(1);
            rgba[o + 2] = sample(2);
            rgba[o + 3] = _keyed(transparency, [full(0), full(1), full(2)])
                ? 0
                : 255;
          case 3:
            final index = sample(0);
            if (index * 3 + 2 >= palette!.length) throw _PngException();
            rgba[o] = palette[index * 3];
            rgba[o + 1] = palette[index * 3 + 1];
            rgba[o + 2] = palette[index * 3 + 2];
            rgba[o + 3] = transparency != null && index < transparency.length
                ? transparency[index]
                : 255;
          case 4:
            final g = sample(0);
            rgba[o] = rgba[o + 1] = rgba[o + 2] = g;
            rgba[o + 3] = sample(1);
          case 6:
            rgba[o] = sample(0);
            rgba[o + 1] = sample(1);
            rgba[o + 2] = sample(2);
            rgba[o + 3] = sample(3);
        }
      }
    }
  }
  return GlyphPixels(width, height, rgba);
}

// Whether a gray or RGB sample matches the tRNS key (two bytes a channel).
bool _keyed(Uint8List? key, List<int> samples) {
  if (key == null || key.length < samples.length * 2) return false;
  for (var c = 0; c < samples.length; c++) {
    if ((key[c * 2] << 8 | key[c * 2 + 1]) != samples[c]) return false;
  }
  return true;
}

void _unfilter(int filter, Uint8List row, Uint8List prior, int bpp) {
  switch (filter) {
    case 0:
      return;
    case 1:
      for (var i = bpp; i < row.length; i++) {
        row[i] = (row[i] + row[i - bpp]) & 255;
      }
    case 2:
      for (var i = 0; i < row.length; i++) {
        row[i] = (row[i] + prior[i]) & 255;
      }
    case 3:
      for (var i = 0; i < row.length; i++) {
        final left = i >= bpp ? row[i - bpp] : 0;
        row[i] = (row[i] + ((left + prior[i]) >> 1)) & 255;
      }
    case 4:
      for (var i = 0; i < row.length; i++) {
        final a = i >= bpp ? row[i - bpp] : 0;
        final b = prior[i];
        final c = i >= bpp ? prior[i - bpp] : 0;
        final p = a + b - c;
        final pa = (p - a).abs(), pb = (p - b).abs(), pc = (p - c).abs();
        final predictor = pa <= pb && pa <= pc ? a : (pb <= pc ? b : c);
        row[i] = (row[i] + predictor) & 255;
      }
    default:
      throw _PngException();
  }
}

// Inflates a zlib stream to exactly [expected] bytes.
Uint8List _inflate(Uint8List zlib, int expected) {
  if (zlib.length < 6) throw _PngException();
  final cmf = zlib[0], flg = zlib[1];
  if (cmf & 15 != 8 || (cmf * 256 + flg) % 31 != 0 || flg & 32 != 0) {
    throw _PngException();
  }
  final output = _BoundedOutput(expected);
  try {
    Inflate.stream(
      InputMemoryStream(Uint8List.sublistView(zlib, 2)),
      output: output,
    );
  } on _PngException {
    rethrow;
  } catch (_) {
    throw _PngException();
  }
  if (output.length != expected) throw _PngException();
  return output.getBytes();
}

final class _BoundedOutput extends OutputMemoryStream {
  _BoundedOutput(this.limit) : super(size: limit);
  final int limit;

  void _check(int count) {
    if (count < 0 || length + count > limit) throw _PngException();
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }
}
