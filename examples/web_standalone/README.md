# web_standalone

The Scene engine on a plain web page, with no Flutter. It depends on `scene_core` and `scene_world_3d` alone, resolves outside the workspace, and draws a lit scene with two `.fmat` materials and an animated model through WebGL2 or WebGPU.

## Run it

From this directory:

```sh
dart pub get
dart run scene_world_3d:build --output web --scene assets_src/dash.glb
dart compile js -O2 -o web/main.dart.js web/main.dart
python3 -m http.server -d web 8000
```

Then open `http://localhost:8000/`.

The build command compiles the engine's shaders, the scenes it is given, and every `.fmat` under `assets/`, then copies them into `web/` beside the page. It needs an `impellerc`, which it takes from a Flutter SDK when `dart` belongs to one. With a plain Dart SDK, add `--fetch-impellerc` to download a pinned one.

## WebGPU

The backend is chosen when the page is compiled, so each build ships only one. Add the WGSL to the asset build and compile a second script:

```sh
dart run scene_world_3d:build --output web --scene assets_src/dash.glb --webgpu
dart compile js -O2 -Dflutter_scene.webgpu=true -o web/main_webgpu.dart.js web/main.dart
```

Then open `http://localhost:8000/?backend=webgpu`.

## Benchmark page

`web/bench.dart` fills the page with one stress scene from `examples/stress_scenes`, the same scenes `examples/stress_bench/lib/web_compare.dart` runs inside Flutter. `tools/standalone_web/probe.mjs --bench <seconds>` loads either one in headless Chrome and reports startup, download size, frame times, CPU and memory.
