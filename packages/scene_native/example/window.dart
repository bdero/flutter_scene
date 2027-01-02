import 'dart:io';

import 'package:scene3d/scene.dart';
import 'package:scene_input/scene_input.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

/// Opens a window on a lit sphere, with no Flutter, and lets you look around
/// it. Drag to orbit, drag with the right button to pan, scroll to move in
/// and out, use the arrow keys to turn and plus and minus to zoom, and press
/// Escape to close.
///
/// Build the engine's assets first, from this package's directory, naming
/// the platform it runs on (`macos` or `windows`):
///
///     dart run scene3d:build --target macos --output build/scene_assets
///     dart run example/window.dart
///
/// Pass a frame count to close the window after that many frames and print
/// how it went.
Future<void> main(List<String> arguments) async {
  final frames = arguments.isEmpty ? null : int.parse(arguments.first);
  installNativeHost(assets: 'build/scene_assets');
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

  final window = await SceneWindow.open(
    title: 'Scene',
    width: 1280,
    height: 720,
  );
  // The engine's own orbit camera, fed from the player's actions. It turns
  // by itself after a few idle seconds.
  final lens = CameraComponent();
  final orbit = OrbitCameraController(
    target: Vector3(0, 0.9, 0),
    distance: 5.0,
    azimuth: 0.58,
    polar: 0.26,
    minDistance: 1.8,
    maxDistance: 30.0,
    keyboardEnabled: true,
    autoRotate: true,
  );
  scene.add(
    Node()
      ..addComponent(lens)
      ..addComponent(orbit)
      ..addComponent(
        OrbitCameraInputDriver(
          orbit: DefaultActions.orbit,
          zoom: DefaultActions.zoom,
          pan: DefaultActions.pan,
        ),
      ),
  );
  scene.attachInput();
  InputSystem.instance.defaultPlayer.contexts.push(DefaultActions.orbitCamera);

  var events = 0;
  window.onEvent = (event) {
    events++;
    // The arrow keys and plus and minus go to the controller as they are.
    if (event case WindowKey(:final key?, :final down, :final repeat)) {
      if (key == Keys.escape && down) {
        window.close();
      } else {
        orbit.handleKey(key.usage, down: down, repeat: repeat);
      }
    }
  };

  final clock = Stopwatch()..start();
  late final NativeSceneView view;
  view = NativeSceneView(
    window: window,
    scene: scene,
    camera: lens.toCamera(),
    background: Vector4(1, 1, 1, 1),
    onFrame: (delta) {
      if (frames != null && view.frameCount >= frames) window.close();
    },
  )..start();
  await view.done;

  final seconds = clock.elapsedMicroseconds / 1e6;
  stdout.writeln(
    'Showed ${view.frameCount} frames in ${seconds.toStringAsFixed(2)} s '
    '(${(view.frameCount / seconds).toStringAsFixed(1)} a second) at '
    '${window.width} x ${window.height}, with $events events.',
  );
  exit(0);
}
