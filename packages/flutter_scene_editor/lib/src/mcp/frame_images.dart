/// Pictures made from captured frames for a reader who cannot play them
/// back: a strip of frames side by side, and the difference of two frames.
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

/// 8-bit RGBA pixels with straight alpha, rows from the top.
class RgbaImage {
  /// Wraps [rgba], which holds [width] by [height] pixels.
  RgbaImage(this.width, this.height, this.rgba)
    : assert(rgba.length == width * height * 4);

  /// A [width] by [height] image filled with one color.
  factory RgbaImage.filled(
    int width,
    int height, {
    int r = 0,
    int g = 0,
    int b = 0,
    int a = 255,
  }) {
    final rgba = Uint8List(width * height * 4);
    for (var i = 0; i < rgba.length; i += 4) {
      rgba[i] = r;
      rgba[i + 1] = g;
      rgba[i + 2] = b;
      rgba[i + 3] = a;
    }
    return RgbaImage(width, height, rgba);
  }

  /// The width in pixels.
  final int width;

  /// The height in pixels.
  final int height;

  /// The pixels.
  final Uint8List rgba;
}

/// Decodes a PNG file's bytes.
///
/// Reads what the PNG specification, second edition (ISO/IEC 15948), calls
/// 8-bit greyscale, truecolor, and either with alpha, with every filter type
/// of section 9. Palettes, 16-bit samples and interlacing are refused with a
/// [FormatException].
RgbaImage decodePng(Uint8List bytes) {
  const signature = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
  if (bytes.length < 8) throw const FormatException('Not a PNG file');
  for (var i = 0; i < 8; i++) {
    if (bytes[i] != signature[i]) throw const FormatException('Not a PNG file');
  }
  final view = ByteData.sublistView(bytes);
  var width = 0;
  var height = 0;
  var channels = 0;
  final data = BytesBuilder(copy: false);
  var offset = 8;
  while (offset + 8 <= bytes.length) {
    final length = view.getUint32(offset);
    final type = String.fromCharCodes(bytes, offset + 4, offset + 8);
    final body = offset + 8;
    if (body + length > bytes.length) {
      throw const FormatException('A PNG chunk runs past the end of the file');
    }
    if (type == 'IHDR') {
      width = view.getUint32(body);
      height = view.getUint32(body + 4);
      final depth = bytes[body + 8];
      final color = bytes[body + 9];
      final interlace = bytes[body + 12];
      channels = switch (color) {
        0 => 1,
        2 => 3,
        4 => 2,
        6 => 4,
        _ => 0,
      };
      if (depth != 8 || channels == 0 || interlace != 0) {
        throw FormatException(
          'Only 8-bit greyscale or truecolor PNG without interlacing is '
          'read (bit depth $depth, color type $color, interlace $interlace)',
        );
      }
    } else if (type == 'IDAT') {
      data.add(Uint8List.sublistView(bytes, body, body + length));
    } else if (type == 'IEND') {
      break;
    }
    offset = body + length + 4;
  }
  if (width == 0 || height == 0) {
    throw const FormatException('The PNG has no header');
  }
  final raw = zlib.decode(data.takeBytes());
  final stride = width * channels;
  if (raw.length < (stride + 1) * height) {
    throw const FormatException('The PNG holds fewer rows than it declares');
  }

  // Undo each scanline's filter in place, into rows without the filter byte.
  final rows = Uint8List(stride * height);
  for (var y = 0; y < height; y++) {
    final filter = raw[y * (stride + 1)];
    final from = y * (stride + 1) + 1;
    final to = y * stride;
    for (var x = 0; x < stride; x++) {
      final left = x >= channels ? rows[to + x - channels] : 0;
      final up = y > 0 ? rows[to + x - stride] : 0;
      final upLeft = y > 0 && x >= channels
          ? rows[to + x - stride - channels]
          : 0;
      final predicted = switch (filter) {
        0 => 0,
        1 => left,
        2 => up,
        3 => (left + up) >> 1,
        4 => _paeth(left, up, upLeft),
        _ => throw FormatException('Unknown PNG filter type $filter'),
      };
      rows[to + x] = (raw[from + x] + predicted) & 0xFF;
    }
  }

  if (channels == 4) return RgbaImage(width, height, rows);
  final rgba = Uint8List(width * height * 4);
  for (var i = 0, o = 0; i < rows.length; i += channels, o += 4) {
    switch (channels) {
      case 1:
        rgba[o] = rgba[o + 1] = rgba[o + 2] = rows[i];
        rgba[o + 3] = 255;
      case 2:
        rgba[o] = rgba[o + 1] = rgba[o + 2] = rows[i];
        rgba[o + 3] = rows[i + 1];
      default:
        rgba[o] = rows[i];
        rgba[o + 1] = rows[i + 1];
        rgba[o + 2] = rows[i + 2];
        rgba[o + 3] = 255;
    }
  }
  return RgbaImage(width, height, rgba);
}

int _paeth(int a, int b, int c) {
  final p = a + b - c;
  final pa = (p - a).abs();
  final pb = (p - b).abs();
  final pc = (p - c).abs();
  if (pa <= pb && pa <= pc) return a;
  return pb <= pc ? b : c;
}

