# web_standalone

The Scene engine on a plain web page, with no Flutter. It depends on `scene_core` and `scene3d` alone, resolves outside the workspace, and draws a lit scene with two `.fmat` materials and an animated model through WebGL2 or WebGPU.

## Run it

From this directory:

```sh
dart pub get
dart run scene3d:build --output web --scene assets_src/dash.glb
dart compile js -O2 -Ddart.vm.product=true -o web/main.dart.js web/main.dart
python3 -m http.server -d web 8000
```

Then open `http://localhost:8000/`.

`-Ddart.vm.product=true` is what makes it a release build of the engine. Flutter's tool passes it for you, a plain `dart compile js` does not, and without it the page keeps the engine's debug checks and its hot reload watcher, which fetches every asset a second time.

The build command compiles the engine's shaders, the scenes it is given, and every `.fmat` under `assets/`, then copies them into `web/` beside the page. It needs an `impellerc`, which it takes from a Flutter SDK when `dart` belongs to one. With a plain Dart SDK, add `--fetch-impellerc` to download a pinned one. Or add `--compiler=scenec`, which compiles with the engine's own compiler in a quarter of the time and needs no `impellerc`.

## WebGPU

The backend is chosen when the page is compiled by default, so each build ships only one. Add the WGSL to the asset build and compile a second script:

```sh
dart run scene3d:build --output web --scene assets_src/dash.glb --webgpu
dart compile js -O2 -Ddart.vm.product=true -Dflutter_scene.webgpu=true -o web/main_webgpu.dart.js web/main.dart
```

Then open `http://localhost:8000/?backend=webgpu`.

A third build carries both and picks when the page starts, WebGPU where the browser hands out an adapter and WebGL2 otherwise. Each backend is a deferred part of the script, so the page fetches the one it runs:

```sh
dart compile js -O4 -Ddart.vm.product=true -Dflutter_scene.web_backend=auto -o web/viewer_auto.dart.js web/viewer.dart
```

Then open `http://localhost:8000/viewer.html?backend=auto`, which shows the backend it picked. `gpu.gpuBackendName` reads it in code.

## Viewer page

`web/viewer.dart` is a model viewer in its simplest form, one lit model under the studio environment on a ground that catches its shadow. Build its model and compile it the same way, then open `http://localhost:8000/viewer.html`:

```sh
dart run scene3d:build --output web --scene assets_src/flutter_logo_baked.glb
dart compile js -O4 -Ddart.vm.product=true -o web/viewer.dart.js web/viewer.dart
```

`tools/standalone_web/probe.mjs --gzip --summary --exclude 'scene\.'` lists what the page downloads before its first frame, file by file, with the model left out of the total.

Two more pages sit beside it to show where a page's bytes go. `web/minimal.dart` is one lit mesh with nothing loaded from a file, the engine's fixed cost, and `web/stage.dart` is the viewer with no model to load. `page.html?page=<name>` opens any compiled page, with `&backend=webgpu` for its WebGPU build. It also reads the build's `scene_assets.json` and adds a preload hint for each file the page is sure to fetch (the asset manifest, the core shaders, the lit shader it draws with, its model), so they download beside the script and not after it. That takes about a fifth off the first frame on a slow connection.

The three are compiled with `-Dflutter_scene.component_codecs=core`, which keeps the code for meshes, lights and cameras and leaves the other components a scene file can hold out of the script. They also pass `-Dflutter_scene.scene_scale=false`, which leaves out the library that batches still meshes and culls behind occluders. By default that library is a deferred part of the script, fetched when a scene first holds 64 meshes, so it costs a small page only the deferred loader (about 5 KB gzip where nothing else is deferred). The define drops that too.

`tools/standalone_web/script_size.mjs` says where a script's bytes come from, by package, library and class, out of the file `dart compile js --dump-info=json` writes. `--why <text>` lists what keeps a library in the script, and `--units` what each deferred part holds.

The viewer calls `Scene.preload(effects: false, shaderVariants: false)`, so it fetches the shaders it draws with and leaves the rest for first use. `web/deferred.dart` is the page test for that: it turns effects on while the scene is showing and fails if a frame it shows is missing a draw, and it loads a KTX2 texture and an HDR image, whose decoders are parts of the script fetched on first use.

## Scroll story

`web/scroll.dart` plays a scene by scrolling the page. One `SceneTimeline` holds the camera's path, the character's clips, the floor's color and the light, and a `BrowserScrollClock` follows a tall section whose canvas is held in view by `position: sticky`. Nothing is drawn while the page stands still:

```sh
dart run scene3d:build --output web --scene assets_src/dash.glb
dart compile js -O4 -Ddart.vm.product=true -o web/scroll.dart.js web/scroll.dart
```

Then open `http://localhost:8000/scroll.html`.

## WebAssembly

`wasm.html?page=<name>` opens a page compiled with `dart compile wasm`:

```sh
dart compile wasm -O4 --minify --enable-deferred-loading -Ddart.vm.product=true -o web/viewer.wasm web/viewer.dart
```

Leave `--enable-deferred-loading` off for a page that loads no deferred part. With it the main module is about a quarter larger, so the JavaScript build is the smaller download for a page like the viewer.

## Benchmark page

`web/bench.dart` fills the page with one stress scene from `examples/stress_scenes`, the same scenes `examples/stress_bench/lib/web_compare.dart` runs inside Flutter. `tools/standalone_web/probe.mjs --bench <seconds>` loads either one in headless Chrome and reports startup, download size, frame times, CPU and memory.

## Extended range

`web/hdr.dart` turns on `scene.hdrOutput`, which draws brighter than the display's white on a display with the range. It needs the WebGPU build:

```sh
dart compile js -O2 -Ddart.vm.product=true -Dflutter_scene.webgpu=true -o web/hdr_webgpu.dart.js web/hdr.dart
```

Then open `http://localhost:8000/page.html?page=hdr&backend=webgpu`. The status line names the range the canvas took, and `&force=1` draws in extended range on a display that reports none.
