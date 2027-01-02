// Helpers shared by the splat file decoders.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/splats/splat_data.dart';

/// The degree-0 spherical-harmonic basis constant.
const double kSplatShC0 = 0.28209479177387814;

/// Rest coefficients per color channel a file of SH degree [degree] stores
/// (0, 3, 8, 15, 24 for degrees 0 to 4).
int splatRestCoefficients(int degree) => (degree + 1) * (degree + 1) - 1;

/// The SH degree whose rest coefficient count per channel is [count], or
/// null when no degree has that many.
int? splatDegreeOfRestCount(int count) => switch (count) {
  0 => 0,
  3 => 1,
  8 => 2,
  15 => 3,
  24 => 4,
  _ => null,
};

/// The degree the engine keeps of a file's [fileDegree], at most [maxDegree]
/// and at most 2, the highest the splat shader evaluates.
int keptSplatDegree(int fileDegree, int maxDegree) =>
    math.max(0, math.min(math.min(fileDegree, maxDegree), 2));

/// A little-endian unsigned 32-bit read that stays positive on the web.
int readUint32(Uint8List bytes, int offset) =>
    bytes[offset] +
    bytes[offset + 1] * 0x100 +
    bytes[offset + 2] * 0x10000 +
    bytes[offset + 3] * 0x1000000;

/// A little-endian unsigned 64-bit read, exact below 2^53.
int readUint64(Uint8List bytes, int offset) =>
    readUint32(bytes, offset) + readUint32(bytes, offset + 4) * 4294967296;

/// Writes a quaternion into [rotations] at splat [index] as `x, y, z, w`,
/// normalized. A zero quaternion becomes the identity.
void writeSplatRotation(
  Float32List rotations,
  int index,
  double x,
  double y,
  double z,
  double w,
) {
  final length = math.sqrt(x * x + y * y + z * z + w * w);
  final o = index * 4;
  if (length < 1e-12) {
    rotations[o] = 0;
    rotations[o + 1] = 0;
    rotations[o + 2] = 0;
    rotations[o + 3] = 1;
    return;
  }
  final inv = 1.0 / length;
  rotations[o] = x * inv;
  rotations[o + 1] = y * inv;
  rotations[o + 2] = z * inv;
  rotations[o + 3] = w * inv;
}

/// [data] without the splats whose opacity is under [threshold], or [data]
/// itself when every splat stays.
SplatData cullSplatsByAlpha(SplatData data, double threshold) {
  final count = data.count;
  var kept = 0;
  for (var i = 0; i < count; i++) {
    if (data.opacities[i] >= threshold) kept++;
  }
  if (kept == count) return data;
  final out = SplatData.zeroed(kept, shDegree: data.shDegree);
  final sh = data.sh, outSh = out.sh;
  final shStride = SplatData.shRestCoeffCount(data.shDegree) * 3;
  var w = 0;
  for (var i = 0; i < count; i++) {
    if (data.opacities[i] < threshold) continue;
    out.positions.setRange(w * 3, w * 3 + 3, data.positions, i * 3);
    out.scales.setRange(w * 3, w * 3 + 3, data.scales, i * 3);
    out.colors.setRange(w * 3, w * 3 + 3, data.colors, i * 3);
    out.rotations.setRange(w * 4, w * 4 + 4, data.rotations, i * 4);
    out.opacities[w] = data.opacities[i];
    if (sh != null && outSh != null) {
      outSh.setRange(w * shStride, (w + 1) * shStride, sh, i * shStride);
    }
    w++;
  }
  return out;
}