/// Shrinks [image] to [width] pixels wide, keeping its shape, by averaging
/// the pixels each new pixel covers. An image already that narrow is
/// returned as it is.
RgbaImage shrinkToWidth(RgbaImage image, int width) {
  if (width >= image.width) return image;
  final height = math.max(1, (image.height * width / image.width).round());
  final out = Uint8List(width * height * 4);
  for (var y = 0; y < height; y++) {
    final y0 = y * image.height ~/ height;
    final y1 = math.max(y0 + 1, (y + 1) * image.height ~/ height);
    for (var x = 0; x < width; x++) {
      final x0 = x * image.width ~/ width;
      final x1 = math.max(x0 + 1, (x + 1) * image.width ~/ width);
      var r = 0, g = 0, b = 0, a = 0;
      for (var sy = y0; sy < y1; sy++) {
        for (var sx = x0; sx < x1; sx++) {
          final i = (sy * image.width + sx) * 4;
          r += image.rgba[i];
          g += image.rgba[i + 1];
          b += image.rgba[i + 2];
          a += image.rgba[i + 3];
        }
      }
      final count = (y1 - y0) * (x1 - x0);
      final o = (y * width + x) * 4;
      out[o] = r ~/ count;
      out[o + 1] = g ~/ count;
      out[o + 2] = b ~/ count;
      out[o + 3] = a ~/ count;
    }
  }
  return RgbaImage(width, height, out);
}

/// Lays [frames] out in reading order, [columns] to a row, each shrunk to
/// [tileWidth] pixels wide, with [gap] pixels of dark grey between them.
///
/// Every frame must be the same size.
RgbaImage frameStrip(
  List<RgbaImage> frames, {
  int columns = 8,
  int tileWidth = 240,
  int gap = 4,
}) {
  if (frames.isEmpty) throw ArgumentError('A strip needs at least one frame');
  final tiles = [for (final frame in frames) shrinkToWidth(frame, tileWidth)];
  final tile = tiles.first;
  for (final other in tiles) {
    if (other.width != tile.width || other.height != tile.height) {
      throw ArgumentError('The frames of a strip must be one size');
    }
  }
  final perRow = math.min(columns, tiles.length);
  final rows = (tiles.length + perRow - 1) ~/ perRow;
  final sheet = RgbaImage.filled(
    perRow * tile.width + (perRow + 1) * gap,
    rows * tile.height + (rows + 1) * gap,
    r: 32,
    g: 32,
    b: 32,
  );
  for (var i = 0; i < tiles.length; i++) {
    final left = gap + (i % perRow) * (tile.width + gap);
    final top = gap + (i ~/ perRow) * (tile.height + gap);
    for (var y = 0; y < tile.height; y++) {
      sheet.rgba.setRange(
        ((top + y) * sheet.width + left) * 4,
        ((top + y) * sheet.width + left + tile.width) * 4,
        tiles[i].rgba,
        y * tile.width * 4,
      );
    }
  }
  return sheet;
}

/// How two frames differ.
class FrameDifference {
  /// Creates a difference from its parts.
  const FrameDifference({
    required this.pixels,
    required this.differing,
    required this.maxDelta,
    required this.meanDelta,
    required this.box,
    required this.image,
  });

  /// How many pixels each frame holds.
  final int pixels;

  /// How many of them differ in any channel.
  final int differing;

  /// The largest difference in one channel, out of 255.
  final int maxDelta;

  /// The mean difference of a channel over the whole frame, out of 255.
  final double meanDelta;

  /// The smallest box holding every differing pixel as left, top, width
  /// and height in fractions of the frame, or null when none differ.
  final List<double>? box;

  /// The differences as a picture, black where the frames agree and
  /// brighter the more they differ, scaled so the largest shows white.
  final RgbaImage image;

  /// Whether the frames hold the same pixels.
  bool get identical => differing == 0;

  /// The numbers as JSON.
  Map<String, Object?> toJson() => {
    'identical': identical,
    'differingPixels': differing,
    'differingFraction': double.parse(
      (differing / pixels).toStringAsPrecision(4),
    ),
    'maxDelta': maxDelta,
    'meanDelta': double.parse(meanDelta.toStringAsPrecision(4)),
    if (box != null)
      'box': [for (final v in box!) double.parse(v.toStringAsFixed(4))],
  };
}

/// Compares two frames of one size, channel by channel.
FrameDifference compareFrames(RgbaImage a, RgbaImage b) {
  if (a.width != b.width || a.height != b.height) {
    throw ArgumentError(
      'The frames differ in size, ${a.width}x${a.height} against '
      '${b.width}x${b.height}',
    );
  }
  final deltas = Uint8List(a.width * a.height);
  var differing = 0;
  var maxDelta = 0;
  var sum = 0;
  var left = a.width, top = a.height, right = -1, bottom = -1;
  for (var p = 0, i = 0; p < deltas.length; p++, i += 4) {
    var worst = 0;
    for (var c = 0; c < 4; c++) {
      final delta = (a.rgba[i + c] - b.rgba[i + c]).abs();
      sum += delta;
      if (delta > worst) worst = delta;
    }
    if (worst == 0) continue;
    deltas[p] = worst;
    differing++;
    if (worst > maxDelta) maxDelta = worst;
    final x = p % a.width;
    final y = p ~/ a.width;
    if (x < left) left = x;
    if (x > right) right = x;
    if (y < top) top = y;
    if (y > bottom) bottom = y;
  }
  final image = RgbaImage.filled(a.width, a.height);
  if (maxDelta > 0) {
    for (var p = 0; p < deltas.length; p++) {
      if (deltas[p] == 0) continue;
      // Never darker than a visible grey, so one small difference shows.
      final level = 64 + deltas[p] * 191 ~/ maxDelta;
      image.rgba[p * 4] = level;
      image.rgba[p * 4 + 1] = level;
      image.rgba[p * 4 + 2] = level;
    }
  }
  return FrameDifference(
    pixels: deltas.length,
    differing: differing,
    maxDelta: maxDelta,
    meanDelta: sum / (deltas.length * 4),
    box: differing == 0
        ? null
        : [
            left / a.width,
            top / a.height,
            (right - left + 1) / a.width,
            (bottom - top + 1) / a.height,
          ],
    image: image,
  );
}
