/// Covers Texture2D.fromEncodedBytes keeping the mip chain the platform
/// decoder built on the GPU for a JPEG, instead of reading the image back and
/// downsampling it on the CPU, and the cases that still read back.
library;

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:scene_world_3d/src/texture/mipmap.dart';
import 'package:scene_world_3d/src/texture/texture2d.dart';

import 'support/gpu_available.dart';

// A JPEG with detail in every channel, so it encodes as a real baseline JPEG.
Uint8List _jpeg(int width, int height) {
  final image = img.Image(width: width, height: height);
  for (var y = 0; y < height; y++) {
    for (var x = 0; x < width; x++) {
      image.setPixelRgb(x, y, (x * 7) & 0xff, (y * 5) & 0xff, (x ^ y) & 0xff);
    }
  }
  return Uint8List.fromList(img.encodeJpg(image, quality: 90));
}

Uint8List _png(int width, int height) =>
    Uint8List.fromList(img.encodePng(img.Image(width: width, height: height)));

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('Texture2D.keepsDecodedMipChain', () {
    final jpeg = _jpeg(16, 8);
    const sampling = TextureSampling();

    test('keeps the chain of a mipmapped color or data JPEG', () {
      for (final content in [TextureContent.color, TextureContent.data]) {
        expect(
          Texture2D.keepsDecodedMipChain(
            jpeg,
            content: content,
            sampling: sampling,
          ),
          isTrue,
          reason: '$content',
        );
      }
    });

    test('reads back a normal map, whose chain is renormalized on the CPU', () {
      expect(
        Texture2D.keepsDecodedMipChain(
          jpeg,
          content: TextureContent.normal,
          sampling: sampling,
        ),
        isFalse,
      );
    });

    test('reads back formats that may carry alpha', () {
      expect(
        Texture2D.keepsDecodedMipChain(
          _png(16, 8),
          content: TextureContent.color,
          sampling: sampling,
        ),
        isFalse,
      );
      expect(
        Texture2D.keepsDecodedMipChain(
          Uint8List.fromList([0xFF]),
          content: TextureContent.color,
          sampling: sampling,
        ),
        isFalse,
      );
    });

    test('reads back when the sampling asks for no chain or a capped one', () {
      expect(
        Texture2D.keepsDecodedMipChain(
          jpeg,
          content: TextureContent.color,
          sampling: const TextureSampling(mipmaps: false),
        ),
        isFalse,
      );
      expect(
        Texture2D.keepsDecodedMipChain(
          jpeg,
          content: TextureContent.color,
          sampling: const TextureSampling(maxMipmapLevels: 3),
        ),
        isFalse,
      );
    });
  });

  group('Texture2D.fromEncodedBytes', () {
    if (!gpuAvailable()) {
      // ignore: avoid_print
      print('GPU unavailable - skipping.');
      return;
    }

    test('a mipmapped JPEG gets a mip chain on either path', () async {
      final jpeg = _jpeg(64, 32);
      final texture = await Texture2D.fromEncodedBytes(jpeg);
      expect(texture.gpuTexture.width, 64);
      expect(texture.gpuTexture.height, 32);
      expect(texture.gpuTexture.mipLevelCount, greaterThan(1));

      final unmipped = await Texture2D.fromEncodedBytes(
        jpeg,
        sampling: const TextureSampling(mipmaps: false),
      );
      expect(unmipped.gpuTexture.mipLevelCount, 1);
    });
  });
}
