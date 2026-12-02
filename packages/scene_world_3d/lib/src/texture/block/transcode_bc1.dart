// Transcodes our 4x4 block format to BC1 (DXT1), the desktop BC-family block
// format, plus a CPU decoder used for testing.
//
// BC1 is 8 bytes per 4x4 block: two RGB565 endpoints then sixteen 2-bit
// indices. When color0 > color1 (as unsigned 16-bit) the block is opaque
// 4-color; otherwise it is 3-color-plus-transparent. We always emit the
// 4-color form so output stays opaque (BC1 carries no real alpha; textures
// with alpha transcode to BC3, which reuses this color block).
// TODO(texture-compression): add BC7 for higher quality on desktop.

import 'dart:typed_data';

import 'package:scene_world_3d/src/texture/block/universal_block.dart';

/// Bytes per BC1 block.
const int kBc1BlockBytes = 8;

// Maps a packed 2-texel 4-bit weight byte `(w0 | (w1 << 4))` to its 4-bit BC1
// index pair `(idx0 | (idx1 << 2))`. BC1 points sit at 0, 1/3, 2/3, 1 (indices
// 0, 2, 3, 1), so 4-bit weights w/15 cross the midpoints at w=2/3, 7/8, 12/13.
final Uint8List _bc1WeightLutNormal = _buildBc1WeightLut(swapped: false);
final Uint8List _bc1WeightLutSwapped = _buildBc1WeightLut(swapped: true);

Uint8List _buildBc1WeightLut({required bool swapped}) {
  const normalIndices = [0, 0, 0, 2, 2, 2, 2, 2, 3, 3, 3, 3, 3, 1, 1, 1];
  const swappedIndices = [1, 1, 1, 3, 3, 3, 3, 3, 2, 2, 2, 2, 2, 0, 0, 0];
  final indices = swapped ? swappedIndices : normalIndices;
  final lut = Uint8List(256);
  for (var b = 0; b < 256; b++) {
    lut[b] = indices[b & 0x0F] | (indices[(b >> 4) & 0x0F] << 2);
  }
  return lut;
}

/// Transcodes packed universal blocks to packed BC1 blocks. [blockCount] is the
/// number of 4x4 blocks in [blocks].
Uint8List transcodeUniversalToBc1(Uint8List blocks, int blockCount) {
  final out = Uint8List(blockCount * kBc1BlockBytes);
  for (var b = 0; b < blockCount; b++) {
    transcodeUniversalBlockToBc1(
      blocks,
      b * kBlockBytes,
      out,
      b * kBc1BlockBytes,
    );
  }
  return out;
}

/// Writes one universal block's color line as an 8-byte BC1 block at
/// [out]+[oi]. Also used as the color half of a BC3 block.
void transcodeUniversalBlockToBc1(
  Uint8List src,
  int si,
  Uint8List out,
  int oi,
) {
  // Endpoints, as RGB565.
  var c0 = _pack565(src[si], src[si + 1], src[si + 2]);
  var c1 = _pack565(src[si + 4], src[si + 5], src[si + 6]);
  // Near-flat blocks can quantize both endpoints to the same 565 value while
  // the weights stay nonzero. Equal endpoints select the 3-color mode
  // (color0 <= color1), where index 3 decodes as transparent black, so any
  // weight in the index-3 band would punch a hole in an opaque texture. The
  // block is a single color, so emit index 0 everywhere.
  if (c0 == c1) {
    out[oi] = c0 & 0xFF;
    out[oi + 1] = (c0 >> 8) & 0xFF;
    out[oi + 2] = c1 & 0xFF;
    out[oi + 3] = (c1 >> 8) & 0xFF;
    out[oi + 4] = 0;
    out[oi + 5] = 0;
    out[oi + 6] = 0;
    out[oi + 7] = 0;
    return;
  }
  // 4-color (opaque) mode requires color0 > color1. If swapped, flip the
  // weight direction below.
  final swapped = c0 < c1;
  if (swapped) {
    final t = c0;
    c0 = c1;
    c1 = t;
  }
  out[oi] = c0 & 0xFF;
  out[oi + 1] = (c0 >> 8) & 0xFF;
  out[oi + 2] = c1 & 0xFF;
  out[oi + 3] = (c1 >> 8) & 0xFF;

  // Map each packed pair of 4-bit weights to its 2-bit BC1 index pair via LUT.
  final lut = swapped ? _bc1WeightLutSwapped : _bc1WeightLutNormal;
  out[oi + 4] = lut[src[si + 8]] | (lut[src[si + 9]] << 4);
  out[oi + 5] = lut[src[si + 10]] | (lut[src[si + 11]] << 4);
  out[oi + 6] = lut[src[si + 12]] | (lut[src[si + 13]] << 4);
  out[oi + 7] = lut[src[si + 14]] | (lut[src[si + 15]] << 4);
}

