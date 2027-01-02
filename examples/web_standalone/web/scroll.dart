import 'package:scene3d/browser.dart';
import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// A page whose scene is played by scrolling it.
///
/// One timeline holds the camera's path, what the character does, and the
/// color of the room. The page's scroll position is its clock, so it runs
/// forward and back, and nothing is drawn while the page stands still.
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

  await Scene.preload(effects: false, shaderVariants: false);
  final scene = Scene()
    ..environment = EnvironmentMap.studio()
    ..environmentIntensity = 0.9;
  final dash = await loadScene('assets_src/dash.glb');
  final camera = Node(name: 'camera')..addComponent(CameraComponent());
  final sun = DirectionalLight(
    intensity: 3,
    castsShadow: true,
    shadowMaxDistance: 30,
  );
  final floor = PhysicallyBasedMaterial()
    ..roughnessFactor = 0.9
    ..vertexColorWeight = 0;
  scene
    ..add(dash)
    ..add(camera)
    ..add(
      Node(
        mesh: Mesh(
          CylinderGeometry(bottomRadius: 2.4, topRadius: 2.4, height: 0.3),
          floor,
        ),
      )..position = Vector3(0, -0.15, 0),
    )
    ..add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(sun, Vector3(-0.5, -1, -0.6)),
      ),
    );

  final director = SequenceDirectorComponent(
    sequences: [_story(dash, camera, floor, sun)],
    autoplay: 'story',
    clock: BrowserScrollClock(section: web.document.querySelector('#story')),
    clockSmoothing: 0.12,
  );
  scene.root.addComponent(director);
  final status = web.document.querySelector('#status');

  late final BrowserSceneView view;
  view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    // Draws only while the page scrolls or the playhead catches up with it.
    renderMode: SceneRenderMode.onDemand,
    onFrameShown: () {
      root.setAttribute('data-scene', 'ready');
      status?.textContent =
          '${director.time.toStringAsFixed(2)} of '
          '${director.current?.duration.toStringAsFixed(0)}, '
          'frame ${view.frameCount}';
    },
  );
  view.start();
}

/// Four pages of story, one to a second.
Sequence _story(
  Node dash,
  Node camera,
  PhysicallyBasedMaterial floor,
  DirectionalLight sun,
) {
  Animation clip(String name) => dash.findAnimationByName(name)!;
  final turned = Quaternion.axisAngle(Vector3(0, 1, 0), 1.2);
  return (SceneTimeline()
        ..travel(
          camera,
          CatmullRomPath([
            Vector3(3.4, 2.4, 7.6),
            Vector3(1.2, 2.2, 3.4),
            Vector3(-5.2, 1.5, 4.2),
            Vector3(-3.0, 4.6, 7.4),
          ]),
          // To the left of the character all the way, which leaves room
          // for the words.
          lookAlong: CatmullRomPath([
            Vector3(-1.2, 1.2, 0),
            Vector3(-0.7, 1.7, 0),
            Vector3(-0.8, 1.1, -0.95),
            Vector3(-1.2, 1.0, -0.5),
          ]),
          from: 0,
          to: 4,
          ease: TimelineEases.linear,
        )
        ..rotation(dash, {
          1.4: dash.rotation,
          2: turned * dash.rotation,
          3: turned * dash.rotation,
          3.6: dash.rotation,
        })
        ..clip(dash, clip('Idle'), from: 0, to: 1.8, fade: 0.3)
        ..clip(dash, clip('Run'), from: 1.5, to: 3.2, fade: 0.3)
        ..clip(dash, clip('Jump'), from: 2.9, to: 4, fade: 0.3, fit: true)
        ..color(
          {
            0: Vector4(0.90, 0.72, 0.42, 1),
            1.5: Vector4(0.90, 0.72, 0.42, 1),
            2.2: Vector4(0.16, 0.45, 0.62, 1),
            3.2: Vector4(0.16, 0.45, 0.62, 1),
            4: Vector4(0.82, 0.30, 0.32, 1),
          },
          get: () => floor.baseColorFactor,
          set: (value) => floor.baseColorFactor = value,
        )
        ..number(
          {0: 3, 1: 1.6, 2: 3.4, 4: 3},
          get: () => sun.intensity,
          set: (value) => sun.intensity = value,
        ))
      .build('story', duration: 4);
}
