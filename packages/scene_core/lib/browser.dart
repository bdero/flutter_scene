/// Runs the engine on a plain web page, with no Flutter.
///
/// Call [installBrowserHost] once at startup. The engine then fetches its
/// assets by URL and draws with WebGL2, or with WebGPU when compiled with
/// `-Dflutter_scene.webgpu=true`.
///
/// Web only. It imports `dart:js_interop`.
library;

export 'src/browser/browser_host.dart'
    show BrowserSceneHost, installBrowserHost;
export 'src/browser/canvas_presenter.dart' show CanvasPresenter;
export 'src/browser/url_asset_source.dart' show UrlAssetSource;
export 'src/gpu/web/host_images.dart' show hostImageFromImageBitmap;
