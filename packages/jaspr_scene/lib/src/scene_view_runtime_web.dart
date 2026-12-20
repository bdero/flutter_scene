import 'dart:async';
import 'dart:js_interop';

import 'package:jaspr/jaspr.dart';
import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
import 'package:web/web.dart' as web;

import 'scene_view_content.dart';

// The page has one engine host, installed by the first view to start.
Uri? _installedAssetBase;

void _installHost(Uri? assetBase) {
  final base = assetBase ?? Uri.parse(web.document.baseURI).resolve('.');
  final installed = _installedAssetBase;
  if (installed == null) {
    installBrowserHost(assets: UrlAssetSource(base: base));
    _installedAssetBase = base;
    return;
  }
  if (assetBase != null && assetBase != installed) {
    throw StateError(
      'A SceneView already loads engine assets from $installed, so another '
      'cannot load them from $assetBase. Every SceneView on a page shares '
      'one assetBase.',
    );
  }
}

/// Draws a [SceneViewContent] on the canvas a `SceneView` rendered.
final class SceneViewRuntime {
  SceneViewRuntime(this._canvasKey);

  final GlobalNodeKey<web.HTMLCanvasElement> _canvasKey;

  BrowserSceneView? _view;
  SceneViewContent? _content;
  web.IntersectionObserver? _observer;
  bool _disposed = false;

  double? get pixelRatio => _pixelRatio;
  double? _pixelRatio;
  set pixelRatio(double? value) {
    _pixelRatio = value;
    _view?.pixelRatio = value;
  }

  Future<void> start({
    required FutureOr<SceneViewContent> Function() create,
    Uri? assetBase,
  }) async {
    final canvas = await _waitForCanvas();
    if (canvas == null) return;
    _installHost(assetBase);
    // Before the first scene, since WebGPU acquires its device here.
    await Scene.preload();
    if (_disposed) return;
    final content = await create();
    if (_disposed) {
      content.scene.dispose();
      return;
    }
    _content = content;
    late final BrowserSceneView view;
    view = _view = BrowserSceneView(
      canvas: canvas,
      scene: content.scene,
      camera: content.camera,
      pixelRatio: _pixelRatio,
      onFrame: (deltaSeconds) {
        content.onFrame?.call(deltaSeconds);
        view.camera = content.camera;
      },
    );
    view.start();
    // Frames stop while the canvas is scrolled out of view.
    _observer = web.IntersectionObserver(
      ((JSArray<web.IntersectionObserverEntry> entries, JSAny _) {
        if (entries.toDart.last.isIntersecting) {
          view.start();
        } else {
          view.stop();
        }
      }).toJS,
    )..observe(canvas);
  }

  // The canvas exists once the component's first build reaches the page.
  Future<web.HTMLCanvasElement?> _waitForCanvas() async {
    while (!_disposed) {
      final canvas = _canvasKey.currentNode;
      if (canvas != null) return canvas;
      final frame = Completer<void>();
      web.window.requestAnimationFrame(((JSNumber _) => frame.complete()).toJS);
      await frame.future;
    }
    return null;
  }

  void dispose() {
    _disposed = true;
    _observer?.disconnect();
    _view?.stop();
    _content?.scene.dispose();
  }
}
