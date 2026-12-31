import 'dart:math' as math;
import 'dart:typed_data';

import 'package:meta/meta.dart';

import 'package:scene3d/src/splats/ply_header.dart';
import 'package:scene3d/src/splats/splat_compressed_ply.dart';
import 'package:scene3d/src/splats/splat_data.dart';
import 'package:scene3d/src/splats/splat_gltf.dart';
import 'package:scene3d/src/splats/splat_sog.dart';
import 'package:scene3d/src/splats/splat_spz.dart';

/// The splat file formats the runtime loader understands.
///
/// Each file keeps the frame it was written in. Captures in the training
/// layout and the formats converted from it ([ply], [splat], [compressedPly],
/// [sog]) are usually +Y down, so they want a half turn about X on their
/// node. A [gltf] is +Y up, as the engine is.
/// {@category Gaussian splatting}
enum SplatFormat {
  /// An uncompressed binary-little-endian PLY in the training interchange
  /// layout (`x y z ... f_dc_* f_rest_* opacity scale_* rot_*`).
  ply,

  /// The compact 32-byte-per-splat `.splat` layout common in web pipelines,
  /// float position and scale, 8-bit color/opacity, 8-bit quaternion.
  splat,

  /// A PLY whose splats are quantized against the bounds of chunks of 256,
  /// four 32-bit words each, with optional 8-bit spherical harmonics
  /// (`.compressed.ply`).
  compressedPly,

  /// The `.spz` layout, gzip or Zstandard over 24-bit fixed point positions
  /// and byte-sized attributes, file versions 1 to 4.
  spz,

  /// The `.sog` layout, a zip of `meta.json` and lossless images holding a
  /// splat a pixel, versions 1 to 3. A loose `meta.json` beside its images
  /// loads through `GaussianSplats.fromAsset`.
  sog,

  /// A glTF (`.glb`, or `.gltf` with embedded buffers) whose primitive
  /// carries the `KHR_gaussian_splatting` extension, as plain accessors or
  /// as an SPZ file through `KHR_gaussian_splatting_compression_spz_2`.
  gltf,
}

/// Options applied while decoding a splat file.
class SplatDecodeOptions {
  const SplatDecodeOptions({
    this.alphaCullThreshold = 1.0 / 255.0,
    this.maxShDegree = 2,
    this.mirrorZ = false,
    this.stride = 1,
    this.orderByImportance = false,
  }) : assert(stride >= 1);

  /// Splats whose decoded opacity falls below this are dropped at load.
  final double alphaCullThreshold;

  /// The highest spherical-harmonic degree to keep (0 to 2). Coefficients
  /// beyond it are discarded at load, saving GPU memory.
  final int maxShDegree;

  /// Reflects the decoded set across its local `z = 0` plane (see
  /// [mirrorSplatsZ]), for sets authored under the legacy left-handed
  /// convention.
  final bool mirrorZ;

  /// Keeps one splat in every [stride], for a coarse first pass over a file.
  /// The training PLY and `.splat` layouts skip the rest without reading
  /// them.
  final int stride;

  /// Reorders the set from its largest, most opaque splats to its smallest
  /// and faintest (see [orderSplatsByImportance]), so a prefix of it is a
  /// coarse form of the whole.
  final bool orderByImportance;
}

/// A decoded splat set together with its GPU-ready texel arrays.
///
/// Produced by [decodeSplats] (usually off-thread) and uploaded verbatim by
/// `GaussianSplats`.
class PackedSplats {
  PackedSplats({
    required this.data,
    required this.paramsTexels,
    required this.paramsWidth,
    required this.paramsHeight,
    this.shTexels,
    this.shWidth = 0,
    this.shHeight = 0,
    this.shStride = 0,
    this.fileColorSpace,
    this.orderedByImportance = false,
    this.stride = 1,
  });

  /// The decoded splat arrays (kept for sorting, bounds, and readback).
  final SplatData data;

