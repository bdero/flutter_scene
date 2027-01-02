# scene_3d

The Flutter-free 3D world of the Scene engine. It holds the scene graph, the PBR renderer, materials and the `.fmat` format, animation, physics and audio contracts, the importers, and the build that compiles the engine's shaders.

Most apps depend on [`flutter_scene`](https://pub.dev/packages/flutter_scene), which exports all of it. This package is for running the engine with no Flutter.

## On a plain web page

```dart
import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

Future<void> main() async {
  installBrowserHost();
  // Before the first scene, since WebGPU acquires its device here.
  await Scene.preload();
  final scene = Scene()
    ..add(
      Node(
        mesh: Mesh(CuboidGeometry(Vector3.all(1)), PhysicallyBasedMaterial()),
      ),
    );
  BrowserSceneView(
    canvas: web.document.querySelector('#scene')! as web.HTMLCanvasElement,
    scene: scene,
    camera: PerspectiveCamera(position: Vector3(2, 2, 4)),
  ).start();
}
```

`dart run scene_3d:build --output web` compiles the engine's shaders, plus the scenes and `.fmat` materials under `assets/`, and copies them beside the page. Compile the page with `dart compile js`, adding `-Dflutter_scene.webgpu=true` (and `--webgpu` on the build) for WebGPU, or `-Dflutter_scene.web_backend=auto` for a page that picks WebGPU or WebGL2 when it starts. `examples/web_standalone` is a complete page.

In a [Jaspr](https://jaspr.site) app, [`jaspr_scene`](https://pub.dev/packages/jaspr_scene) wraps this in a component.
