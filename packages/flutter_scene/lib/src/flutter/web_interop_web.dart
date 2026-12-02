import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:flutter_scene/src/generated_assets/generated_asset_fetch_web.dart';
import 'package:flutter_scene/src/gpu/web/host_images.dart';
import 'package:web/web.dart' as web;

/// Connects the web backends to Flutter's web engine: frames reach Flutter
/// as `dart:ui` images, and generated assets are fetched where Flutter
/// serves them.
void installFlutterWebInterop() {
  webHostImages = const _FlutterWebImages();
  // Encoded the way the framework encodes a key before the engine encodes it
  // again into a URL.
  generatedAssetUrlResolver = (key) =>
      ui_web.assetManager.getAssetUrl(Uri(path: Uri.encodeFull(key)).path);
}

final class _FlutterWebImages extends WebHostImages {
  const _FlutterWebImages();

  // `transferToImageBitmap` and `createImageFromImageBitmap` are both
  // synchronous on CanvasKit and Skwasm, which the synchronous paint path
  // (`Texture.asImage()` then `canvas.drawImageRect`) relies on.
  @override
  Object fromImageBitmap(web.ImageBitmap bitmap) {
    final image = ui_web.createImageFromImageBitmap(bitmap as JSAny);
    if (image is ui.Image) return image;
    throw StateError(
      'createImageFromImageBitmap returned a Future; the synchronous frame '
      'path needs a ui.Image on this renderer.',
    );
  }

  @override
  FutureOr<Object> fromTextureSource(
    JSAny source, {
    required int width,
    required int height,
    required bool transferOwnership,
  }) => ui_web.createImageFromTextureSource(
    source,
    width: width,
    height: height,
    transferOwnership: transferOwnership,
  );

  @override
  Object clone(Object image) => (image as ui.Image).clone();

  @override
  void dispose(Object image) => (image as ui.Image).dispose();

  @override
  (int, int) sizeOf(Object image) {
    final uiImage = image as ui.Image;
    return (uiImage.width, uiImage.height);
  }

  @override
  Future<ByteData?> read(
    Object image, {
    required bool straightAlpha,
    required bool png,
  }) => (image as ui.Image).toByteData(
    format: png
        ? ui.ImageByteFormat.png
        : straightAlpha
        ? ui.ImageByteFormat.rawStraightRgba
        : ui.ImageByteFormat.rawRgba,
  );
}
