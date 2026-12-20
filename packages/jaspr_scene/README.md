# jaspr_scene

A [Jaspr](https://jaspr.site) component that draws a 3D scene on a canvas, using the [Scene engine](https://fscene.dev) with WebGL2 or WebGPU. There is no Flutter on the page, so nothing but the engine and your scene is downloaded.

```dart
SceneView(
  classes: 'scene',
  create: () => SceneViewContent(
    scene: Scene()
      ..add(
        Node(
          mesh: Mesh(CuboidGeometry(Vector3.all(1)), PhysicallyBasedMaterial()),
        ),
      ),
    camera: PerspectiveCamera(position: Vector3(2, 2, 4)),
  ),
)
```

## Requirements

- Jaspr 0.23 or 0.24. Jaspr 0.23's build tools stop at Dart 3.13, so on Dart 3.14 use the 0.24 beta, which is what the example runs on.
- Dart 3.13.5 or newer.
- The `impellerc` shader compiler, for the one build command below. A `dart` that belongs to a Flutter SDK already has it. With a plain Dart SDK, the command downloads a pinned copy when asked to.

## Setup

### 1. Add the packages

```sh
dart pub add jaspr_scene scene3d vector_math
```

`scene3d` is the engine. It is a direct dependency because your code imports its API and because you run its build command.

### 2. Build the engine's shaders

From your app's root:

```sh
dart run scene3d:build --output web
```

With a plain Dart SDK, add `--fetch-impellerc`.

This compiles the engine's shaders, plus any models and materials under `assets/`, and writes them into `web/`. Jaspr serves that folder and copies it into every build, so the browser finds them at the site root.

Run it again after upgrading `scene3d` or changing a file under `assets/`. Jaspr does not run it for you.

The output is generated, so keep it out of version control:

```
# .gitignore
flutter_scene_generated/
web/flutter_scene_generated/
web/packages/
web/assets/
web/scene_assets.json
```

### 3. Add a view

In static and server mode, a component only runs in the browser when it is a `@client` component, so put the view in one. In client mode, use `SceneView` anywhere.

```dart
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/jaspr_scene.dart';
import 'package:scene3d/scene.dart' hide Component;
import 'package:vector_math/vector_math.dart';

@client
class Hero extends StatelessComponent {
  const Hero({super.key});

  @override
  Component build(BuildContext context) {
    return SceneView(
      classes: 'scene',
      create: () {
        final scene = Scene();
        final cube = Node(
          mesh: Mesh(CuboidGeometry(Vector3.all(1)), PhysicallyBasedMaterial()),
        );
        scene.add(cube);

        var angle = 0.0;
        return SceneViewContent(
          scene: scene,
          camera: PerspectiveCamera(position: Vector3(2, 2, 4)),
          onFrame: (deltaSeconds) {
            angle += deltaSeconds;
            cube.localTransform = Matrix4.rotationY(angle);
          },
        );
      },
    );
  }
}
```

Jaspr and the engine each export a `Component`, and `package:jaspr/dom.dart` and the engine each export an `Animation`, so hide the engine's as above or import the engine with a prefix.

`create` runs once, in the browser, after the engine's shaders have loaded. It never runs while the page is pre-rendered, where the view writes only an empty `<canvas>`. `onFrame` runs before every frame with the seconds since the last one.

### 4. Give the canvas a size

The scene fills the canvas's CSS box, and a canvas with no CSS size is 300 by 150 pixels. Size it through `classes` or `styles`.

```dart
css('.scene').styles(display: .block, width: 100.percent, height: 480.px)
```

### 5. Run it

```sh
jaspr serve
```

`jaspr build` works the same way and needs no extra flags.

## Loading models and materials

Put `.glb` models and `.fmat` materials under `assets/` and run the build command again. Then load them in `create`, which may be async.

```dart
create: () async {
  final scene = Scene();
  scene.add(await loadScene('assets/robot.glb'));
  return SceneViewContent(
    scene: scene,
    camera: PerspectiveCamera(position: Vector3(0, 1.5, 4)),
  );
},
```

## Pointer and keyboard input

`events` puts listeners on the canvas element. Keep what they change in your component's state and read it in `onFrame`.

```dart
SceneView(
  create: _create,
  events: {
    'pointermove': (event) {
      final move = event as web.PointerEvent;
      _yaw -= move.movementX * 0.008;
    },
  },
)
```

Import the event types from `package:universal_web/web.dart`, which also compiles where the page is pre-rendered.

## WebGPU

WebGL2 is the default. The backend is chosen when the site is compiled, so a build ships only one. For WebGPU, write the WGSL shaders and set the define:

```sh
dart run scene3d:build --output web --webgpu
jaspr build --dart-define-client=flutter_scene.webgpu=true
```

## Where assets are served from

The engine fetches its shaders and assets from the document's base URL. Jaspr's `Document` sets that to `/`, so a view on any route finds them at the site root. A site deployed under a path needs only its `Document(base: '/that/path/')`.

To serve them from somewhere else, pass `assetBase`. Every view on a page shares one.

```dart
SceneView(assetBase: Uri.parse('https://cdn.example.com/scene/'), create: _create)
```

## Good to know

- The view owns the scene `create` returns and disposes it when the view leaves the page.
- A rebuild with a different `create` does not run it again. Give the view a new `key` to start over.
- Frames stop while the canvas is scrolled out of view or the tab is hidden.
- `pixelRatio` lowers the resolution for speed, such as `pixelRatio: 1` on a dense display.
- `onError` receives a failure to start the engine or an exception from `create`.
- `jaspr build --experimental-wasm` does not compile yet. Jaspr's wasm build fails on conditional imports in packages the engine depends on, so build to JavaScript.

## Example

[`example/`](https://github.com/bdero/flutter_scene/tree/master/packages/jaspr_scene/example) is a static Jaspr site with a lit scene and an orbit camera.

The engine's API is documented with [`scene3d`](https://pub.dev/documentation/scene3d/latest/) and at [fscene.dev](https://fscene.dev).