  /// The color space the file states for its colors, or null for a format
  /// that states none.
  final SplatColorSpace? fileColorSpace;

  /// Whether [data] runs from its most important splat to its least, so a
  /// prefix of it is a coarse form of the set.
  final bool orderedByImportance;

  /// The stride the set was thinned by at decode, 1 for a whole set.
  final int stride;

  /// RGBA32F parameter texels, [kParamsTexelsPerSplat] per splat, laid out as
  /// `pos.xyz, opacity | cov.xx,xy,xz,yy | cov.yz,zz,0,0 | color.rgb, 0`.
  final Float32List paramsTexels;

  /// Parameter texture dimensions. The width is a power of two so the
  /// per-splat texel groups never straddle a row.
  final int paramsWidth;
  final int paramsHeight;

  /// RGBA32F texels for the rest-SH texture ([shStride] texels per splat,
  /// one coefficient's `r, g, b` per texel), or null when the set carries
  /// no rest coefficients.
  final Float32List? shTexels;
  final int shWidth;
  final int shHeight;

  /// Texels per splat in the SH texture, a power of two so groups never
  /// straddle rows (4 for degree 1, 8 for degree 2).
  final int shStride;
}

/// Texels per splat in the parameter texture.
const int kParamsTexelsPerSplat = 4;

/// The widest data texture the packer will emit. 4096 is universally
/// supported by the backends flutter_scene ships on.
const int kMaxSplatTextureWidth = 4096;

/// The degree-0 spherical-harmonic basis constant.
const double kShC0 = 0.28209479177387814;

/// Decodes [bytes] as [format] and packs the result into GPU-ready texel
/// arrays. Pure and allocation-only, so it can run on a background isolate
/// (`compute`).
///
/// [files] holds a loose SOG's `meta.json` and images by name, in place of
/// [bytes].
PackedSplats decodeSplats(
  Uint8List bytes,
  SplatFormat format, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
  Map<String, Uint8List>? files,
}) {
  SplatColorSpace? fileColorSpace;
  SplatData data;
  switch (format) {
    case SplatFormat.ply:
      data = parseSplatPly(bytes, options: options);
    case SplatFormat.splat:
      data = parseSplatFile(bytes, options: options);
    case SplatFormat.compressedPly:
      data = strideSplats(
        parseCompressedSplatPly(bytes, options: options),
        options.stride,
      );
    case SplatFormat.spz:
      data = strideSplats(
        parseSplatSpz(bytes, options: options),
        options.stride,
      );
    case SplatFormat.sog:
      data = strideSplats(
        files != null
            ? parseSplatSogFiles(files, options: options)
            : parseSplatSog(bytes, options: options),
        options.stride,
      );
    case SplatFormat.gltf:
      final gltf = parseSplatGltf(bytes, options: options);
      data = strideSplats(gltf.data, options.stride);
      fileColorSpace = gltf.colorSpace;
  }
  if (options.mirrorZ) mirrorSplatsZ(data);
  if (options.orderByImportance) data = orderSplatsByImportance(data);
  return packSplats(
    data,
    fileColorSpace: fileColorSpace,
    orderedByImportance: options.orderByImportance,
    stride: options.stride,
  );
}

