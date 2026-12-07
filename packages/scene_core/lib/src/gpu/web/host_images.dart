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
  ///
  /// When [rememberSource] is true, the host may retain [bitmap] behind the
  /// returned handle so [externalSourceOf] can upload it directly to the GPU
  /// without a 2D canvas readback. Internal premultiplied presenter snapshots
  /// leave [rememberSource] false so transparent textures never bypass
  /// straight-alpha readback on WebGL2.
  Object fromImageBitmap(web.ImageBitmap bitmap, {bool rememberSource = false});

  /// The host's image for a snapshot of [source], a canvas of [width] by
  /// [height]. With [transferOwnership] the host may take the canvas's
  /// content instead of copying it.
  FutureOr<Object> fromTextureSource(
    JSAny source, {
    required int width,
    required int height,
    required bool transferOwnership,
  });

  /// The browser image source (`ImageBitmap`, `HTMLCanvasElement`,
  /// `OffscreenCanvas`, `HTMLImageElement`, or `HTMLVideoElement`) backing
  /// [image] when known, so the web GPU backends can upload it directly
  /// without a 2D canvas readback, or null if [image] must be read back
  /// through [read].
  JSObject? externalSourceOf(Object image) => null;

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
  Object fromImageBitmap(
    web.ImageBitmap bitmap, {
    bool rememberSource = false,
  }) => bitmap;

  @override
  Future<Object> fromTextureSource(
    JSAny source, {
    required int width,
    required int height,
    required bool transferOwnership,
  }) async => await web.window.createImageBitmap(source as JSObject).toDart;

  @override
  JSObject? externalSourceOf(Object image) => _validBrowserImageSource(image);

  // A bitmap has no reference count, so a clone is the same bitmap and
  // closing either closes both. Hosts that need independent handles install
  // their own implementation.
  @override
  Object clone(Object image) => image;

  @override
  void dispose(Object image) {
    if (image.isA<web.ImageBitmap>()) {
      (image as web.ImageBitmap).close();
    }
  }

  @override
  (int, int) sizeOf(Object image) => _browserImageSourceSize(image);

  // A 2D canvas hands back straight alpha, so the premultiplied form is
  // computed from it.
  @override
  Future<ByteData?> read(
    Object image, {
    required bool straightAlpha,
    required bool png,
  }) async {
    final (width, height) = sizeOf(image);
    final canvas = web.OffscreenCanvas(width, height);
    final context =
        canvas.getContext('2d') as web.OffscreenCanvasRenderingContext2D?;
    if (context == null) return null;
    context.drawImage(image as web.CanvasImageSource, 0, 0);
    if (png) {
      final blob = await canvas.convertToBlob().toDart;
      final buffer = await blob.arrayBuffer().toDart;
      return ByteData.view(buffer.toDart);
    }
    final pixels = context.getImageData(0, 0, width, height).data.toDart;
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

JSObject? _validBrowserImageSource(Object? image) {
  if (image == null || !image.isA<JSObject>()) return null;
  final jsObj = image as JSObject;
  if (jsObj.isA<web.ImageBitmap>()) {
    final bitmap = jsObj as web.ImageBitmap;
    return bitmap.width > 0 && bitmap.height > 0 ? bitmap : null;
  }
  if (jsObj.isA<web.OffscreenCanvas>()) {
    final canvas = jsObj as web.OffscreenCanvas;
    return canvas.width > 0 && canvas.height > 0 ? canvas : null;
  }
  if (jsObj.isA<web.HTMLCanvasElement>()) {
    final canvas = jsObj as web.HTMLCanvasElement;
    return canvas.width > 0 && canvas.height > 0 ? canvas : null;
  }
  if (jsObj.isA<web.HTMLImageElement>()) {
    final img = jsObj as web.HTMLImageElement;
    return img.complete && img.naturalWidth > 0 && img.naturalHeight > 0
        ? img
        : null;
  }
  if (jsObj.isA<web.HTMLVideoElement>()) {
    final video = jsObj as web.HTMLVideoElement;
    return video.readyState >= web.HTMLMediaElement.HAVE_CURRENT_DATA &&
            video.videoWidth > 0 &&
            video.videoHeight > 0
        ? video
        : null;
  }
  return null;
}

(int, int) _browserImageSourceSize(Object image) {
  if (image.isA<web.ImageBitmap>()) {
    final bitmap = image as web.ImageBitmap;
    return (bitmap.width, bitmap.height);
  }
  if (image.isA<web.OffscreenCanvas>()) {
    final canvas = image as web.OffscreenCanvas;
    return (canvas.width, canvas.height);
  }
  if (image.isA<web.HTMLCanvasElement>()) {
    final canvas = image as web.HTMLCanvasElement;
    return (canvas.width, canvas.height);
  }
  if (image.isA<web.HTMLImageElement>()) {
    final img = image as web.HTMLImageElement;
    return (img.naturalWidth, img.naturalHeight);
  }
  if (image.isA<web.HTMLVideoElement>()) {
    final video = image as web.HTMLVideoElement;
    return (video.videoWidth, video.videoHeight);
  }
  throw ArgumentError.value(
    image,
    'image',
    'Unsupported browser host image type.',
  );
}

/// Wraps a browser [bitmap] as a `HostImage` (`dart:ui` `Image` under Flutter
/// Web, or [bitmap] itself on a plain web page), remembering [bitmap] so
/// `LiveTexture` and `Texture2D.fromImage` upload it directly to the GPU
/// without a 2D canvas readback.
///
/// For translucent bitmaps on WebGL2, create [bitmap] with
/// `premultiplyAlpha: 'none'` so uploaded texels stay straight alpha.
Object hostImageFromImageBitmap(web.ImageBitmap bitmap) =>
    webHostImages.fromImageBitmap(bitmap, rememberSource: true);

/// The active implementation. A host that draws something other than
/// bitmaps replaces it at startup.
WebHostImages webHostImages = const BrowserHostImages();
