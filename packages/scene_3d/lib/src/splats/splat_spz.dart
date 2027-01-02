// Decoder for the SPZ splat format.
//
// Layouts follow the format's published description and its reference
// loader. File versions 1 to 3 are one gzip
// stream holding a 16-byte header and the attribute arrays; version 4 is a
// 32-byte plain header, a table of contents, and one Zstandard frame per
// attribute.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive.dart' show GZipDecoder;

import 'package:scene_3d/src/splats/splat_codec.dart' show SplatDecodeOptions;
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_decode_support.dart';
import 'package:scene_3d/src/texture/supercompress/zstd.dart';

/// The SPZ magic, the bytes `NGSP` read as a little-endian number.
const int kSpzMagic = 0x5053474E;

/// Whether [bytes] start like an SPZ file, a gzip stream (versions 1 to 3)
/// or the plain version 4 header.
bool looksLikeSpz(Uint8List bytes) =>
    bytes.length >= 4 &&
    ((bytes[0] == 0x1F && bytes[1] == 0x8B) ||
        readUint32(bytes, 0) == kSpzMagic);

/// Parses an SPZ file of any version from 1 to 4.
///
/// SPZ stores positions as 24-bit fixed point, opacity as an activated byte,
/// the base color scaled around one half, log scales in sixteenths, and
/// rotations as three bytes (versions 1 and 2) or the smallest three
/// components in 32 bits (versions 3 and 4). The stored frame is kept as it
/// is; the format's own tools write it as +Y up, and a converter may write
/// its input frame unchanged.
// TODO(splats): honor the SPZ_ADOBE_coordinate_system extension record,
// which names the stored frame when a writer adds it.
SplatData parseSplatSpz(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  if (bytes.length >= 32 && readUint32(bytes, 0) == kSpzMagic) {
    return _parseStreams(bytes, options);
  }
  if (bytes.length < 2 || bytes[0] != 0x1F || bytes[1] != 0x8B) {
    throw const FormatException('Not an SPZ file.');
  }
  final Uint8List raw;
  try {
    raw = const GZipDecoder().decodeBytes(bytes);
  } catch (error) {
    throw FormatException('SPZ gzip stream is corrupt ($error).');
  }
  if (raw.length < 16 || readUint32(raw, 0) != kSpzMagic) {
    throw const FormatException('SPZ header is missing its magic.');
  }
  final version = readUint32(raw, 4);
  if (version < 1 || version > 3) {
    throw FormatException('Unsupported SPZ version $version.');
  }
  final count = readUint32(raw, 8);
  final degree = raw[12];
  final fractionalBits = raw[13];
  final layout = _SpzLayout(version, count, degree);
  if (raw.length < 16 + layout.totalBytes) {
    throw const FormatException('SPZ data is truncated.');
  }
  var offset = 16;
  Uint8List take(int length) {
    final view = Uint8List.sublistView(raw, offset, offset + length);
    offset += length;
    return view;
  }

  return _decode(
    layout: layout,
    fractionalBits: fractionalBits,
    positions: take(layout.positionBytes),
    alphas: take(layout.alphaBytes),
    colors: take(layout.colorBytes),
    scales: take(layout.scaleBytes),
    rotations: take(layout.rotationBytes),
    sh: take(layout.shBytes),
    options: options,
  );
}

SplatData _parseStreams(Uint8List bytes, SplatDecodeOptions options) {
  final version = readUint32(bytes, 4);
  if (version != 4) {
    throw FormatException('Unsupported SPZ version $version.');
  }
  final count = readUint32(bytes, 8);
  final degree = bytes[12];
  final fractionalBits = bytes[13];
  final streamCount = bytes[15];
  final tocOffset = readUint32(bytes, 16);
  final layout = _SpzLayout(version, count, degree);
  // Attributes with no bytes have no stream.
  final sizes = [
    layout.positionBytes,
    layout.alphaBytes,
    layout.colorBytes,
    layout.scaleBytes,
    layout.rotationBytes,
    layout.shBytes,
  ];
  final present = sizes.where((size) => size > 0).length;
  if (streamCount != present) {
    throw FormatException(
      'SPZ has $streamCount attribute streams, expected $present.',
    );
  }
  if (tocOffset + streamCount * 16 > bytes.length) {
    throw const FormatException('SPZ table of contents is truncated.');
  }
  var data = tocOffset + streamCount * 16;
  var entry = tocOffset;
  final streams = <Uint8List>[];
  for (final size in sizes) {
    if (size == 0) {
      streams.add(Uint8List(0));
      continue;
    }
    final compressed = readUint64(bytes, entry);
    final uncompressed = readUint64(bytes, entry + 8);
    entry += 16;
    if (uncompressed != size) {
      throw FormatException(
        'SPZ attribute stream holds $uncompressed bytes, expected $size.',
      );
    }
    if (data + compressed > bytes.length) {
      throw const FormatException('SPZ attribute stream is truncated.');
    }
    streams.add(
      zstdDecompress(
        Uint8List.sublistView(bytes, data, data + compressed),
        uncompressed,
      ),
    );
    data += compressed;
  }
  return _decode(
    layout: layout,
    fractionalBits: fractionalBits,
    positions: streams[0],
    alphas: streams[1],
    colors: streams[2],
    scales: streams[3],
    rotations: streams[4],
    sh: streams[5],
    options: options,
  );
}

