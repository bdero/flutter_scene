## Unreleased

* The WebGPU backend loads and reloads a shader library from the bytes of a WGSL sidecar, with `loadShaderLibraryFromBytesAsync`.
* The WebGL2 and WebGPU backends check GPU calls with one set of rules, so a bad texture, buffer, render target, binding or draw fails alike on both with a message naming the call.

## 0.25.3

* The WebGPU backend shows a half-float frame on a page canvas in extended range. `GpuCapabilities.extendedRangeCanvas` reports where that works.
* `--dart-define=flutter_scene.web_backend=auto` builds a web app with both backends, which picks WebGPU when the browser hands out an adapter and WebGL2 otherwise. Each backend is a deferred library, so a page fetches only the one it runs. `gpuBackendName` says which. `flutter_scene.webgpu=true` stays the smallest build.
* `CanvasPresenter.framesShown` counts the new frames a canvas has shown.
* `PrimitiveType` is exported from `gpu.dart`.
* Shader bundles are read and written by the package's own code, and the `flat_buffers` dependency is gone.

## 0.25.2

* `textureLimits` (`GpuTextureLimits`) reports the device's largest 2D texture side, plus its array layer and 3D texture limits on web, which are null on native until Flutter GPU reports them.
* The web backends throw a `RangeError` for a texture larger than a device limit, where they used to fail without a Dart error.
* `PixelFormat` adds sample-only half-float and normalized 16-bit formats, which work on the web backends today.
* Fix WebGL2 throwing on a 16-bit or float data texture whose bytes start at an unaligned offset.
* Fix a texture keeping the anisotropic filtering of an earlier draw on WebGL2.
* Fix a replacement WebGL2 context keeping the texture size, anisotropy, and texture unit limits of the context it replaced.

## 0.25.0

* Web scenes recover from a lost WebGL2 context. Meshes, textures and lighting come back on their own, and nothing draws meanwhile.
* `graphicsContextLost` reports a lost context, for an app to offer a reload when the browser does not return it. `recoverLostGraphicsContext = false` turns recovery off to save the storage it needs.
* Split out of `flutter_scene`.
* `package:scene_core/browser.dart` runs the engine on a plain web page (`installBrowserHost`, `BrowserSceneHost`, `UrlAssetSource`, `CanvasPresenter`), and `package:scene_core/host.dart` exposes the host seam.
