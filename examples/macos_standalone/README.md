# Orrery on macOS

This example animates a brass orrery using Scene's physically based materials,
shadows and 3D primitives. The [Metal backend](../../packages/scene_metal/README.md)
renders directly into a macOS window. The windowed app embeds the prebuilt
[Flutter Zero](https://github.com/knopp/flutter_zero) runtime for Dart and
AppKit integration. Scene owns the rendering pipeline.

## Run

Use Apple Silicon macOS 14 or newer with Xcode selected, Python 3, and a
standalone Dart SDK. No Flutter SDK, Flutter CLI, custom VM build or
`impellerc` is needed to run the example. The tested setup used an M1 Pro,
macOS 27, Xcode 27 and Dart 3.14.5. The generated Apple bindings reference
recent SDK types and may require a newer Xcode on older Macs.

Pub fetches [apple_metal](https://github.com/hippolabs-org/dart-metal/commit/91ca3046c5057061b91f39f78b07ecc067627174)
from its public Git repository at a pinned revision. Git must be on your path.

From the repository root, run

```sh
cd examples/macos_standalone
dart pub get
dart run bin/main.dart
```

The example resolves outside the Flutter workspace. The first windowed
build downloads about 19 MB of checksum-pinned Flutter Zero artifacts into
`.dart_tool/flutter_zero/`. The installed SDK stays unchanged. Running
`./tool/run_macos.sh` invokes the same Dart command.

The [packager](../../packages/scene_metal/tool/package_macos.py) compiles
the Dart app ahead of time, links a small AppKit launcher with Xcode and
starts `build/Orrery.app`. This is a release runtime without hot reload.
Run `build/Orrery.app/Contents/MacOS/Orrery` to launch the existing build
immediately. Close the window or press Command-Q to quit.

AppKit and the root Dart isolate share the main thread in one process.
Dart draws the final pass directly into a Metal drawable. The app includes
the [packaged shaders](../../packages/scene_metal/assets/macos) and compiles
them through Metal on demand. Headless mode uses the installed Dart VM
and skips the Flutter Zero download.

## Hot reload

Run `dart run bin/main.dart --hot` from this example. The first debug
launch fetches about 47 MB of pinned Flutter Zero artifacts. It uses a
temporary debug bundle and leaves the release app in `build/` untouched.

Once the terminal says `Hot reload ready`, edit the ring rotation speed
inside `Orrery.animate` in `bin/orrery.dart` and save. The runner automatically
reloads changed Dart sources after a short pause. The animation continues
with its existing objects and elapsed time. A compile error leaves the
previous version running. Fix the source and save again.

The watcher tracks Dart files imported by the app and its local packages.
Use `dart run bin/main.dart --hot --no-watch` for manual mode. Press **r**
to reload immediately in either mode.

Press **R** to rebuild the Dart kernel and restart the debug window with
fresh state. Use this for constructor changes or initialization in `main`.
Press **q** or close the window to quit. Restart the entire command after
changing dependencies, build hooks, native code or packaged assets.

## Verify

```sh
dart analyze
MTL_DEBUG_LAYER=1 dart test
dart run bin/main.dart --headless
MTL_DEBUG_LAYER=1 ./tool/run_macos.sh --frames=120
```

The tests check the packaged shader entries, 3D textures, command completion
and pixel differences between two rendered frames. Headless mode writes
`.dart_tool/orrery.png` using the same Metal renderer. The last command opens
the window and exits after 120 frames. The success message includes the
presented frame count and process ID. Both paths need a Metal device.

For a live hot reload regression test, run
`MTL_DEBUG_LAYER=1 python3 tool/test_hot_reload.py` after `dart pub get`.
The test opens a temporary copy of the example, saves a syntax error,
then corrects it with an atomic file replacement. It checks that the
original model keeps animating and its frame counter advances.

## Updating the shaders

Only maintainers changing Scene's GLSL, shader manifests, material definitions
or bundle format need to regenerate the assets. From this example directory,
use Dart with a compatible `IMPELLERC` executable set in the environment or
Dart from a Flutter SDK with its engine tools installed.

```sh
dart run tool/generate_metal_shaders.dart
dart test
```

The command runs Scene's existing macOS shader build in a temporary directory.
Commit the refreshed `packages/scene_metal/assets/macos/` files alongside the
source changes. The current snapshot was generated with Flutter 3.50.3's
`impellerc`. Generating new custom GLSL materials also requires a separate
build step.
