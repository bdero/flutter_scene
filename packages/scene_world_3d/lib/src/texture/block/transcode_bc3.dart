// Transcodes our 4x4 block format to BC3 (DXT5), the desktop BC-family block
// format for textures with alpha, plus a CPU decoder used for testing.
//
// BC3 is 16 bytes per 4x4 block: an 8-byte alpha block (two 8-bit alpha
// endpoints then sixteen 3-bit indices, LSB-first) followed by the 8-byte BC1
// color block (whose 3-color-plus-transparent mode is disabled in BC3, so any
// endpoint order decodes as 4-color). The alpha endpoints come straight from
// the universal block's alpha line; alpha shares the color weights, matching
// how the universal block stores them.

import 'dart:typed_data';

import 'package:scene_world_3d/src/texture/block/transcode_bc1.dart';
import 'package:scene_world_3d/src/texture/block/universal_block.dart';

/// Bytes per BC3 block.
const int kBc3BlockBytes = 16;

/// Transcodes packed universal blocks to packed BC3 blocks. [blockCount] is
/// the number of 4x4 blocks in [blocks].
Uint8List transcodeUniversalToBc3(Uint8List blocks, int blockCount) {
  final out = Uint8List(blockCount * kBc3BlockBytes);
  for (var b = 0; b < blockCount; b++) {
    final si = b * kBlockBytes;
    final oi = b * kBc3BlockBytes;

    var a0 = blocks[si + 3];
    var a1 = blocks[si + 7];
    if (a0 == a1) {
      // Equal endpoints encode as-is; `out` is zero-initialized so index bytes
      // oi+2..oi+7 stay 0 (every texel decodes to a0).
      out[oi] = a0;
      out[oi + 1] = a1;
    } else {
      // The 8-interpolant mode requires alpha0 > alpha1.
      final swapped = a0 < a1;
      if (swapped) {
        final t = a0;
        a0 = a1;
        a1 = t;
      }
      out[oi] = a0;
      out[oi + 1] = a1;

      // Six evenly spaced lerps from a0 to a1, kept in locals to avoid a
      // per-block list allocation.
      final p2 = (6 * a0 + a1) ~/ 7;
      final p3 = (5 * a0 + 2 * a1) ~/ 7;
      final p4 = (4 * a0 + 3 * a1) ~/ 7;
      final p5 = (3 * a0 + 4 * a1) ~/ 7;
      final p6 = (2 * a0 + 5 * a1) ~/ 7;
      final p7 = (a0 + 6 * a1) ~/ 7;
      final da = a1 - a0; // strictly negative since a0 > a1

      // Pack 16 x 3-bit indices LSB-first into two 24-bit ints (exact on web).
      var lo = 0;
      var hi = 0;
      final wBase = si + 8;
      for (var i = 0; i < 16; i++) {
        final byte = blocks[wBase + (i >> 1)];
        final rawW = (i & 1) == 0 ? byte & 0x0F : (byte >> 4) & 0x0F;
        final w = swapped ? 15 - rawW : rawW;
        // Exact integer rounding for `(a0 + da * (w / 15.0)).round()` when
        // da < 0 (`-7 ~/ 15 == 0` handles w == 0).
        final target = a0 + ((da * w - 7) ~/ 15);
        var best = 0;
        var bestError = a0 - target;
        var error = target - a1;
        if (error < bestError) {
          bestError = error;
          best = 1;
        }
        error = p2 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          bestError = error;
          best = 2;
        }
        error = p3 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          bestError = error;
          best = 3;
        }
        error = p4 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          bestError = error;
          best = 4;
        }
        error = p5 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          bestError = error;
          best = 5;
        }
        error = p6 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          bestError = error;
          best = 6;
        }
        error = p7 - target;
        if (error < 0) error = -error;
        if (error < bestError) {
          best = 7;
        }
        if (i < 8) {
          lo |= best << (i * 3);
        } else {
          hi |= best << ((i - 8) * 3);
        }
      }
      out[oi + 2] = lo & 0xFF;
      out[oi + 3] = (lo >> 8) & 0xFF;
      out[oi + 4] = (lo >> 16) & 0xFF;
      out[oi + 5] = hi & 0xFF;
      out[oi + 6] = (hi >> 8) & 0xFF;
      out[oi + 7] = (hi >> 16) & 0xFF;
    }

    transcodeUniversalBlockToBc1(blocks, si, out, oi + 8);
  }
  return out;
}

/// Decodes packed BC3 blocks to rgba8, the CPU reference for tests.
Uint8List decodeBc3ToRgba8(Uint8List bc3, int width, int height) {
  final blocksX = (width + 3) ~/ 4;
  final blocksY = (height + 3) ~/ 4;
  final out = Uint8List(width * height * 4);
  for (var by = 0; by < blocksY; by++) {
    for (var bx = 0; bx < blocksX; bx++) {
      final base = (by * blocksX + bx) * kBc3BlockBytes;

      // Alpha half.
      final a0 = bc3[base];
      final a1 = bc3[base + 1];
      final points = List<int>.generate(8, (index) {
        if (index == 0) return a0;
        if (index == 1) return a1;
        if (a0 > a1) {
          return ((8 - index) * a0 + (index - 1) * a1) ~/ 7;
        }
        // 6-interpolant mode (a0 <= a1): four lerps then 0 and 255.
        if (index < 6) return ((6 - index) * a0 + (index - 1) * a1) ~/ 5;
        return index == 6 ? 0 : 255;
      });
      int alphaIndex(int i) {
        var index = 0;
        for (var b = 0; b < 3; b++) {
          final pos = i * 3 + b;
          if ((bc3[base + 2 + (pos >> 3)] >> (pos & 7)) & 1 != 0) {
            index |= 1 << b;
          }
        }
        return index;
      }

      // Color half decodes through the BC1 reference (BC3's color block is
      // always 4-color, which the BC1 path emits).
      final colorRgba = decodeBc1ToRgba8(
        Uint8List.sublistView(bc3, base + 8, base + 16),
        4,
        4,
      );

      for (var ty = 0; ty < 4; ty++) {
        final y = by * 4 + ty;
        if (y >= height) break;
        for (var tx = 0; tx < 4; tx++) {
          final x = bx * 4 + tx;
          if (x >= width) continue;
          final i = ty * 4 + tx;
          final dst = (y * width + x) * 4;
          out[dst] = colorRgba[i * 4];
          out[dst + 1] = colorRgba[i * 4 + 1];
          out[dst + 2] = colorRgba[i * 4 + 2];
          out[dst + 3] = points[alphaIndex(i)];
        }
      }
    }
  }
  return out;
}
