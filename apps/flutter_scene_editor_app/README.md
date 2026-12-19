# flutter_scene_editor_app

The standalone Flutter Scene Editor desktop application. The editor UI itself
lives in [`packages/flutter_scene_editor`](../../packages/flutter_scene_editor);
this app is the shell that owns the native windows, the MCP server, and the
packaging.

## Running it

From a fresh checkout, on Flutter 3.50 stable or newer:

```sh
flutter pub get                                   # from the repo root
cd apps/flutter_scene_editor_app
flutter run -d macos --enable-flutter-gpu
```

No patches, no `flutter config` flags. The app enables the framework's
windowing feature itself (see below).

## The windowing feature

The editor's macOS runner is headless: it creates no window of its own,
because multi-view mode has to be entered before any view controller exists,
so every window originates from Dart through the framework's experimental
windowing API.

That API is gated behind `isWindowingEnabled`, which normally comes from a
`FLUTTER_ENABLED_FEATURE_FLAGS` dart-define. `flutter_tools` declares the
feature master-only, so on stable `flutter config --enable-windowing` writes
the setting but the define never reaches the build. The flag is a plain
mutable `bool` and the framework's guards read it at call time, so
[`lib/main.dart`](lib/main.dart) sets it directly instead. That is the whole
workaround, and it disappears when windowing reaches stable upstream
([flutter/flutter#30701](https://github.com/flutter/flutter/issues/30701)).

## Packaging a distributable

```sh
dart tool/package_editor.dart --platform macos \
    [--sign-identity "Developer ID Application: ..."] \
    [--notarize-profile <notarytool keychain profile>]
```

The packaged bundle carries the offline shader toolchain the editor needs to
compile `.fmat` materials at runtime: the SDK's `impellerc`, its `shader_lib`
includes, flutter_scene's framework GLSL, and a `tool_manifest.json` recording
the Flutter revision everything was built from. Run it on the host you are
packaging for; cross-packaging is unsupported.
