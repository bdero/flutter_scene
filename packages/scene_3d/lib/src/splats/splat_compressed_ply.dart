// Decoder for the compressed PLY splat layout.
//
// A PLY whose `vertex` element packs each splat into four 32-bit words,
// quantized against the bounds of its chunk of 256 splats in a `chunk`
// element, with optional 8-bit spherical harmonics in an `sh` element.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/splats/ply_header.dart';
import 'package:scene_3d/src/splats/splat_codec.dart' show SplatDecodeOptions;
import 'package:scene_3d/src/splats/splat_data.dart';
import 'package:scene_3d/src/splats/splat_decode_support.dart';

/// Splats per chunk of a compressed PLY.
const int kCompressedPlyChunkSize = 256;

/// Whether [header] describes a compressed splat PLY rather than the
/// training layout.
bool isCompressedSplatPly(PlyHeader header) {
  final vertex = header.element('vertex');
  return header.element('chunk') != null &&
      vertex != null &&
      vertex.properties.containsKey('packed_position');
}

/// Parses a compressed splat PLY.
///
/// Positions and log scales are 11, 10 and 11 bits an axis between their
/// chunk's bounds, the rotation is the smallest three components at 10 bits
/// each, and the color and opacity are a byte each. Files that carry chunk
/// color bounds stretch the color bytes between them.
SplatData parseCompressedSplatPly(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  final header = parsePlyHeader(bytes);
  final chunk = header.element('chunk');
  final vertex = header.element('vertex');
  if (chunk == null || vertex == null) {
    throw const FormatException(
      'Compressed splat PLY is missing its chunk or vertex element.',
    );
  }
  PlyProperty require(PlyElement element, String name, PlyScalar type) {
    final property = element.properties[name];
    if (property == null || property.type != type) {
      throw FormatException(
        'Compressed splat PLY is missing ${type.name} property "$name".',
      );
    }
    return property;
  }

  const chunkNames = [
    'min_x', 'min_y', 'min_z', 'max_x', 'max_y', 'max_z', //
    'min_scale_x', 'min_scale_y', 'min_scale_z',
    'max_scale_x', 'max_scale_y', 'max_scale_z',
  ];
  const colorNames = ['min_r', 'min_g', 'min_b', 'max_r', 'max_g', 'max_b'];
  final chunkOffsets = [
    for (final name in chunkNames)
      require(chunk, name, PlyScalar.float32).offset,
  ];
  // Files from older writers have no color bounds, and their color bytes
  // are the color.
  final hasColorBounds = colorNames.every(chunk.properties.containsKey);
  final colorOffsets = hasColorBounds
      ? [
          for (final name in colorNames)
            require(chunk, name, PlyScalar.float32).offset,
        ]
      : const <int>[];
  final positionOffset = require(
    vertex,
    'packed_position',
    PlyScalar.uint32,
  ).offset;
  final rotationOffset = require(
    vertex,
    'packed_rotation',
    PlyScalar.uint32,
  ).offset;
  final scaleOffset = require(vertex, 'packed_scale', PlyScalar.uint32).offset;
  final colorOffset = require(vertex, 'packed_color', PlyScalar.uint32).offset;

  final count = vertex.count;
  final chunkCount = (count / kCompressedPlyChunkSize).ceil();
  if (chunk.count < chunkCount) {
    throw const FormatException('Compressed splat PLY has too few chunks.');
  }
  final sh = header.element('sh');
  var fileDegree = 0;
  var restPerChannel = 0;
  if (sh != null && sh.count > 0) {
    restPerChannel = sh.properties.length ~/ 3;
    final found = splatDegreeOfRestCount(restPerChannel);
    if (found == null || sh.properties.length % 3 != 0 || sh.count != count) {
      throw FormatException(
        'Compressed splat PLY has an unexpected sh element '
        '(${sh.properties.length} properties, ${sh.count} records).',
      );
    }
    fileDegree = found;
  }
  final last = header.elements.last;
  if (bytes.length < last.dataOffset + last.byteLength) {
    throw const FormatException('Compressed splat PLY is truncated.');
  }

  final degree = keptSplatDegree(fileDegree, options.maxShDegree);
  final out = SplatData.zeroed(count, shDegree: degree);
  final view = ByteData.sublistView(bytes);
  final bounds = Float64List(18);
  final q = Float64List(4);
  for (var i = 0; i < count; i++) {
    if (i % kCompressedPlyChunkSize == 0) {
      final base =
          chunk.dataOffset + (i ~/ kCompressedPlyChunkSize) * chunk.stride;
      for (var k = 0; k < 12; k++) {
        bounds[k] = view.getFloat32(base + chunkOffsets[k], Endian.little);
      }
      for (var k = 0; k < colorOffsets.length; k++) {
        bounds[12 + k] = view.getFloat32(base + colorOffsets[k], Endian.little);
      }
    }
    final record = vertex.dataOffset + i * vertex.stride;
    final p = i * 3;

    // 11, 10 and 11 bits, x in the high bits.
    final position = view.getUint32(record + positionOffset, Endian.little);
    out.positions[p] = _lerp(bounds[0], bounds[3], (position >>> 21) / 2047.0);
    out.positions[p + 1] = _lerp(
      bounds[1],
      bounds[4],
      ((position >>> 11) & 0x3FF) / 1023.0,
    );
    out.positions[p + 2] = _lerp(
      bounds[2],
      bounds[5],
      (position & 0x7FF) / 2047.0,
    );

    final scale = view.getUint32(record + scaleOffset, Endian.little);
    out.scales[p] = math.exp(
      _lerp(bounds[6], bounds[9], (scale >>> 21) / 2047.0),
    );
    out.scales[p + 1] = math.exp(
      _lerp(bounds[7], bounds[10], ((scale >>> 11) & 0x3FF) / 1023.0),
    );
    out.scales[p + 2] = math.exp(
      _lerp(bounds[8], bounds[11], (scale & 0x7FF) / 2047.0),
    );

    final color = view.getUint32(record + colorOffset, Endian.little);
    var r = (color >>> 24) / 255.0;
    var g = ((color >>> 16) & 0xFF) / 255.0;
    var b = ((color >>> 8) & 0xFF) / 255.0;
    if (hasColorBounds) {
      r = _lerp(bounds[12], bounds[15], r);
      g = _lerp(bounds[13], bounds[16], g);
      b = _lerp(bounds[14], bounds[17], b);
    }
    // Already the displayed base color, one half plus the scaled degree-0
    // coefficient.
    out.colors[p] = r;
    out.colors[p + 1] = g;
    out.colors[p + 2] = b;
    out.opacities[i] = (color & 0xFF) / 255.0;

    // The largest component's index in the top two bits, counted in
    // w, x, y, z order, then the other three in that order.
    final rotation = view.getUint32(record + rotationOffset, Endian.little);
    final largest = rotation >>> 30;
    final a = (((rotation >>> 20) & 0x3FF) / 1023.0 - 0.5) * math.sqrt2;
    final b2 = (((rotation >>> 10) & 0x3FF) / 1023.0 - 0.5) * math.sqrt2;
    final c = ((rotation & 0x3FF) / 1023.0 - 0.5) * math.sqrt2;
    final m = math.sqrt(math.max(0.0, 1.0 - (a * a + b2 * b2 + c * c)));
    switch (largest) {
      case 0:
        q
          ..[0] = m
          ..[1] = a
          ..[2] = b2
          ..[3] = c;
      case 1:
        q
          ..[0] = a
          ..[1] = m
          ..[2] = b2
          ..[3] = c;
      case 2:
        q
          ..[0] = a
          ..[1] = b2
          ..[2] = m
          ..[3] = c;
      default:
        q
          ..[0] = a
          ..[1] = b2
          ..[2] = c
          ..[3] = m;
    }
    // q is w, x, y, z.
    writeSplatRotation(out.rotations, i, q[1], q[2], q[3], q[0]);
  }

  final outSh = out.sh;
  if (outSh != null && sh != null) {
    final kept = SplatData.shRestCoeffCount(degree);
    // Properties are f_rest_0 and on in record order, every red coefficient,
    // then green, then blue.
    final offsets = [
      for (var k = 0; k < restPerChannel * 3; k++)
        require(sh, 'f_rest_$k', PlyScalar.uint8).offset,
    ];
    for (var i = 0; i < count; i++) {
      final record = sh.dataOffset + i * sh.stride;
      final dst = i * kept * 3;
      for (var c = 0; c < kept; c++) {
        for (var channel = 0; channel < 3; channel++) {
          final byte = bytes[record + offsets[channel * restPerChannel + c]];
          // The center of the byte's bucket, with the ends pinned, the
          // inverse of the writer's quantization over -4 to 4.
          final n = byte == 0
              ? 0.0
              : (byte == 255 ? 1.0 : (byte + 0.5) / 256.0);
          outSh[dst + c * 3 + channel] = (n - 0.5) * 8.0;
        }
      }
    }
  }
  return cullSplatsByAlpha(out, options.alphaCullThreshold);
}

double _lerp(double a, double b, double t) => a * (1.0 - t) + b * t;
