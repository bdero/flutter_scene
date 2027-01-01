/// The image type of the native host.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart';

import 'backend.dart';

/// An image as the native host and backend pass it around. It holds decoded
/// pixels, or stands for a texture and reads it back when asked.
final class NativeImage {
  /// An image of straight alpha RGBA8 [pixels], top row first.
  NativeImage.pixels(this.width, this.height, Uint8List this.pixels)
    : texture = null,
      assert(pixels.length == width * height * 4);

  /// An image that shows what [texture] holds when it is read.
  NativeImage.ofTexture(NativeTexture this.texture)
    : width = texture.width,
      height = texture.height,
      pixels = null;

  final int width;
  final int height;

  /// Straight alpha RGBA8, or null for a texture image.
  final Uint8List? pixels;

  /// The texture this image stands for, or null for decoded pixels.
  final NativeTexture? texture;

  /// The image's pixels in [format], or null when they cannot be read.
  Future<ByteData?> read(
    NativeGpuBackend backend,
    HostImageFormat format,
  ) async {
    final decoded = pixels;
    final Uint8List straight;
    final Uint8List premultiplied;
    if (decoded != null) {
      straight = decoded;
      premultiplied = _premultiply(decoded);
    } else {
      final source = texture!;
      final rgba = _toRgba(
        await backend.readTextureAsync(source),
        source.format,
      );
      if (rgba == null) return null;
      // A render target holds premultiplied color.
      premultiplied = rgba;
      straight = _unpremultiply(rgba);
    }
    switch (format) {
      case HostImageFormat.rawRgba:
        return ByteData.sublistView(premultiplied);
      case HostImageFormat.rawStraightRgba:
        return ByteData.sublistView(straight);
      case HostImageFormat.png:
        final image = img.Image.fromBytes(
          width: width,
          height: height,
          bytes: straight.buffer,
          bytesOffset: straight.offsetInBytes,
          numChannels: 4,
        );
        return ByteData.sublistView(img.encodePng(image));
    }
  }
}

Uint8List? _toRgba(Uint8List bytes, PixelFormat format) {
  switch (format) {
    case PixelFormat.r8g8b8a8UNormInt:
    case PixelFormat.r8g8b8a8UNormIntSRGB:
      return bytes;
    case PixelFormat.b8g8r8a8UNormInt:
    case PixelFormat.b8g8r8a8UNormIntSRGB:
      final swapped = Uint8List.fromList(bytes);
      for (var i = 0; i + 3 < swapped.length; i += 4) {
        final blue = swapped[i];
        swapped[i] = swapped[i + 2];
        swapped[i + 2] = blue;
      }
      return swapped;
    default:
      // TODO(native-readback-formats): convert float and single-channel
      // targets, as the other backends' image reads do.
      return null;
  }
}

Uint8List _premultiply(Uint8List straight) {
  final out = Uint8List(straight.length);
  for (var i = 0; i + 3 < straight.length; i += 4) {
    final alpha = straight[i + 3];
    out[i] = (straight[i] * alpha + 127) ~/ 255;
    out[i + 1] = (straight[i + 1] * alpha + 127) ~/ 255;
    out[i + 2] = (straight[i + 2] * alpha + 127) ~/ 255;
    out[i + 3] = alpha;
  }
  return out;
}

Uint8List _unpremultiply(Uint8List premultiplied) {
  final out = Uint8List(premultiplied.length);
  for (var i = 0; i + 3 < premultiplied.length; i += 4) {
    final alpha = premultiplied[i + 3];
    if (alpha == 0) continue;
    out[i] = (premultiplied[i] * 255 ~/ alpha).clamp(0, 255);
    out[i + 1] = (premultiplied[i + 1] * 255 ~/ alpha).clamp(0, 255);
    out[i + 2] = (premultiplied[i + 2] * 255 ~/ alpha).clamp(0, 255);
    out[i + 3] = alpha;
  }
  return out;
}
