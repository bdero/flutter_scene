# scene_core

The Flutter-free base of the Scene engine. It holds the GPU interface with its WebGL2 and WebGPU backends, the host seam an embedder implements, and the value types the engine's API is written in.

Most apps depend on [`flutter_scene`](https://pub.dev/packages/flutter_scene), which exports all of it. This package is for running the engine with no Flutter. On the web, `package:scene_core/browser.dart` installs a page as the host, and `package:scene_core/host.dart` is the seam for any other embedder.

## Providing a GPU backend

A native embedder supplies a `SceneHost` for assets, image decoding and frame
scheduling, and a `GpuBackend` for device resources and drawing. An external
package can implement both using public libraries. Install them in the same
isolate before preloading the scene or creating GPU resources.

```dart
import 'package:scene_core/gpu_backend.dart';
import 'package:scene_core/host.dart';

void install(SceneHost host, GpuBackend backend) {
  installSceneHost(host);
  installGpuBackend(backend);
}
```

Scene initializes the backend before requesting its context. A backend
that loads compiled shader bundles can select the entries for its target
with `readShaderBundle(data, backend: .vulkan)` from
`package:scene_core/shader_bundle.dart`. Register each loaded library with
`registerShaderLibrarySource` so reflection can find its bytes or asset key.

The browser still supplies its own GPU backend. Applications using an
existing backend can keep importing `package:scene_core/gpu.dart`.