/// [data] reordered from its most important splat to its least, where a
/// splat's importance is its opacity times the area of its footprint.
///
/// A renderer that draws only the first splats of the result draws the ones
/// that carry most of the picture, which is what makes a prefix of the set a
/// usable coarse form of it. Splats of equal importance keep their order.
SplatData orderSplatsByImportance(SplatData data) {
  final count = data.count;
  if (count < 2) return data;
  // Importance spans many orders of magnitude, so sort on its logarithm,
  // quantized to 16 bits, with a counting sort.
  final keys = Uint16List(count);
  var lo = double.infinity, hi = double.negativeInfinity;
  final logs = Float32List(count);
  for (var i = 0; i < count; i++) {
    final o = i * 3;
    final volume =
        data.scales[o].abs() *
        data.scales[o + 1].abs() *
        data.scales[o + 2].abs();
    // The two-thirds power of a volume is an area.
    final value =
        math.log(math.max(data.opacities[i], 1e-6)) +
        (2.0 / 3.0) * math.log(math.max(volume, 1e-30));
    logs[i] = value;
    if (value < lo) lo = value;
    if (value > hi) hi = value;
  }
  final scale = hi > lo ? 65535.0 / (hi - lo) : 0.0;
  final histogram = Uint32List(65536);
  for (var i = 0; i < count; i++) {
    // Descending, so the largest value takes key 0.
    final key = ((hi - logs[i]) * scale).toInt().clamp(0, 65535);
    keys[i] = key;
    histogram[key]++;
  }
  var sum = 0;
  for (var k = 0; k < 65536; k++) {
    final n = histogram[k];
    histogram[k] = sum;
    sum += n;
  }
  final order = Uint32List(count);
  for (var i = 0; i < count; i++) {
    order[histogram[keys[i]]++] = i;
  }
  return _permuteSplats(data, order, count);
}

/// Every [stride]th splat of [data], or [data] itself at a stride of 1.
SplatData strideSplats(SplatData data, int stride) {
  if (stride <= 1) return data;
  final kept = (data.count + stride - 1) ~/ stride;
  final order = Uint32List(kept);
  for (var i = 0; i < kept; i++) {
    order[i] = i * stride;
  }
  return _permuteSplats(data, order, kept);
}

// The splats of [data] at [order], the first [count] of it.
SplatData _permuteSplats(SplatData data, Uint32List order, int count) {
  final out = SplatData.zeroed(count, shDegree: data.shDegree);
  final sh = data.sh, outSh = out.sh;
  final shStride = SplatData.shRestCoeffCount(data.shDegree) * 3;
  for (var w = 0; w < count; w++) {
    final i = order[w];
    final s = i * 3, d = w * 3;
    out.positions[d] = data.positions[s];
    out.positions[d + 1] = data.positions[s + 1];
    out.positions[d + 2] = data.positions[s + 2];
    out.scales[d] = data.scales[s];
    out.scales[d + 1] = data.scales[s + 1];
    out.scales[d + 2] = data.scales[s + 2];
    out.colors[d] = data.colors[s];
    out.colors[d + 1] = data.colors[s + 1];
    out.colors[d + 2] = data.colors[s + 2];
    final q = i * 4, r = w * 4;
    out.rotations[r] = data.rotations[q];
    out.rotations[r + 1] = data.rotations[q + 1];
    out.rotations[r + 2] = data.rotations[q + 2];
    out.rotations[r + 3] = data.rotations[q + 3];
    out.opacities[w] = data.opacities[i];
    if (sh != null && outSh != null) {
      outSh.setRange(w * shStride, (w + 1) * shStride, sh, i * shStride);
    }
  }
  return out;
}

/// Reflects [data] in place across its local `z = 0` plane, `S = diag(1, 1,
/// -1)`, so a set authored in a left-handed frame lines up with the
/// right-handed world.
///
/// Positions negate z and rotations become `S R S` (x and y negate). Rest SH
/// coefficients whose basis function is odd in z negate, which in the
/// shader's order are the band-1 `z` term (rest index 1) and the band-2 `yz`
/// and `xz` terms (rest indices 4 and 6). Scales, colors, and opacities are
/// unchanged.
///
/// Mutates [data], so call it only on a freshly decoded set that nothing
/// else shares.
@visibleForTesting
void mirrorSplatsZ(SplatData data) {
  final count = data.count;
  final positions = data.positions;
  for (var i = 2; i < count * 3; i += 3) {
    positions[i] = -positions[i];
  }
  final rotations = data.rotations;
  for (var i = 0; i < count * 4; i += 4) {
    rotations[i] = -rotations[i];
    rotations[i + 1] = -rotations[i + 1];
  }
  final sh = data.sh;
  if (sh == null) return;
  final coeffs = SplatData.shRestCoeffCount(data.shDegree);
  const zOdd = [1, 4, 6];
  for (var i = 0; i < count; i++) {
    final base = i * coeffs * 3;
    for (final c in zOdd) {
      if (c >= coeffs) break;
      final o = base + c * 3;
      sh[o] = -sh[o];
      sh[o + 1] = -sh[o + 1];
      sh[o + 2] = -sh[o + 2];
    }
  }
}

