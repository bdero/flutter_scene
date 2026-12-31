import 'dart:typed_data';

import 'package:image/image.dart' as img;
import 'package:scene/scene.dart';

import '../texture/basisu/basis_ktx2.dart';
import '../texture/ktx2/ktx2.dart';
import '../texture/ktx2_image.dart';

/// A texture's base level as straight RGBA8 pixels, row by row from the top.
typedef TexturePixels = ({Uint8List rgba, int width, int height});

/// Decodes [texture]'s payload to RGBA8, or returns null (after a note to
/// [warn]) when it has no loaded payload or cannot be decoded. A texture
/// that names an external asset has no payload and returns null silently.
TexturePixels? decodeDocumentTexture(
  SceneDocument document,
  TextureResource texture,
  void Function(String message) warn,
) {
  final payloadId = texture.payload;
  if (payloadId == null) return null;
  final payload = document.payload(payloadId);
  final bytes = payload?.bytes;
  final name = texture.id.toToken();
  if (payload == null || bytes == null) {
    warn('Texture $name has no loaded payload and is left out.');
    return null;
  }
  final TexturePixels pixels;
  if (payload.format == 'ktx2') {
    try {
      final ktx2 = readKtx2(bytes);
      if (isInternalKtx2(ktx2)) {
        final level = decodeKtx2Level(ktx2);
        pixels = (rgba: level.rgba, width: level.width, height: level.height);
      } else {
        final base = decodeStandardKtx2(ktx2).levels.first;
        pixels = (rgba: base.pixels, width: base.width, height: base.height);
      }
    } catch (e) {
      warn('Texture $name could not be decoded ($e) and is left out.');
      return null;
    }
  } else if (payload.format == 'rgba8') {
    pixels = (
      rgba: bytes,
      width: payload.width ?? 0,
      height: payload.height ?? 0,
    );
  } else {
    warn(
      'Texture $name has unknown payload format "${payload.format}" and is '
      'left out.',
    );
    return null;
  }
  if (pixels.width <= 0 ||
      pixels.height <= 0 ||
      pixels.rgba.length < pixels.width * pixels.height * 4) {
    warn('Texture $name has no valid size and is left out.');
    return null;
  }
  return pixels;
}

/// Encodes [pixels] as a PNG at deflate [level], 0 through 9.
// TODO(export-keep-source-images): a texture imported from a JPEG or WebP
// file is written back as a larger PNG. Keep the source bytes beside the
// decoded payload and write those when the pixels are unchanged.
Uint8List encodeTexturePng(TexturePixels pixels, {int level = 6}) =>
    img.encodePng(
      img.Image.fromBytes(
        width: pixels.width,
        height: pixels.height,
        bytes: pixels.rgba.buffer,
        bytesOffset: pixels.rgba.offsetInBytes,
        numChannels: 4,
        order: img.ChannelOrder.rgba,
      ),
      level: level,
    );