class _SpzLayout {
  _SpzLayout(this.version, this.count, this.degree) {
    if (degree > 4) {
      throw FormatException('SPZ has an unexpected SH degree ($degree).');
    }
  }

  final int version;
  final int count;
  final int degree;

  // Version 1 stored half floats and was never released.
  bool get halfFloatPositions => version == 1;
  bool get smallestThree => version >= 3;

  int get positionBytes => count * (halfFloatPositions ? 6 : 9);
  int get alphaBytes => count;
  int get colorBytes => count * 3;
  int get scaleBytes => count * 3;
  int get rotationBytes => count * (smallestThree ? 4 : 3);
  int get shBytes => count * splatRestCoefficients(degree) * 3;
  int get totalBytes =>
      positionBytes +
      alphaBytes +
      colorBytes +
      scaleBytes +
      rotationBytes +
      shBytes;
}

const double _sqrtHalf = 0.7071067811865476;

SplatData _decode({
  required _SpzLayout layout,
  required int fractionalBits,
  required Uint8List positions,
  required Uint8List alphas,
  required Uint8List colors,
  required Uint8List scales,
  required Uint8List rotations,
  required Uint8List sh,
  required SplatDecodeOptions options,
}) {
  final count = layout.count;
  final degree = keptSplatDegree(layout.degree, options.maxShDegree);
  final out = SplatData.zeroed(count, shDegree: degree);

  if (layout.halfFloatPositions) {
    final halves = ByteData.sublistView(positions);
    for (var i = 0; i < count * 3; i++) {
      out.positions[i] = _halfToDouble(halves.getUint16(i * 2, Endian.little));
    }
  } else {
    final scale = 1.0 / math.pow(2, fractionalBits);
    for (var i = 0; i < count * 3; i++) {
      final o = i * 3;
      var fixed =
          positions[o] + positions[o + 1] * 0x100 + positions[o + 2] * 0x10000;
      if (fixed >= 0x800000) fixed -= 0x1000000;
      out.positions[i] = fixed * scale;
    }
  }

  for (var i = 0; i < count; i++) {
    out.opacities[i] = alphas[i] / 255.0;
  }
  for (var i = 0; i < count * 3; i++) {
    // The byte holds the degree-0 coefficient scaled by 0.15 around one
    // half, so colors past the displayable range survive.
    final dc = (colors[i] / 255.0 - 0.5) / 0.15;
    out.colors[i] = 0.5 + kSplatShC0 * dc;
    out.scales[i] = math.exp(scales[i] / 16.0 - 10.0);
  }

  if (layout.smallestThree) {
    final q = Float64List(4);
    for (var i = 0; i < count; i++) {
      final o = i * 4;
      // Thirty bits of components under a two-bit index of the largest, read
      // from the low end so no shift crosses bit 31.
      var rest =
          rotations[o] + rotations[o + 1] * 0x100 + rotations[o + 2] * 0x10000;
      final top = rotations[o + 3];
      final largest = top >> 6;
      // The remaining 30 bits, low 24 in [rest] and the next 6 in [top].
      final fields = [
        rest & 0x3FF,
        (rest >> 10) & 0x3FF,
        ((rest >> 20) & 0xF) | ((top & 0x3F) << 4),
      ];
      rest = 0;
      var sum = 0.0;
      var field = 0;
      for (var c = 3; c >= 0; c--) {
        if (c == largest) continue;
        final bits = fields[field++];
        var value = _sqrtHalf * (bits & 0x1FF) / 511.0;
        if (bits & 0x200 != 0) value = -value;
        q[c] = value;
        sum += value * value;
      }
      q[largest] = math.sqrt(math.max(0.0, 1.0 - sum));
      writeSplatRotation(out.rotations, i, q[0], q[1], q[2], q[3]);
    }
  } else {
    for (var i = 0; i < count; i++) {
      final o = i * 3;
      final x = rotations[o] / 127.5 - 1.0;
      final y = rotations[o + 1] / 127.5 - 1.0;
      final z = rotations[o + 2] / 127.5 - 1.0;
      final w = math.sqrt(math.max(0.0, 1.0 - (x * x + y * y + z * z)));
      writeSplatRotation(out.rotations, i, x, y, z, w);
    }
  }

  final outSh = out.sh;
  if (outSh != null) {
    // Coefficient-major RGB triples in the file and in the engine alike; a
    // file of a higher degree only carries more of them per splat.
    final fileStride = splatRestCoefficients(layout.degree) * 3;
    final keptStride = SplatData.shRestCoeffCount(degree) * 3;
    for (var i = 0; i < count; i++) {
      final src = i * fileStride, dst = i * keptStride;
      for (var k = 0; k < keptStride; k++) {
        outSh[dst + k] = (sh[src + k] - 128) / 128.0;
      }
    }
  }
  return cullSplatsByAlpha(out, options.alphaCullThreshold);
}

double _halfToDouble(int half) {
  final sign = (half & 0x8000) != 0 ? -1.0 : 1.0;
  final exponent = (half >> 10) & 0x1F;
  final mantissa = half & 0x3FF;
  if (exponent == 0) return sign * mantissa * math.pow(2, -24);
  if (exponent == 31) {
    return mantissa == 0 ? sign * double.infinity : double.nan;
  }
  return sign * (1 + mantissa / 1024.0) * math.pow(2, exponent - 15);
}
