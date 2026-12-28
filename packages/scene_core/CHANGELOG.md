## 0.25.0

* Web scenes recover from a lost WebGL2 context. Meshes, textures and lighting come back on their own, and nothing draws meanwhile.
* `graphicsContextLost` reports a lost context, for an app to offer a reload when the browser does not return it. `recoverLostGraphicsContext = false` turns recovery off to save the storage it needs.
* Split out of `flutter_scene`.
* `package:scene_core/browser.dart` runs the engine on a plain web page (`installBrowserHost`, `BrowserSceneHost`, `UrlAssetSource`, `CanvasPresenter`), and `package:scene_core/host.dart` exposes the host seam.
* Expose GPU backend contracts in `gpu_backend.dart` and target-specific shader bundle reading in `shader_bundle.dart` for standalone hosts.