int _pack565(int r, int g, int b) =>
    ((r >> 3) << 11) | ((g >> 2) << 5) | (b >> 3);

({int r, int g, int b}) _unpack565(int c) {
  final r5 = (c >> 11) & 0x1F;
  final g6 = (c >> 5) & 0x3F;
  final b5 = c & 0x1F;
  // Expand to 8 bits with bit replication, matching standard BC1 decoders.
  return (
    r: (r5 << 3) | (r5 >> 2),
    g: (g6 << 2) | (g6 >> 4),
    b: (b5 << 3) | (b5 >> 2),
  );
}

/// Decodes packed BC1 blocks to rgba8, dropping the replicated edge texels of
/// partial blocks. For tests and the no-GPU reference path.
Uint8List decodeBc1ToRgba8(Uint8List bc1, int width, int height) {
  final blocksX = (width + kBlockDim - 1) ~/ kBlockDim;
  final blocksY = (height + kBlockDim - 1) ~/ kBlockDim;
  final out = Uint8List(width * height * 4);
  for (var by = 0; by < blocksY; by++) {
    for (var bx = 0; bx < blocksX; bx++) {
      final bi = (by * blocksX + bx) * kBc1BlockBytes;
      final c0 = bc1[bi] | (bc1[bi + 1] << 8);
      final c1 = bc1[bi + 2] | (bc1[bi + 3] << 8);
      final e0 = _unpack565(c0);
      final e1 = _unpack565(c1);
      final palette = <List<int>>[
        [e0.r, e0.g, e0.b, 255],
        [e1.r, e1.g, e1.b, 255],
        if (c0 > c1) ...[
          [
            (2 * e0.r + e1.r) ~/ 3,
            (2 * e0.g + e1.g) ~/ 3,
            (2 * e0.b + e1.b) ~/ 3,
            255,
          ],
          [
            (e0.r + 2 * e1.r) ~/ 3,
            (e0.g + 2 * e1.g) ~/ 3,
            (e0.b + 2 * e1.b) ~/ 3,
            255,
          ],
        ] else ...[
          [(e0.r + e1.r) ~/ 2, (e0.g + e1.g) ~/ 2, (e0.b + e1.b) ~/ 2, 255],
          [0, 0, 0, 0],
        ],
      ];
      final bits =
          bc1[bi + 4] |
          (bc1[bi + 5] << 8) |
          (bc1[bi + 6] << 16) |
          (bc1[bi + 7] << 24);
      for (var ty = 0; ty < kBlockDim; ty++) {
        final dy = by * kBlockDim + ty;
        if (dy >= height) break;
        for (var tx = 0; tx < kBlockDim; tx++) {
          final dx = bx * kBlockDim + tx;
          if (dx >= width) continue;
          final i = ty * kBlockDim + tx;
          final color = palette[(bits >> (i * 2)) & 0x3];
          final dst = (dy * width + dx) * 4;
          out[dst] = color[0];
          out[dst + 1] = color[1];
          out[dst + 2] = color[2];
          out[dst + 3] = color[3];
        }
      }
    }
  }
  return out;
}