/// The top-level `compute` entry point for [decodeSplats].
PackedSplats decodeSplatsForIsolate(
  ({
    Uint8List bytes,
    SplatFormat format,
    double alphaCullThreshold,
    int maxShDegree,
    bool mirrorZ,
    Map<String, Uint8List>? files,
    int stride,
  })
  args,
) {
  return decodeSplats(
    args.bytes,
    args.format,
    options: SplatDecodeOptions(
      alphaCullThreshold: args.alphaCullThreshold,
      maxShDegree: args.maxShDegree,
      mirrorZ: args.mirrorZ,
      stride: args.stride,
      orderByImportance: true,
    ),
    files: args.files,
  );
}

/// Parses a binary little-endian Gaussian-splat PLY.
///
/// Recognizes the training properties by name (`x`, `f_dc_0`, `f_rest_*`,
/// `opacity`, `scale_*`, `rot_*`) and skips others by stride. Applies the
/// training-space transforms, `exp` on scales, sigmoid on opacity,
/// `0.5 + C0 * f_dc` on the base color, and quaternion normalization.
SplatData parseSplatPly(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  final header = _parsePlyHeader(bytes);
  final props = header.properties;

  int require(String name) {
    final offset = props[name];
    if (offset == null) {
      throw FormatException('Splat PLY is missing property "$name".');
    }
    return offset;
  }

  final xOff = require('x'), yOff = require('y'), zOff = require('z');
  final dc0 = require('f_dc_0'),
      dc1 = require('f_dc_1'),
      dc2 = require('f_dc_2');
  final opacityOff = require('opacity');
  final s0 = require('scale_0'),
      s1 = require('scale_1'),
      s2 = require('scale_2');
  final r0 = require('rot_0'),
      r1 = require('rot_1'),
      r2 = require('rot_2'),
      r3 = require('rot_3');

  // The f_rest count determines the file's SH degree. The PLY stores rest
  // coefficients channel-major (all R coefficients, then G, then B).
  var fileRest = 0;
  while (props.containsKey('f_rest_$fileRest')) {
    fileRest++;
  }
  final restPerChannel = fileRest ~/ 3;
  final fileDegree = switch (restPerChannel) {
    0 => 0,
    3 => 1,
    8 => 2,
    15 => 3,
    _ => throw FormatException(
      'Splat PLY has an unexpected f_rest count ($fileRest).',
    ),
  };
  final degree = math.min(math.min(fileDegree, options.maxShDegree), 2);
  final keptRest = SplatData.shRestCoeffCount(degree);

  final stride = header.strideInBytes;
  final view = ByteData.sublistView(bytes, header.dataOffset);
  final total = header.vertexCount;
  if (view.lengthInBytes < total * stride) {
    throw FormatException('Splat PLY is truncated.');
  }

  // Count survivors of the alpha cull first, so the arrays allocate once.
  final step = options.stride;
  var kept = 0;
  for (var i = 0; i < total; i += step) {
    final op = _sigmoid(
      view.getFloat32(i * stride + opacityOff, Endian.little),
    );
    if (op >= options.alphaCullThreshold) kept++;
  }

  final out = SplatData.zeroed(kept, shDegree: degree);
  final sh = out.sh;
  final restBase = sh != null ? require('f_rest_0') : 0;
  var w = 0;
  for (var i = 0; i < total; i += step) {
    final base = i * stride;
    final opacity = _sigmoid(view.getFloat32(base + opacityOff, Endian.little));
    if (opacity < options.alphaCullThreshold) continue;

    final p = w * 3;
    out.positions[p] = view.getFloat32(base + xOff, Endian.little);
    out.positions[p + 1] = view.getFloat32(base + yOff, Endian.little);
    out.positions[p + 2] = view.getFloat32(base + zOff, Endian.little);

    out.scales[p] = math.exp(view.getFloat32(base + s0, Endian.little));
    out.scales[p + 1] = math.exp(view.getFloat32(base + s1, Endian.little));
    out.scales[p + 2] = math.exp(view.getFloat32(base + s2, Endian.little));

    out.colors[p] = 0.5 + kShC0 * view.getFloat32(base + dc0, Endian.little);
    out.colors[p + 1] =
        0.5 + kShC0 * view.getFloat32(base + dc1, Endian.little);
    out.colors[p + 2] =
        0.5 + kShC0 * view.getFloat32(base + dc2, Endian.little);

    // rot_0 is the scalar (w) in the training layout; store x, y, z, w.
    final qw = view.getFloat32(base + r0, Endian.little);
    final qx = view.getFloat32(base + r1, Endian.little);
    final qy = view.getFloat32(base + r2, Endian.little);
    final qz = view.getFloat32(base + r3, Endian.little);
    final qn = math.sqrt(qw * qw + qx * qx + qy * qy + qz * qz);
    final inv = qn > 0 ? 1.0 / qn : 0.0;
    final q = w * 4;
    out.rotations[q] = qx * inv;
    out.rotations[q + 1] = qy * inv;
    out.rotations[q + 2] = qz * inv;
    out.rotations[q + 3] = qw * inv;

    out.opacities[w] = opacity;

    if (sh != null) {
      final shOut = w * keptRest * 3;
      for (var c = 0; c < keptRest; c++) {
        for (var ch = 0; ch < 3; ch++) {
          // Channel-major in the file, so coefficient c of channel ch lands
          // at rest index ch * restPerChannel + c.
          sh[shOut + c * 3 + ch] = view.getFloat32(
            base + restBase + (ch * restPerChannel + c) * 4,
            Endian.little,
          );
        }
      }
    }
    w++;
  }
  return out;
}

