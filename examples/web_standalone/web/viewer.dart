import 'package:scene_3d/browser.dart';
import 'package:scene_3d/gpu.dart' as gpu;
import 'package:scene_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// A model viewer in its simplest form: one lit model under the studio
/// environment, standing on a ground that catches its shadow, with no post
/// effects. The download budget is measured on this page.
Future<void> main() async {
  final root = web.document.documentElement!;
  try {
    await _run(root);
  } catch (error, stack) {
    web.document.querySelector('#status')?.textContent =
        'failed: $error\n$stack';
    root.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

Future<void> _run(web.Element root) async {
  installBrowserHost();
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;

  // Before the first scene, since WebGPU acquires its device here. The page
  // fetches the shaders it draws with and leaves the rest for first use.
  await Scene.preload(effects: false, shaderVariants: false);
  // Which backend drew matters to a build that picks one when it starts.
  web.document.querySelector('#status')?.textContent = gpu.gpuBackendName;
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
  final model = await loadScene('assets_src/flutter_logo_baked.glb');
  scene.add(model..localTransform = Matrix4.translation(Vector3(0, 1.0, 0)));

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
}
