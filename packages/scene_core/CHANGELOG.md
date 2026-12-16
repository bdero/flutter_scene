## Unreleased

* `graphicsContextLost` reports when the browser has dropped the graphics context, so an app can offer to reload the page.
* Fix a lost WebGL2 context throwing on every frame. Scenes draw nothing instead.
* Split out of `flutter_scene`.
* `package:scene_core/browser.dart` runs the engine on a plain web page (`installBrowserHost`, `BrowserSceneHost`, `UrlAssetSource`, `CanvasPresenter`), and `package:scene_core/host.dart` exposes the host seam.