/// Parses the 32-byte-per-splat `.splat` layout.
///
/// Colors and opacity are 8-bit (color already includes the degree-0 SH
/// term); the quaternion is 8-bit with the scalar first, matching the
/// training PLY's `rot_*` order. The format carries no rest SH.
SplatData parseSplatFile(
  Uint8List bytes, {
  SplatDecodeOptions options = const SplatDecodeOptions(),
}) {
  const stride = 32;
  if (bytes.length % stride != 0) {
    throw FormatException('.splat data length is not a multiple of 32.');
  }
  final total = bytes.length ~/ stride;
  final view = ByteData.sublistView(bytes);

  final step = options.stride;
  var kept = 0;
  for (var i = 0; i < total; i += step) {
    if (bytes[i * stride + 27] / 255.0 >= options.alphaCullThreshold) kept++;
  }

  final out = SplatData.zeroed(kept);
  var w = 0;
  for (var i = 0; i < total; i += step) {
    final base = i * stride;
    final opacity = bytes[base + 27] / 255.0;
    if (opacity < options.alphaCullThreshold) continue;

    final p = w * 3;
    out.positions[p] = view.getFloat32(base, Endian.little);
    out.positions[p + 1] = view.getFloat32(base + 4, Endian.little);
    out.positions[p + 2] = view.getFloat32(base + 8, Endian.little);
    out.scales[p] = view.getFloat32(base + 12, Endian.little);
    out.scales[p + 1] = view.getFloat32(base + 16, Endian.little);
    out.scales[p + 2] = view.getFloat32(base + 20, Endian.little);
    out.colors[p] = bytes[base + 24] / 255.0;
    out.colors[p + 1] = bytes[base + 25] / 255.0;
    out.colors[p + 2] = bytes[base + 26] / 255.0;
    out.opacities[w] = opacity;

    final qw = (bytes[base + 28] - 128) / 128.0;
    final qx = (bytes[base + 29] - 128) / 128.0;
    final qy = (bytes[base + 30] - 128) / 128.0;
    final qz = (bytes[base + 31] - 128) / 128.0;
    final qn = math.sqrt(qw * qw + qx * qx + qy * qy + qz * qz);
    final inv = qn > 0 ? 1.0 / qn : 0.0;
    final q = w * 4;
    out.rotations[q] = qx * inv;
    out.rotations[q + 1] = qy * inv;
    out.rotations[q + 2] = qz * inv;
    out.rotations[q + 3] = qw * inv;
    w++;
  }
  return out;
}

