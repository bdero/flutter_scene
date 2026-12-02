// Covers the alpha-capable transcoders: universal blocks to BC3 and to ETC2
// RGBA8 (EAC alpha), via their CPU reference decoders, plus the KTX2 alpha
// marker that selects them.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_world_3d/src/texture/block/transcode_astc.dart';
import 'package:scene_world_3d/src/texture/block/transcode_bc3.dart';
import 'package:scene_world_3d/src/texture/block/transcode_etc2.dart';
import 'package:scene_world_3d/src/texture/block/universal_block.dart';
import 'package:scene_world_3d/src/texture/ktx2_image.dart';
import 'package:flutter_test/flutter_test.dart';

int _blockCount(int w, int h) => ((w + 3) ~/ 4) * ((h + 3) ~/ 4);

double _psnrRgba(Uint8List a, Uint8List b) {
  var sum = 0.0;
  for (var i = 0; i < a.length; i++) {
    final d = a[i] - b[i];
    sum += d * d;
  }
  final mse = sum / a.length;
  return mse == 0 ? double.infinity : 10 * (math.log(65025 / mse) / math.ln10);
}

double _psnrAlpha(Uint8List a, Uint8List b) {
  var sum = 0.0;
  var count = 0;
  for (var i = 3; i < a.length; i += 4) {
    final d = a[i] - b[i];
    sum += d * d;
    count++;
  }
  final mse = sum / count;
  return mse == 0 ? double.infinity : 10 * (math.log(65025 / mse) / math.ln10);
}

/// A color gradient with an independent horizontal alpha ramp.
Uint8List _alphaGradient(int w, int h) {
  final rgba = Uint8List(w * h * 4);
  for (var y = 0; y < h; y++) {
    for (var x = 0; x < w; x++) {
      final i = (y * w + x) * 4;
      rgba[i] = (x * 255) ~/ (w - 1);
      rgba[i + 1] = (y * 255) ~/ (h - 1);
      rgba[i + 2] = 128;
      rgba[i + 3] = (x * 255) ~/ (w - 1);
    }
  }
  return rgba;
}

