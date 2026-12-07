import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';
import 'dart:ui' as ui;
import 'dart:ui_web' as ui_web;

import 'package:scene_core/src/generated_assets/generated_asset_fetch_web.dart';
import 'package:scene_core/src/gpu/web/host_images.dart';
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

  // Browser image sources (`ImageBitmap`, canvases, images, video) passed to
  // `LiveTexture` or `Texture2D.fromImage` stay unwrapped rather than going
  // through `ui_web.createImageFromImageBitmap`, because Skwasm transfers
  // ownership of an `ImageBitmap` to its render worker and detaches it
  // (`width == 0`), breaking direct GPU upload and caller reuse.
  static const BrowserHostImages _browser = BrowserHostImages();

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
  JSObject? externalSourceOf(Object image) =>
      image is ui.Image ? null : _browser.externalSourceOf(image);

  @override
  Object clone(Object image) =>
      image is ui.Image ? image.clone() : _browser.clone(image);

  @override
  void dispose(Object image) {
    if (image is ui.Image) {
      image.dispose();
      return;
    }
    _browser.dispose(image);
  }

  @override
  (int, int) sizeOf(Object image) {
    if (image is ui.Image) return (image.width, image.height);
    return _browser.sizeOf(image);
  }

  @override
  Future<ByteData?> read(
    Object image, {
    required bool straightAlpha,
    required bool png,
  }) {
    if (image is ui.Image) {
      return image.toByteData(
        format: png
            ? ui.ImageByteFormat.png
            : straightAlpha
            ? ui.ImageByteFormat.rawStraightRgba
            : ui.ImageByteFormat.rawRgba,
      );
    }
    return _browser.read(image, straightAlpha: straightAlpha, png: png);
  }
}