/// Packs [data] into the RGBA32F texel arrays the splat shaders fetch.
///
/// The 3D covariance is precomputed here (`M = R * S`, `Sigma = M * Mt`) so
/// the vertex shader fetches six floats instead of rebuilding it from the
/// quaternion and scales per vertex.
PackedSplats packSplats(
  SplatData data, {
  SplatColorSpace? fileColorSpace,
  bool orderedByImportance = false,
  int stride = 1,
}) {
  final count = data.count;
  final paramsWidth = _textureWidthFor(count * kParamsTexelsPerSplat);
  final paramsHeight = math.max(
    1,
    ((count * kParamsTexelsPerSplat) / paramsWidth).ceil(),
  );
  _checkTextureHeight(paramsHeight, 'parameter');
  final params = Float32List(paramsWidth * paramsHeight * 4);

  for (var i = 0; i < count; i++) {
    final p = i * 3, q = i * 4;
    final sx = data.scales[p], sy = data.scales[p + 1], sz = data.scales[p + 2];
    final x = data.rotations[q],
        y = data.rotations[q + 1],
        z = data.rotations[q + 2],
        w = data.rotations[q + 3];

    // Rotation matrix from the unit quaternion, columns scaled by S.
    final m00 = (1 - 2 * (y * y + z * z)) * sx;
    final m01 = (2 * (x * y - w * z)) * sy;
    final m02 = (2 * (x * z + w * y)) * sz;
    final m10 = (2 * (x * y + w * z)) * sx;
    final m11 = (1 - 2 * (x * x + z * z)) * sy;
    final m12 = (2 * (y * z - w * x)) * sz;
    final m20 = (2 * (x * z - w * y)) * sx;
    final m21 = (2 * (y * z + w * x)) * sy;
    final m22 = (1 - 2 * (x * x + y * y)) * sz;

    final covXX = m00 * m00 + m01 * m01 + m02 * m02;
    final covXY = m00 * m10 + m01 * m11 + m02 * m12;
    final covXZ = m00 * m20 + m01 * m21 + m02 * m22;
    final covYY = m10 * m10 + m11 * m11 + m12 * m12;
    final covYZ = m10 * m20 + m11 * m21 + m12 * m22;
    final covZZ = m20 * m20 + m21 * m21 + m22 * m22;

    final o = i * kParamsTexelsPerSplat * 4;
    params[o] = data.positions[p];
    params[o + 1] = data.positions[p + 1];
    params[o + 2] = data.positions[p + 2];
    params[o + 3] = data.opacities[i];
    params[o + 4] = covXX;
    params[o + 5] = covXY;
    params[o + 6] = covXZ;
    params[o + 7] = covYY;
    params[o + 8] = covYZ;
    params[o + 9] = covZZ;
    // o+10, o+11 reserved.
    params[o + 12] = data.colors[p];
    params[o + 13] = data.colors[p + 1];
    params[o + 14] = data.colors[p + 2];
    // o+15 reserved.
  }

  Float32List? shTexels;
  var shWidth = 0, shHeight = 0, shStride = 0;
  final sh = data.sh;
  if (sh != null && data.shDegree > 0) {
    final coeffs = SplatData.shRestCoeffCount(data.shDegree);
    // Pad the per-splat group to a power of two so groups never straddle a
    // row of the power-of-two-wide texture.
    shStride = coeffs <= 4 ? 4 : 8;
    shWidth = _textureWidthFor(count * shStride);
    shHeight = math.max(1, ((count * shStride) / shWidth).ceil());
    _checkTextureHeight(shHeight, 'spherical-harmonics');
    shTexels = Float32List(shWidth * shHeight * 4);
    for (var i = 0; i < count; i++) {
      final src = i * coeffs * 3;
      final dst = i * shStride * 4;
      for (var c = 0; c < coeffs; c++) {
        shTexels[dst + c * 4] = sh[src + c * 3];
        shTexels[dst + c * 4 + 1] = sh[src + c * 3 + 1];
        shTexels[dst + c * 4 + 2] = sh[src + c * 3 + 2];
      }
    }
  }

  return PackedSplats(
    data: data,
    paramsTexels: params,
    paramsWidth: paramsWidth,
    paramsHeight: paramsHeight,
    shTexels: shTexels,
    shWidth: shWidth,
    shHeight: shHeight,
    shStride: shStride,
    fileColorSpace: fileColorSpace,
    orderedByImportance: orderedByImportance,
    stride: stride,
  );
}

