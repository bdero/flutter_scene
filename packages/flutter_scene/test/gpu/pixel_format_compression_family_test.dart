// Checks that every block-compressed PixelFormat names its family, which
// GpuContext.supportsTextureFormat answers through by default.

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

void main() {
  test('compressed formats name a family and others none', () {
    for (final format in gpu.PixelFormat.values) {
      expect(
        format.compressionFamily != null,
        format.isCompressed,
        reason: format.name,
      );
    }
  });

  test('families group the formats by hardware support', () {
    expect(
      gpu.PixelFormat.bc7RGBAUNormInt.compressionFamily,
      gpu.TextureCompressionFamily.bc,
    );
    expect(
      gpu.PixelFormat.etc2RGBA8UNormIntSRGB.compressionFamily,
      gpu.TextureCompressionFamily.etc2,
    );
    expect(
      gpu.PixelFormat.astc8x8LDR.compressionFamily,
      gpu.TextureCompressionFamily.astc,
    );
    expect(
      gpu.PixelFormat.astc4x4HDR.compressionFamily,
      gpu.TextureCompressionFamily.astcHdr,
    );
  });
}
