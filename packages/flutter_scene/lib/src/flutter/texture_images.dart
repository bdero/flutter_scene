import 'dart:ui' as ui;

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;

/// Flutter's view of an engine texture.
/// {@category Rendering}
extension TextureAsImage on gpu.Texture {
  /// This texture as a `dart:ui` image, for a canvas to draw. Without a copy
  /// on native. On web it is a snapshot of the texture as it is now.
  ui.Image asImage() => asHostImage() as ui.Image;
}

/// Flutter's view of an image surface.
/// {@category Rendering}
extension ImageSurfaceImage on gpu.GpuImageSurface {
  /// The most recently presented frame as a `dart:ui` image, or null before
  /// the first present. Each read is its own handle, to be disposed.
  ui.Image? get currentUiImage => currentImage as ui.Image?;
}
