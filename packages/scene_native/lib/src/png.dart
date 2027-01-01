/// PNG output for frames read back from the GPU.
library;

import 'dart:typed_data';

import 'package:image/image.dart' as img;

/// Encodes premultiplied RGBA8 [pixels], top row first, as a PNG.
///
/// This is the layout `SceneCapture` hands out. A PNG stores straight alpha,
/// so the color is divided by alpha on the way.
Uint8List encodePng(int width, int height, Uint8List pixels) {
  assert(pixels.length == width * height * 4);
  final straight = Uint8List(pixels.length);
  for (var i = 0; i + 3 < pixels.length; i += 4) {
    final alpha = pixels[i + 3];
    if (alpha == 0) continue;
    straight[i] = (pixels[i] * 255 ~/ alpha).clamp(0, 255);
    straight[i + 1] = (pixels[i + 1] * 255 ~/ alpha).clamp(0, 255);
    straight[i + 2] = (pixels[i + 2] * 255 ~/ alpha).clamp(0, 255);
    straight[i + 3] = alpha;
  }
  return img.encodePng(
    img.Image.fromBytes(
      width: width,
      height: height,
      bytes: straight.buffer,
      numChannels: 4,
    ),
  );
}
