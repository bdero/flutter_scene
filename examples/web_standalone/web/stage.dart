import 'package:scene_3d/browser.dart';
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// The viewer page with no model to load: a lit mesh under the studio
/// environment on a ground that catches its shadow. What the viewer costs
/// beyond this page is the cost of loading a model.
Future<void> main() async {
  final root = web.document.documentElement!;
  try {
    installBrowserHost();
    final canvas =
        web.document.querySelector('#scene')! as web.HTMLCanvasElement;
    await Scene.preload(effects: false, shaderVariants: false);
    final scene = Scene()..environment = EnvironmentMap.studio();
    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(castsShadow: true, shadowMaxDistance: 12.0),
          Vector3(-0.5, -1.0, -0.4),
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 12.0, depth: 12.0),
          ShadowCatcherMaterial(shadowIntensity: 0.6),
        ),
      ),
    );
    scene.add(
      Node(
        mesh: Mesh(
          SphereGeometry(radius: 0.7),
          PhysicallyBasedMaterial()
            ..baseColorFactor = Vector4(0.1, 0.5, 0.9, 1.0)
            ..roughnessFactor = 0.35,
        ),
      )..localTransform = Matrix4.translation(Vector3(0, 0.9, 0)),
    );
    late final BrowserSceneView view;
    view = BrowserSceneView(
      canvas: canvas,
      scene: scene,
      camera: PerspectiveCamera(
        position: Vector3(2.6, 2.2, 4.0),
        target: Vector3(0, 0.9, 0),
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
