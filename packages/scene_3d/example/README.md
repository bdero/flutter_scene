# scene_3d example

A lit cube on a plain web page, with no Flutter.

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

Run `dart run scene_3d:build --output web` to compile the engine's shaders beside the page, then `dart compile js`. A complete page is in [`examples/web_standalone`](https://github.com/bdero/flutter_scene/tree/master/examples/web_standalone).
