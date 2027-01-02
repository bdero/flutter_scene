import 'dart:io';
import 'dart:math' as math;

import 'package:scene3d/scene.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

/// Opens a window and circles a lit sphere in it, with no Flutter.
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
  final camera = PerspectiveCamera(
    position: Vector3(2.6, 2.2, 4.0),
    target: Vector3(0, 0.9, 0),
  );
  var angle = 0.0;
  var events = 0;
  window.onEvent = (event) {
    events++;
    if (event is WindowKey && event.down && event.keyCode == 0x1B) {
      window.close();
    }
  };

  final clock = Stopwatch()..start();
  late final NativeSceneView view;
  view = NativeSceneView(
    window: window,
    scene: scene,
    camera: camera,
    background: Vector4(1, 1, 1, 1),
    onFrame: (delta) {
      angle += delta * 0.6;
      camera.position = Vector3(
        4.8 * math.sin(angle),
        2.2,
        4.8 * math.cos(angle),
      );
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