/// The format of [bytes] by their leading bytes, falling back to [fallback]
/// and then to the headerless `.splat` layout.
///
/// A PLY is told apart by its header, compressed when it has a `chunk`
/// element. A zip reads as a SOG, a gzip stream or the `NGSP` magic as SPZ,
/// and the `glTF` magic or a JSON object as glTF.
SplatFormat sniffSplatFormat(Uint8List bytes, {SplatFormat? fallback}) {
  if (bytes.length >= 4 &&
      bytes[0] == 0x70 && // p
      bytes[1] == 0x6C && // l
      bytes[2] == 0x79 && // y
      (bytes[3] == 0x0A || bytes[3] == 0x0D)) {
    try {
      if (isCompressedSplatPly(parsePlyHeader(bytes))) {
        return SplatFormat.compressedPly;
      }
    } on FormatException {
      // The training-layout parser reports what is wrong with the header.
    }
    return SplatFormat.ply;
  }
  if (looksLikeZip(bytes)) return SplatFormat.sog;
  if (looksLikeSpz(bytes)) return SplatFormat.spz;
  if (looksLikeGlb(bytes)) return SplatFormat.gltf;
  return fallback ?? SplatFormat.splat;
}

/// The format a file named [path] is expected to hold by its extension, or
/// null for an extension no splat format uses.
SplatFormat? splatFormatOfPath(String path) {
  final name = path.toLowerCase();
  final query = name.indexOf('?');
  final bare = query < 0 ? name : name.substring(0, query);
  if (bare.endsWith('.compressed.ply')) return SplatFormat.compressedPly;
  if (bare.endsWith('.ply')) return SplatFormat.ply;
  if (bare.endsWith('.splat')) return SplatFormat.splat;
  if (bare.endsWith('.spz')) return SplatFormat.spz;
  if (bare.endsWith('.sog') || bare.endsWith('meta.json')) {
    return SplatFormat.sog;
  }
  if (bare.endsWith('.glb') || bare.endsWith('.gltf')) return SplatFormat.gltf;
  return null;
}

double _sigmoid(double x) => 1.0 / (1.0 + math.exp(-x));

