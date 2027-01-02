# jaspr_scene

Realtime 3D scenes for [Jaspr](https://jaspr.site) sites, drawn by the [Scene engine](https://fscene.dev) on WebGL2 or WebGPU. There is no Flutter on the page, so nothing but the engine and your scene is downloaded.

A scene is a tree of components, described in `build` and updated with `setState`.

```dart
// lib/scenes/shoe_scene.dart
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/scene.dart';

class ShoeScene extends StatefulComponent {
  const ShoeScene({this.colorway, super.key});

  final String? colorway;

  @override
  State<ShoeScene> createState() => _ShoeSceneState();
}

class _ShoeSceneState extends State<ShoeScene> {
  final List<SceneComponent> _camera = [
    CameraComponent(),
    OrbitCameraController(distance: 4),
  ];

  @override
  Component build(BuildContext context) {
    return .fragment([
      SceneNode(components: _camera),
      SceneModel('assets/shoe.glb', variant: component.colorway),
    ]);
  }
}
```

```dart
// lib/components/product_viewer.dart
import 'package:jaspr/dom.dart';
import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/jaspr_scene.dart';

// The scene needs the engine, which only runs in the browser.
@Import.onWeb('../scenes/shoe_scene.dart', show: [#ShoeScene])
import 'product_viewer.imports.dart';

@client
class ProductViewer extends StatelessComponent {
  const ProductViewer({super.key});

  @override
  Component build(BuildContext context) {
    return SceneView(
      styles: Styles(height: 400.px),
      loadingBuilder: (_, _) => const p([.text('Loading')]),
      builder: (context) => [ShoeScene()],
    );
  }
}
```

- **Declared.** Nodes, meshes and models are components. A rebuild writes only what changed to the engine.
- **Pre-rendered.** The server writes the canvas and the loading state, and the scene appears when the page hydrates.
- **Mixed with HTML.** `SceneAnchor` places HTML at a point in the scene, and `onTap` goes on any node, mesh or model.
- **Built for you.** `jaspr serve` and `jaspr build` compile the shaders and convert your models.

## Requirements

- Jaspr 0.23 or 0.24. Jaspr 0.23's build tools stop at Dart 3.13, so on Dart 3.14 use the 0.24 beta, which is what the example runs on.
- Dart 3.13.5 or newer.
- The `impellerc` shader compiler. A `dart` that belongs to a Flutter SDK already has it. With a plain Dart SDK, the build downloads a pinned copy and checks it against a sha256.

## Setup

```sh
dart pub add jaspr_scene
```

That is all. The package's builder runs with `jaspr serve` and `jaspr build`. **The first build compiles every engine shader, which takes a few minutes.** Later builds reuse the result.

The build keeps its work in `flutter_scene_generated/` in your project. Keep it out of version control.

## The two libraries

- `package:jaspr_scene/jaspr_scene.dart` has `SceneView`. It works on the server and in the browser, and on the server it brings none of the engine with it.
- `package:jaspr_scene/scene.dart` has everything that goes inside a view, and the engine itself. **Import it in the browser only.**

So in static and server mode, keep a scene in a file of its own and import it with `@Import.onWeb`, as above. `jaspr serve` and `jaspr build` write the `.imports.dart` file. In client mode there is no server, so import the scene file directly and use `SceneView` anywhere.

A `SceneView`'s `builder` runs only in the browser, and only once the engine has started, so it and the components it returns may make geometry and materials freely.

The engine has a `Component` class too, for behavior attached to a node. `scene.dart` exports it as `SceneComponent`.

## Size the view

The view needs a height, from its `styles` or `classes` or from its parent. Its `id`, `classes`, `styles` and `attributes` go on the element around the canvas.

## Nodes and meshes

`SceneMesh` draws a geometry with a material. Make both once and keep them in your state. They are compared by identity, so a rebuild with the same ones changes nothing, and making GPU resources in `build` is the one costly mistake.

```dart
class _BallState extends State<Ball> {
  final _geometry = SphereGeometry(radius: 0.5);
  final _material = PhysicallyBasedMaterial()
    ..baseColorFactor = Vector4(0.9, 0.1, 0.1, 1)
    ..roughnessFactor = 0.3;

  @override
  Component build(BuildContext context) {
    return SceneMesh(
      geometry: _geometry,
      material: _material,
      position: Vector3(0, 0.5, 0),
    );
  }
}
```

`SceneNode` groups other scene components, and carries engine components such as a light. Keep those instances in your state too.

```dart
final List<SceneComponent> _sun = [
  DirectionalLightComponent.aimed(
    DirectionalLight(castsShadow: true),
    Vector3(-0.4, -1, -0.3),
  ),
];

SceneNode(components: _sun)
```

Rebuild for structure, and use a component for motion. Something that moves every frame belongs in a `SceneComponent`'s `update`, not in a `setState` per frame.

`SceneNodeController` reaches the engine node a component manages. `SceneNodeHost` mounts a node you built in code, and `SceneSubtree` hangs scene components under one.

## Models

Put a `.glb` under `assets/` and the build converts it to a format that loads fast.

```dart
SceneModel(
  'assets/shoe.glb',
  variant: 'red',
  animations: const [SceneAnimationSpec('Spin', speed: 0.5)],
)
```

`SceneModel.url` fetches a `.glb` from any URL and imports it in the browser. `placeholder` and `error` build scene components shown while a model loads and when it fails. A view with a `loadingBuilder` waits for every model in it before it shows the scene.

## Camera

The scene is drawn from its camera node, one that carries a `CameraComponent`. Put a camera controller on the same node and the canvas drives it: drag to turn, wheel or pinch to zoom, and the keyboard for `FlyCameraController`.

```dart
final List<SceneComponent> _camera = [
  CameraComponent(),
  OrbitCameraController(distance: 4),
];

SceneNode(components: _camera)
```

Leave the controller out for a fixed camera, and place the node with `position` and `rotation`. `cameraInput: false` on the view turns the input off.

## Interaction

A node, mesh or model takes `onTap`, `onHover`, `onPointerDown`, `onPointerMove`, `onPointerUp`, `onPointerCancel` and a CSS `cursor`.

```dart
SceneModel(
  'assets/shoe.glb',
  cursor: 'pointer',
  onTap: (event) => print(event.hit!.worldPoint),
)
```

An event goes to the nearest surface under the pointer and then to each node above it, until one calls `event.stopPropagation()`. A drag that turns the camera is not a tap. Call `event.claim()` in `onPointerDown` to drag the node instead.

The view's own `onClick` and `onPointerMove` report whatever is under the pointer, or that nothing is.

`SceneAnchor` places HTML at a point in the scene. Among a node's children it follows that node.

```dart
SceneNode(
  position: Vector3(0, 1, 0),
  children: [
    SceneAnchor(child: span([.text('Limited edition')])),
  ],
)
```

The HTML is in front of the scene even when something covers the point. Set `occlude` to hide it then, `normal` to hide it as its surface turns away, or `fadeEnd` to hide it with distance.

## Staging

`Stage` frames its children, lights them and puts a soft shadow under them.

```dart
Stage(
  environment: EnvironmentPreset.gallery,
  backdrop: StageBackdrop.blurred,
  children: [SceneModel('assets/shoe.glb')],
)
```

## Performance

- `renderMode: SceneRenderMode.onDemand` draws only when something changes, which suits a scene that mostly stands still.
- `warmUp: true` compiles the scene's shaders behind the loading state, so the first frames do not stall.
- `maxFrameRate` caps the frame rate to save power.
- A view scrolled out of sight, or in a hidden tab, stops drawing by itself.
- The engine fetches each material's and effect's shaders when a scene first draws with it. `SceneEngine.eagerShaders = true` fetches them all at the start.
- Have your host compress `.shaderbundle` files, which shrink several times over with gzip or brotli.

## WebGPU

WebGL2 is the default, and the backend is chosen when the site is compiled. For WebGPU, have the build write the WGSL shaders and set the define:

```yaml
# build.yaml
targets:
  $default:
    builders:
      jaspr_scene:scene_assets:
        options:
          webgpu: true
```

```sh
jaspr build --dart-define-client=flutter_scene.webgpu=true
```

## Build options

```yaml
# build.yaml
targets:
  $default:
    builders:
      jaspr_scene:scene_assets:
        options:
          # Model sources outside assets/ to convert.
          scenes:
            - models/shoe.glb
          # Write the WGSL the WebGPU backend loads.
          webgpu: false
          # Download the shader compiler when no Flutter SDK has one.
          fetch_impellerc: true
```

The assets are served from `scene/` on your site. Set `SceneEngine.assetBase` before the first view loads to serve them from somewhere else. A site deployed under a path needs only its `Document(base: '/that/path/')`.

`dart run jaspr_scene:build` runs the same build by hand, into `web/scene`.

## Good to know

- A view owns its scene and disposes it when it leaves the page. `onCreated` gets the scene first, the place to set an environment or tone mapping.
- `jaspr/dom.dart` and the engine both export an `Animation`. Hide one if you name it.
- `jaspr build --experimental-wasm` does not compile yet. Jaspr's wasm build fails on conditional imports in packages the engine depends on, so build to JavaScript.

## Example

[`example/`](https://github.com/bdero/flutter_scene/tree/master/packages/jaspr_scene/example) is a static Jaspr site with a lit scene, an orbit camera, HTML buttons that pick a sphere, and a label anchored to it.

The asset builder, the server and browser split, and `SceneAnchor` come from [Kilian Schulte](https://github.com/schultek)'s work on Jaspr. See [THIRD_PARTY_NOTICES.md](https://github.com/bdero/flutter_scene/blob/master/packages/jaspr_scene/THIRD_PARTY_NOTICES.md).

The engine's API is documented with [`scene3d`](https://pub.dev/documentation/scene3d/latest/) and at [fscene.dev](https://fscene.dev). The scene components share their logic with the Flutter widgets of [`flutter_scene`](https://pub.dev/packages/flutter_scene), through `package:scene3d/declarative.dart`.