void main() {
  group('BC3 transcode', () {
    test('produces 16 bytes per block', () {
      final blocks = encodeUniversalBlocks(Uint8List(16 * 16 * 4), 16, 16);
      final bc3 = transcodeUniversalToBc3(blocks, _blockCount(16, 16));
      expect(bc3.length, _blockCount(16, 16) * 16);
    });

    test('keeps a solid translucent color through transcode', () {
      const w = 8, h = 8;
      final rgba = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        rgba[i * 4] = 180;
        rgba[i * 4 + 1] = 90;
        rgba[i * 4 + 2] = 40;
        rgba[i * 4 + 3] = 100;
      }
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final bc3 = transcodeUniversalToBc3(blocks, _blockCount(w, h));
      final decoded = decodeBc3ToRgba8(bc3, w, h);
      for (var i = 0; i < w * h; i++) {
        expect((decoded[i * 4 + 3] - 100).abs(), lessThanOrEqualTo(1));
      }
      expect(_psnrRgba(rgba, decoded), greaterThan(30));
    });

    test('preserves an alpha gradient', () {
      const w = 32, h = 32;
      final rgba = _alphaGradient(w, h);
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final bc3 = transcodeUniversalToBc3(blocks, _blockCount(w, h));
      final decoded = decodeBc3ToRgba8(bc3, w, h);
      expect(_psnrAlpha(rgba, decoded), greaterThan(30));
      expect(_psnrRgba(rgba, decoded), greaterThan(25));
    });

    test(
      'matches reference formula across all 65,536 alpha endpoint pairs',
      () {
        void referenceAlphaBlock(Uint8List src, int si, Uint8List out, int oi) {
          var a0 = src[si + 3];
          var a1 = src[si + 7];
          final swapped = a0 < a1;
          if (swapped) {
            final t = a0;
            a0 = a1;
            a1 = t;
          }
          out[oi] = a0;
          out[oi + 1] = a1;
          final points = List<int>.generate(8, (index) {
            if (index == 0) return a0;
            if (index == 1) return a1;
            return ((8 - index) * a0 + (index - 1) * a1) ~/ 7;
          });
          for (var i = 0; i < 16; i++) {
            final byte = src[si + 8 + (i >> 1)];
            final w = i.isEven ? byte & 0x0F : (byte >> 4) & 0x0F;
            var t = w / 15.0;
            if (swapped) t = 1.0 - t;
            final target = (a0 + (a1 - a0) * t).round();
            var best = 0;
            var bestError = 1 << 30;
            for (var p = 0; p < 8; p++) {
              final error = (points[p] - target).abs();
              if (error < bestError) {
                bestError = error;
                best = p;
              }
            }
            for (var b = 0; b < 3; b++) {
              if ((best >> b) & 1 != 0) {
                final pos = i * 3 + b;
                out[oi + 2 + (pos >> 3)] |= 1 << (pos & 7);
              }
            }
          }
        }

        const totalPairs = 256 * 256;
        final pairBlocks = Uint8List(totalPairs * kBlockBytes);
        var idx = 0;
        for (var a0 = 0; a0 < 256; a0++) {
          for (var a1 = 0; a1 < 256; a1++) {
            final si = idx * kBlockBytes;
            pairBlocks[si + 3] = a0;
            pairBlocks[si + 7] = a1;
            for (var j = 0; j < 8; j++) {
              pairBlocks[si + 8 + j] = (j * 2) | ((j * 2 + 1) << 4);
            }
            idx++;
          }
        }

        final actual = transcodeUniversalToBc3(pairBlocks, totalPairs);
        final expected = Uint8List(8);
        for (var b = 0; b < totalPairs; b++) {
          expected.fillRange(0, 8, 0);
          referenceAlphaBlock(pairBlocks, b * kBlockBytes, expected, 0);
          final oi = b * kBc3BlockBytes;
          for (var j = 0; j < 8; j++) {
            if (actual[oi + j] != expected[j]) {
              fail(
                'BC3 alpha mismatch for (a0=${b >> 8}, a1=${b & 0xFF}) '
                'byte $j: got ${actual[oi + j]}, expected ${expected[j]}',
              );
            }
          }
        }
      },
    );
  });

  group('ETC2 RGBA8 transcode', () {
    test('produces 16 bytes per block', () {
      final blocks = encodeUniversalBlocks(Uint8List(16 * 16 * 4), 16, 16);
      final etc2 = transcodeUniversalToEtc2Rgba(blocks, _blockCount(16, 16));
      expect(etc2.length, _blockCount(16, 16) * 16);
    });

    test('keeps a solid translucent color through transcode', () {
      const w = 8, h = 8;
      final rgba = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        rgba[i * 4] = 60;
        rgba[i * 4 + 1] = 200;
        rgba[i * 4 + 2] = 90;
        rgba[i * 4 + 3] = 64;
      }
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final etc2 = transcodeUniversalToEtc2Rgba(blocks, _blockCount(w, h));
      final decoded = decodeEtc2RgbaToRgba8(etc2, w, h);
      for (var i = 0; i < w * h; i++) {
        expect((decoded[i * 4 + 3] - 64).abs(), lessThanOrEqualTo(1));
      }
      expect(_psnrRgba(rgba, decoded), greaterThan(30));
    });

    test('preserves an alpha gradient', () {
      const w = 32, h = 32;
      final rgba = _alphaGradient(w, h);
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final etc2 = transcodeUniversalToEtc2Rgba(blocks, _blockCount(w, h));
      final decoded = decodeEtc2RgbaToRgba8(etc2, w, h);
      expect(_psnrAlpha(rgba, decoded), greaterThan(30));
      expect(_psnrRgba(rgba, decoded), greaterThan(25));
    });
  });

  group('ASTC RGBA transcode', () {
    test('keeps a solid translucent color through transcode', () {
      const w = 8, h = 8;
      final rgba = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        rgba[i * 4] = 200;
        rgba[i * 4 + 1] = 60;
        rgba[i * 4 + 2] = 130;
        rgba[i * 4 + 3] = 80;
      }
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final astc = transcodeUniversalToAstc4x4(blocks, _blockCount(w, h));
      final decoded = decodeAstc4x4ToRgba8(astc, w, h);
      for (var i = 0; i < w * h; i++) {
        expect((decoded[i * 4 + 3] - 80).abs(), lessThanOrEqualTo(2));
      }
      expect(_psnrRgba(rgba, decoded), greaterThan(30));
    });

    test('preserves an alpha gradient', () {
      const w = 32, h = 32;
      final rgba = _alphaGradient(w, h);
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final astc = transcodeUniversalToAstc4x4(blocks, _blockCount(w, h));
      final decoded = decodeAstc4x4ToRgba8(astc, w, h);
      expect(_psnrAlpha(rgba, decoded), greaterThan(30));
      expect(_psnrRgba(rgba, decoded), greaterThan(25));
    });

    test('opaque content keeps full-precision RGB blocks', () {
      const w = 16, h = 16;
      final rgba = Uint8List(w * h * 4);
      for (var i = 0; i < w * h; i++) {
        rgba[i * 4] = (i * 7) & 0xFF;
        rgba[i * 4 + 1] = (i * 13) & 0xFF;
        rgba[i * 4 + 2] = (i * 29) & 0xFF;
        rgba[i * 4 + 3] = 255;
      }
      final blocks = encodeUniversalBlocks(rgba, w, h);
      final astc = transcodeUniversalToAstc4x4(blocks, _blockCount(w, h));
      final decoded = decodeAstc4x4ToRgba8(astc, w, h);
      for (var i = 3; i < decoded.length; i += 4) {
        expect(decoded[i], 255);
      }
    });
  });

  group('KTX2 alpha marker', () {
    test('set only when the source has non-opaque alpha', () {
      const w = 8, h = 8;
      final opaque = Uint8List(w * h * 4);
      for (var i = 3; i < opaque.length; i += 4) {
        opaque[i] = 255;
      }
      expect(ktx2HasAlpha(encodeImageToKtx2(opaque, w, h)), isFalse);

      final translucent = Uint8List.fromList(opaque);
      translucent[3] = 128;
      expect(ktx2HasAlpha(encodeImageToKtx2(translucent, w, h)), isTrue);
    });

    test('alpha survives the rgba8 decode path', () {
      const w = 8, h = 8;
      final rgba = _alphaGradient(w, h);
      final texture = encodeImageToKtx2(rgba, w, h, supercompress: true);
      final decoded = decodeKtx2Level(texture);
      expect(_psnrAlpha(rgba, decoded.rgba), greaterThan(30));
    });
  });
}