/// The smallest power-of-two width (at least 4, at most
/// [kMaxSplatTextureWidth]) that keeps the texture roughly square.
int _textureWidthFor(int texels) {
  var width = 4;
  while (width < kMaxSplatTextureWidth && width * width < texels) {
    width *= 2;
  }
  return width;
}

void _checkTextureHeight(int height, String label) {
  if (height > kMaxSplatTextureWidth) {
    // TODO(splats): split giant sets across multiple textures instead of
    // rejecting them; 4096x4096 holds ~4.2M splats per texture today.
    throw ArgumentError(
      'Splat set is too large for one $label texture '
      '(height $height exceeds $kMaxSplatTextureWidth rows).',
    );
  }
}

class _PlyHeader {
  _PlyHeader({
    required this.vertexCount,
    required this.strideInBytes,
    required this.dataOffset,
    required this.properties,
  });

  final int vertexCount;
  final int strideInBytes;
  final int dataOffset;

  /// Byte offset of each float property within a vertex record.
  final Map<String, int> properties;
}

_PlyHeader _parsePlyHeader(Uint8List bytes) {
  // The header is ASCII, terminated by "end_header\n".
  final headerEnd = _indexOfSequence(bytes, 'end_header\n'.codeUnits);
  if (headerEnd < 0) {
    throw FormatException('PLY header is missing end_header.');
  }
  final dataOffset = headerEnd + 'end_header\n'.length;
  final header = String.fromCharCodes(bytes.sublist(0, headerEnd));
  final lines = header.split(RegExp(r'\r?\n'));

  if (lines.isEmpty || lines.first.trim() != 'ply') {
    throw FormatException('Not a PLY file.');
  }

  var vertexCount = -1;
  var inVertexElement = false;
  var stride = 0;
  final properties = <String, int>{};
  var sawFormat = false;

  const sizes = {
    'float': 4,
    'float32': 4,
    'double': 8,
    'float64': 8,
    'char': 1,
    'int8': 1,
    'uchar': 1,
    'uint8': 1,
    'short': 2,
    'int16': 2,
    'ushort': 2,
    'uint16': 2,
    'int': 4,
    'int32': 4,
    'uint': 4,
    'uint32': 4,
  };

  for (final raw in lines.skip(1)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('comment')) continue;
    final parts = line.split(RegExp(r'\s+'));
    switch (parts[0]) {
      case 'format':
        if (parts.length < 2 || parts[1] != 'binary_little_endian') {
          throw FormatException(
            'Only binary little-endian splat PLYs are supported '
            '(got "${parts.length > 1 ? parts[1] : ''}").',
          );
        }
        sawFormat = true;
      case 'element':
        inVertexElement = parts.length >= 3 && parts[1] == 'vertex';
        if (inVertexElement) {
          vertexCount = int.parse(parts[2]);
        } else if (vertexCount >= 0) {
          // Properties of a later element would corrupt the stride; the
          // vertex element must come first (it does in training output).
          break;
        }
      case 'property':
        if (!inVertexElement) continue;
        if (parts[1] == 'list') {
          throw FormatException('List properties are not supported.');
        }
        final size = sizes[parts[1]];
        if (size == null) {
          throw FormatException('Unknown PLY property type "${parts[1]}".');
        }
        if (size == 4 && (parts[1] == 'float' || parts[1] == 'float32')) {
          properties[parts[2]] = stride;
        }
        stride += size;
    }
  }
  if (!sawFormat || vertexCount < 0) {
    throw FormatException('PLY header is missing format or vertex element.');
  }
  return _PlyHeader(
    vertexCount: vertexCount,
    strideInBytes: stride,
    dataOffset: dataOffset,
    properties: properties,
  );
}

int _indexOfSequence(Uint8List haystack, List<int> needle) {
  final limit = math.min(haystack.length - needle.length, 64 * 1024);
  outer:
  for (var i = 0; i <= limit; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
