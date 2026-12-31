# jaspr_scene example

A static Jaspr site with a lit scene, an orbit camera, buttons that pick a sphere, and a label anchored to it.

- [`lib/components/showcase.dart`](lib/components/showcase.dart) holds the view and the HTML around it. It runs on the server and in the browser.
- [`lib/scenes/showcase_scene.dart`](lib/scenes/showcase_scene.dart) declares the scene. It runs in the browser only.

## Run it

From this directory, with `jaspr_cli` 0.24 installed:

```sh
dart pub get
jaspr serve
```

The first build compiles the engine's shaders, which takes a few minutes. It needs an `impellerc`, which it takes from a Flutter SDK when `dart` belongs to one, and downloads otherwise.

In the repository, `pubspec_overrides.yaml` points the engine and the package at the checkout.

## WebGPU

Add a `build.yaml` that turns on `webgpu` for `jaspr_scene:scene_assets` (the package README has it), then:

```sh
jaspr serve --dart-define-client=flutter_scene.webgpu=true
```
