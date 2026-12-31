# scene_metal

An experimental Metal graphics backend and file-based Scene host for the
Dart VM on Apple Silicon. See the [macOS example](../../examples/macos_standalone)
for the window launcher, scene and integration tests.

Pub fetches [apple_metal](https://github.com/hippolabs-org/dart-metal/commit/91ca3046c5057061b91f39f78b07ecc067627174)
from its public Git repository at a pinned revision. Git must be on your path.

## Rendering

`installMetal` installs the host and GPU backend before `Scene.preload()`.
The host resolves app assets from the working directory and engine assets
from the scene3d package. The host exposes [the packaged shaders](assets/macos)
through Scene's existing asset manifest. Each compressed bundle contains
Metal Shading Language source and reflection metadata for macOS. The host
decompresses bundles on demand. A matching app-generated asset overrides
the packaged version. Normal builds require neither the Flutter SDK nor `impellerc`.
See [Updating the shaders](../../examples/macos_standalone/README.md#updating-the-shaders)
to refresh the snapshot.

The renderer compiles Metal functions on demand with
[apple_metal](https://github.com/hippolabs-org/dart-metal).
It uses the reflected Metal resource indices and vertex attributes to
build pipeline variants. Rendering supports indexed and instanced draws,
depth and stencil tests, blending, multisample resolves, render-to-mip,
2D arrays, cube maps, 3D textures and color readback.

For sampled data, Metal supports linear filtering of R16 and RG16 half
floats, R16 and RG16 signed and unsigned normalized values, and RGBA16
unsigned normalized values. Upload raw binary16 bits for half floats.
These seven formats are sample-only in Scene. RGBA16Float retains its
render-target and storage support.

Read `textureLimits` from `package:scene_core/gpu.dart` for the maximum
2D side, array layer count and volume side. Metal enforces the same
2D side limit on width and height. On Apple Silicon the maximum array
layer count and maximum volume side are both 2048. A 3D upload writes
one Z slice at a time.

For offscreen work, allocate an `ExternalRenderTarget`, call
`Scene.renderViewsToTargets`, await `whenGpuDone` and read the color texture
with `MetalBackend.readTextureAsync`. Release owned textures through
`backend.host.releaseTexture` when finished.

## Optional native command stream

The regular backend calls Apple Metal bindings directly from Dart. For long
runs of direct draws, build the optional Objective-C++ encoder from the
package directory with the macOS command line tools.

```sh
xcrun clang++ -std=c++17 -fobjc-arc -dynamiclib -O3 -framework Foundation \
  -framework Metal native/command_stream.mm -o command_stream.dylib
```

Open the matching library once and reuse the allocation across passes.
Bind a pipeline as usual before recording.

```dart
final stream = MetalCommandStream.open(libraryPath, capacity: 200000);
try {
  final stats = stream.encode(pass, () {
    for (final view in triangles) {
      pass.bindVertexBuffer(view);
      pass.draw(3);
    }
  });
  // stats.calls counts packet submissions. stats.nativeUs times those calls.
  commands.submit();
} finally {
  stream.dispose();
}
```

Each 32-byte packet holds a buffer binding, offset change, direct draw or
indexed draw. Both draw forms support instancing. Vertex and fragment buffer
bindings include uniforms and storage. The normal Metal pass still resolves
the pipeline, manages depth state and owns submission. Other encoder operations
such as scissor, texture and pipeline changes flush pending packets first.
Capacity is measured in packets. A full stream flushes and continues.

The callback must run synchronously. Keep resources live through encoding,
and end the pass or submit after the callback returns. If recording throws,
the encoder closes and the command buffer rejects submission. The stream
can be reused with a new command buffer. See the
[draw comparison](../../examples/macos_standalone/README.md#individual-draw-calls)
for the AOT benchmark and validation steps.

### Streaming a Scene frame

Use `encodePasses` to capture buffer changes and direct and indexed draws
when Scene owns the passes. It accepts a synchronous producer of sequential
render passes on one backend. For example, wrap the call to
`scene.renderViewsToTargets` and await the returned frame outside the scope.

```dart
final frame = stream.encodePasses(backend, () => scene.renderViewsToTargets(views));
await frame.whenGpuDone;
```

Submit all commands before returning from the callback. Nested recording,
overlapping render passes and disposing a busy stream are rejected. An
unfinished pass is closed and its command buffer cannot be submitted.
Commands already committed to Metal remain submitted.

The general stream preserves the order of state changes. A frame can
require several packet calls even with few draws. For a known compatible
range inside a custom geometry, use `MetalVertexBatch.pipelineOf(pass)`
to key a separate batch per pipeline. Choose one recording method per pass.

### Reusing draw packets

For repeated direct draws from one vertex buffer, `MetalVertexBatch` resolves
the pipeline and depth state once per execution. Each draw uses the same
vertex count, instance count, primitive and slot. The pipeline needs an
explicit vertex layout. Bind the other inputs, including any per-frame
uniforms and textures, on the pass before executing the batch.

```dart
final batch = MetalVertexBatch.open(
  libraryPath,
  pipeline: pipeline,
  vertexCount: 3,
  capacity: triangleCount,
);
try {
  batch.addRange(packedVertices, triangleCount);
  for (final pass in passes) {
    pass.bindPipeline(pipeline);
    batch.execute(pass);
  }
} finally {
  batch.dispose();
}
```

Use `add(view)` for arbitrary offsets or `addRange(view, count)` for a
contiguous range of tightly packed draws. The latter checks the range
once. Both produce the same two 32-byte packets per draw as the general
stream. Capacity is measured in draws and exceeding it throws. Each
execution starts with a full vertex binding, making replay independent of
the previous encoder's state. Every execution still sends all draws to Metal.

Keep the vertex buffer alive through execution. The batch references its
contents, so observe normal GPU synchronization when changing them. For
different offsets, order or buffer identity, call `clear()` and refill.
An unchanged batch can be replayed across frames without refilling. Use
the general stream for mixed pipelines, indexed draws or state changes
between draws.

## Compute and indirect drawing

Build a compute pipeline from a desktop Metal entry with
`backend.createComputePipeline`. A compute pass retains its bindings by
shader across dispatches. Each pass uses a single serial compute encoder
and rebinds only the resource groups that changed. Switching pipelines
or reloading a shader invalidates the cached native bindings. Sampled textures, writable mip views, uniforms and storage
buffers are supported. Bind storage buffers at 16-byte aligned offsets.

`dispatchIndirect`, `drawIndirectPass` and `drawIndexedIndirectPass` read
12, 16 and 20 bytes respectively at a four-byte aligned argument offset.
The GPU producer must keep counts within the actual buffer capacities.
Use `bindRenderPassStorageBuffer` to consume compacted output in the vertex
or fragment stage. See the [field example](../../examples/macos_standalone/bin/field.dart).
`readBufferAsync` queues a snapshot for diagnostics.

New bundles provide workgroup sizes and storage layouts in reflection.
For the older bundled Scene kernels, the backend recognizes the
SPIRV-Cross Metal declarations for buffer indices and workgroup sizes.
Their missing block sizes and runtime strides are reported as zero, so
only range and alignment checks apply to those buffers.

## Indexed multi-draw

On supported Apple silicon devices, `backend.createIndexedMultiDraw` builds
a reusable Metal indirect command buffer for a list of uint32 triangle
draws. Call `prepare` after the compute producer and before starting the
render pass. A Metal kernel translates the packed indexed records and
writes the execution range. It clamps a supplied GPU count to capacity.
Without a count the entire list is processed. Zero-instance commands are
reset so a reused slot cannot draw last frame’s contents.

Bind the pipeline, shared vertex streams and uniforms once, then call
`execute` on the batch. The ICB inherits those bindings. The backend
uses a separate pipeline variant with indirect command support and declares
the indirectly referenced index buffer to Metal. Keep the buffers alive
through completion. See the [heterogeneous city](../../examples/macos_standalone/README.md#heterogeneous-city)
for the direct and indirect controls.

## Timing a frame

Capture the command buffers submitted while encoding a frame, then read
their GPU timestamps after completion.

```dart
final timed = backend.timeGpuWork(() => scene.renderViewsToTargets(groups));
await timed.result.whenGpuDone;
final gpuTime = timed.timing.elapsed;
```

This sums Metal's start-to-end intervals for render, compute and blit command buffers
and excludes Scene's trailing empty completion fence. It returns null for
an empty scope or unavailable timestamps. Intervals can overlap within a frame or across
frames and include GPU stalls. Their sum can exceed frame latency. Use elapsed wall time across a drained batch
for throughput. See the [benchmark](../../examples/macos_standalone/README.md#compare-backends).

## Metal optimizations

`installMetal` accepts an `optimizations` iterable, empty by default. Select
individual values from `MetalOptimization` or pass `MetalOptimization.values`
as the standalone showcase does. The general Scene benchmark can toggle
them without recompilation. Throughput depends on the workload and host
scheduling, so measure before enabling them for an application.

- `qos` requests interactive priority for the synchronous portion of
  `backend.runFrame(() => ...)`. The override ends when the closure returns,
  even if it throws. Await GPU completion outside the scope. The macOS
  window host already wraps its draw callback.
- `memoryless` uses tile memory on supported devices for single-level,
  render-only transient 2D attachments. Clear or discard on entry and
  discard or resolve on exit. Use private storage for attachments that must
  be loaded again, sampled, retained across passes or read back.
- `fences` lets an empty queue fence join a pending tracked submission.
  Any intervening untracked commit prevents reuse. Drawables, blits and
  other work always submit their own native commands.
- `mapped` keeps a typed view of shared buffer contents until release.
  Each overwrite still copies the supplied range, and existing completion
  tracking still protects storage used by earlier frames.
- `bindings` caches bindings and raster state per render encoder. Streams,
  uniforms and storage buffers share a stage's registers. Rebinding the
  same buffer with a new offset updates only that offset.

The timing scope also exposes `timed.timing.metrics`. Counters distinguish
native commits, folded fences, memoryless attachments, upload bytes, mapping
reuse, skipped bindings and offset updates. CPU intervals use microseconds.
`encoderOpenUs` includes Scene work during creation and use of render passes.
`uploadUs` covers shared buffer writes, and `submitUs` covers registration
and commit after ending the pass. These intervals can overlap.

## Window presentation

The [launcher](native/launcher.mm) starts Flutter Zero’s prebuilt macOS
engine inside AppKit. The root Dart isolate runs on the main thread.
Dart passes the backend’s Metal device to the host, which creates the
window and a framebuffer-only BGRA8 `CAMetalLayer`. Dart yields to AppKit
between frames. `runMetalApplication` requests engine shutdown after the
scene has been disposed and propagates failures to the process exit code.

Each frame, [Dart](lib/src/window.dart) acquires a drawable from the layer.
The backend wraps its existing texture as Scene's external color target.
The command buffer writing that target schedules presentation before commit.
The callback must submit a single command buffer targeting the drawable and
await completion. Dart then releases the texture and drawable references.
The final pass writes directly to the drawable. Offscreen passes for lighting,
shadows and post-processing can still use their own intermediate textures.

The command queue posts completion back to Dart asynchronously.
`runMetalWindow` allows up to three outstanding draws by default. Set
`maxFramesInFlight` to 1, 2 or 3 to change the limit. The host drains
outstanding draws before closing the window.

This proof of concept supports one window with a fixed render size and
layer display sync.
It has no input forwarding, compressed formats or inline GLSL. Use offscreen targets for readback.

## Building the host

Run the example with `dart run bin/main.dart`. The installed SDK runs
native asset hooks for Objective-C and Metal. The CLI entry point then
replaces itself with [package_macos.py](tool/package_macos.py), which reads
the Dart CLI native asset manifest, bundles the libraries and rewrites
their paths relative to the app executable.

The script downloads the prebuilt universal FlutterMacOS framework,
Apple Silicon snapshot generator, platform kernel and license from the
[Flutter Zero build](https://github.com/knopp/flutter_zero/tree/2750f4fc9e845f498151c1cb9b2aaab876158361).
It fetches the matching kernel compiler and its Dart AOT runner using two
HTTP byte ranges from Zero’s SDK archive. Updating the engine pin requires
updating all checksums and those ranges together. The native asset manifest
format is also SDK-dependent. A compiler from a different SDK can reject
the platform kernel even if the package language versions are compatible.

Xcode links the Dart AOT assembly into the small AppKit executable and
exports the snapshot symbols for Zero. The app bundles the prebuilt engine,
native libraries, Scene resources and Metal shaders. It is intended for
local development and has no distribution signing or notarization.

## Debug runner

With `--hot`, the [runner](tool/hot_reload.py) uses Zero’s prebuilt JIT
framework, isolate snapshot and incremental front end. The runner and
compiler stay alive outside the app. AppKit, the Dart isolate, and Metal
still share a single app process. The runner connects to the authenticated
loopback VM service and invokes `reloadSources` with a local kernel delta.
It accepts a delta only after the VM accepts it. Failed edits remain
pending for the next reload. A restart recreates the compiler and app.

The runner polls the compiler’s local Dart source list every 200 ms and
combines saves until one quiet interval. It checks modification time, size
and inode to catch atomic editor saves. It skips the pub cache and does
not traverse the project tree. Use `--hot --no-watch` to disable polling.

Run `python3 -B -m unittest discover -s tool` here to check the reload
protocol. See the [example](../../examples/macos_standalone/README.md#hot-reload)
for a live check on a Metal device.

## Check the backend

This package resolves outside the Flutter workspace. From this directory run
`dart pub get` and `dart analyze`. Run the GPU tests from
`examples/macos_standalone`.
