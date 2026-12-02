import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:scene_core/src/base/host.dart';
import 'package:scene_core/src/browser/url_asset_source.dart';
import 'package:scene_core/src/generated_assets/generated_asset_fetch_web.dart';
import 'package:scene_core/src/gpu/shared/encoded_image_types.dart'
    show fitWithin;
import 'package:web/web.dart' as web;

/// A web page as the engine's host, with no Flutter.
///
/// Assets are fetched by URL, images decode to `ImageBitmap`, and frames
/// follow `requestAnimationFrame`.
/// {@category Assets and loading}
final class BrowserSceneHost extends SceneHost {
  /// Reads assets from [assets], which defaults to the page's own directory.
  BrowserSceneHost({UrlAssetSource? assets})
    : assets = assets ?? UrlAssetSource();

  @override
  final UrlAssetSource assets;

  Duration? _frameTimeStamp;
  Completer<void>? _nextFrame;

  @override
  Future<web.ImageBitmap> decodeImage(
    Uint8List encoded, {
    int? maxWidth,
    int? maxSize,
  }) async {
    final blob = web.Blob(<JSAny>[encoded.toJS].toJS);
    final bitmap = await web.window.createImageBitmap(blob).toDart;
    var width = bitmap.width;
    var height = bitmap.height;
    if (maxSize != null) {
      (width, height) = fitWithin(width, height, maxSize);
    } else if (maxWidth != null && width > maxWidth) {
      height = (height * maxWidth / width).round().clamp(1, height);
      width = maxWidth;
    }
    if (width == bitmap.width && height == bitmap.height) return bitmap;
    final scaled = await web.window
        .createImageBitmap(
          bitmap,
          web.ImageBitmapOptions(
            resizeWidth: width,
            resizeHeight: height,
            resizeQuality: 'high',
          ),
        )
        .toDart;
    bitmap.close();
    return scaled;
  }

  @override
  double get devicePixelRatio => web.window.devicePixelRatio;

  @override
  Duration? get paintingFrameTimeStamp => _frameTimeStamp;

  @override
  bool get framesEnabled => web.document.visibilityState == 'visible';

  @override
  Future<void> nextFrame() {
    final pending = _nextFrame;
    if (pending != null) return pending.future;
    final completer = _nextFrame = Completer<void>();
    web.window.requestAnimationFrame(
      ((JSNumber time) {
        _nextFrame = null;
        _frameTimeStamp = Duration(
          microseconds: (time.toDartDouble * 1000).round(),
        );
        // The stamp holds for the work this frame's callbacks start, then
        // clears before the next task.
        Timer.run(() => _frameTimeStamp = null);
        completer.complete();
      }).toJS,
    );
    return completer.future;
  }
}

/// Installs a web page as the engine's host. Call it once, before the engine
/// loads an asset or draws.
///
/// [assets] names where assets are fetched from. It defaults to the page's
/// own directory, the layout the asset build writes.
BrowserSceneHost installBrowserHost({UrlAssetSource? assets}) {
  final host = BrowserSceneHost(assets: assets);
  installSceneHost(host);
  generatedAssetUrlResolver = (key) => host.assets.urlOf(key).toString();
  return host;
}
