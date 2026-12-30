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

## Indexed batches

Use `IndexedGeometryBuilder` for triangle meshes and LODs that share a
vertex layout. Upload the result and a `MaterialTable` once. Bind the
shared vertex stream and material uniform block once per pipeline, and
carry the material row in the instance stream. Keep batches separate
when pipelines, vertex layouts or texture bindings differ.

For direct rendering, bind each visible instance subrange and call
`GpuIndexedGeometry.draw` with its range ID and instance count. On a
backend reporting `supportsIndexedMultiDraw`, create a reusable
`IndexedDrawList` from the shared indices, a storage buffer of 20-byte
records and optionally a GPU count. Pass that list to
`createIndexedMultiDraw`. Each frame, write the records, call `prepare`
before the render pass, bind the full instance stream and call `execute`.
Keep the source buffers alive through completion and dispose the batch,
geometry and material table when done.

The optional `shaders/indexed_draws.comp` kernel consumes
`geometry.drawTemplates(instancesPerRange)` and one uint instance count
per range. Cull into the corresponding fixed-size instance segments first.
Clear the draw count to zero, set DrawConfig.x to the number of ranges
and dispatch one group per 64 ranges, rounding up. Allocate one output
record per range. Keep writes to the segments within their capacities.
The kernel skips empty ranges and writes a dense prefix in unspecified
order, suitable for opaque draws. Use separate ordered dispatches for
clearing, culling and building commands. A fixed-size list instead needs
a valid record for every slot, including unused zero-instance draws.
