import 'dart:async';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:fscene_viewer/src/viewer_handle.dart';
import 'package:scene3d/browser.dart';
import 'package:scene3d/gpu.dart' as gpu;
import 'package:scene3d/scene.dart';
import 'package:web/web.dart' as web;

/// What `fscene-viewer.js` leaves for the engine script it adds to the page,
/// under the name of the backend the script is built for.
extension type _Host._(JSObject _) implements JSObject {
  /// Where the engine's shaders and tables are served from.
  external String get assets;

  /// Takes the function that makes a viewer on a canvas.
  external void ready(JSFunction createViewer);
  external void failed(String message);
}

Future<void> main() async {
  const backend = bool.fromEnvironment('flutter_scene.webgpu')
      ? 'webgpu'
      : 'webgl2';
  final hosts = globalContext.getProperty<JSObject>('__fsceneViewer'.toJS);
  final host = hosts.getProperty<_Host>(backend.toJS);
  try {
    installBrowserHost(assets: UrlAssetSource(base: Uri.parse(host.assets)));
    await Scene.preload(effects: false, shaderVariants: false);
    assert(gpu.gpuBackendName == backend);
    host.ready(
      ((web.HTMLCanvasElement canvas, ViewerCallbacks callbacks) =>
              createJSInteropWrapper(ViewerHandle(canvas, callbacks)))
          .toJS,
    );
  } catch (error) {
    host.failed('$error');
  }
}
