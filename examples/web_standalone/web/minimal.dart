import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// The least a page can draw with: one lit mesh under the default
/// environment, with nothing loaded from a file. The download budget
/// measures the engine's fixed cost on this page.
Future<void> main() async {
  final root = web.document.documentElement!;
  try {
    installBrowserHost();
    final canvas =
        web.document.querySelector('#scene')! as web.HTMLCanvasElement;
    await Scene.preload(
      physicalMaterials: false,
      effects: false,
      shaderVariants: false,
    );
    final scene = Scene();
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 1.0),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.1, 0.5, 0.9, 1.0)
            ..roughnessFactor = 0.35,
        ),
      ),
    );
    late final BrowserSceneView view;
    view = BrowserSceneView(
      canvas: canvas,
      scene: scene,
      camera: PerspectiveCamera(
        position: Vector3(0, 0.6, 3.2),
        target: Vector3.zero(),
      ),
      onFrame: (_) {
        // The first frame is on screen once the second begins.
        if (view.frameCount == 1) root.setAttribute('data-scene', 'ready');
      },
    );
    view.start();
  } catch (error, stack) {
    web.document.querySelector('#status')?.textContent =
        'failed: $error\n$stack';
    root.setAttribute('data-scene', 'failed');
    rethrow;
  }
}
