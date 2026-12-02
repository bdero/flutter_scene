/// How the web backends hand a rendered image to whatever hosts the page.
library;

import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// Turns browser images into the image type the host draws.
///
/// The backends render into an `OffscreenCanvas` and take its content out as
/// an `ImageBitmap`. A plain page uses that bitmap as is. Flutter wraps it as
/// a `dart:ui` image, and installs its own implementation to do so.
abstract class WebHostImages {
  const WebHostImages();

  /// The host's image for [bitmap], which the caller gives up.
  Object fromImageBitmap(web.ImageBitmap bitmap);

  /// The host's image for a snapshot of [source], a canvas of [width] by
  /// [height]. With [transferOwnership] the host may take the canvas's
  /// content instead of copying it.
  FutureOr<Object> fromTextureSource(
    JSAny source, {
    required int width,
    required int height,
    required bool transferOwnership,
  });

  /// Another handle on [image], to be disposed separately.
  Object clone(Object image);

  /// Frees [image].
  void dispose(Object image);

  /// The size of [image] in pixels.
  (int width, int height) sizeOf(Object image);

  /// The pixels of [image] as 8-bit RGBA ([straightAlpha] or premultiplied),
  /// or as an encoded PNG file when [png] is set.
  Future<ByteData?> read(
    Object image, {
    required bool straightAlpha,
    required bool png,
  });
}

/// A plain page, where the host's image is the `ImageBitmap` itself.
final class BrowserHostImages extends WebHostImages {
  const BrowserHostImages();

  @override
  Object fromImageBitmap(web.ImageBitmap bitmap) => bitmap;

  @override
  Future<Object> fromTextureSource(
    JSAny source, {
    required int width,
    required int height,
    required bool transferOwnership,
  }) async => await web.window.createImageBitmap(source as JSObject).toDart;

  // A bitmap has no reference count, so a clone is the same bitmap and
  // closing either closes both. Hosts that need independent handles install
  // their own implementation.
  @override
  Object clone(Object image) => image;

  @override
  void dispose(Object image) => (image as web.ImageBitmap).close();

  @override
  (int, int) sizeOf(Object image) {
    final bitmap = image as web.ImageBitmap;
    return (bitmap.width, bitmap.height);
  }

  // A 2D canvas hands back straight alpha, so the premultiplied form is
  // computed from it.
  @override
  Future<ByteData?> read(
    Object image, {
    required bool straightAlpha,
    required bool png,
  }) async {
    final bitmap = image as web.ImageBitmap;
    final canvas = web.OffscreenCanvas(bitmap.width, bitmap.height);
    final context =
        canvas.getContext('2d') as web.OffscreenCanvasRenderingContext2D?;
    if (context == null) return null;
    context.drawImage(bitmap, 0, 0);
    if (png) {
      final blob = await canvas.convertToBlob().toDart;
      final buffer = await blob.arrayBuffer().toDart;
      return ByteData.view(buffer.toDart);
    }
    final pixels = context
        .getImageData(0, 0, bitmap.width, bitmap.height)
        .data
        .toDart;
    final out = Uint8List.fromList(pixels);
    if (!straightAlpha) {
      for (var i = 0; i < out.length; i += 4) {
        final alpha = out[i + 3];
        out[i] = (out[i] * alpha + 127) ~/ 255;
        out[i + 1] = (out[i + 1] * alpha + 127) ~/ 255;
        out[i + 2] = (out[i + 2] * alpha + 127) ~/ 255;
      }
    }
    return ByteData.sublistView(out);
  }
}

/// The active implementation. A host that draws something other than
/// bitmaps replaces it at startup.
WebHostImages webHostImages = const BrowserHostImages();
