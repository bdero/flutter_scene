# jaspr_scene example

A static Jaspr site with a lit scene and an orbit camera. [`lib/components/spinning_scene.dart`](lib/components/spinning_scene.dart) holds the view, and the rest of the page is plain pre-rendered HTML.

## Run it

From this directory, with `jaspr_cli` 0.24 installed:

```sh
dart pub get
dart run scene3d:build --output web
jaspr serve
```

The build command needs an `impellerc`, which it takes from a Flutter SDK when `dart` belongs to one. With a plain Dart SDK, add `--fetch-impellerc`.

In the repository, `pubspec_overrides.yaml` points the engine and the component at the checkout.

## WebGPU

```sh
dart run scene3d:build --output web --webgpu
jaspr serve --dart-define-client=flutter_scene.webgpu=true
```
