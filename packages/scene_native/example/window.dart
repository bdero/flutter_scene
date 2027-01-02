import 'dart:io';
import 'dart:math' as math;

import 'package:scene3d/scene.dart';
import 'package:scene_input/scene_input.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

/// Opens a window on a lit sphere, with no Flutter, and lets you look around
/// it. Drag to orbit, scroll to move in and out, use the arrow keys or WASD
/// to turn, and press Escape to close.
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
  scene.add(Node()..addComponent(_OrbitRig(camera, window)));
  scene.attachInput();
  InputSystem.instance.defaultPlayer.contexts
    ..push(DefaultActions.orbitCamera)
    ..push(_keys);
  var events = 0;
  window.onEvent = (_) => events++;

  final clock = Stopwatch()..start();
  late final NativeSceneView view;
  view = NativeSceneView(
    window: window,
    scene: scene,
    camera: camera,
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

const _turn = VectorAction('turn');
const _close = ButtonAction('close');

final _keys = ActionSet('window example', {
  _turn: {
    'arrows': const DpadBinding(
      up: Keys.arrowUp,
      down: Keys.arrowDown,
      left: Keys.arrowLeft,
      right: Keys.arrowRight,
    ),
    'letters': const DpadBinding(
      up: Keys.keyW,
      down: Keys.keyS,
      left: Keys.keyA,
      right: Keys.keyD,
    ),
  },
  _close: {'keyboard': const ButtonBinding(Keys.escape)},
});

// Turns the camera about the sphere from the player's actions. It drifts
// until the first input.
// TODO(native-camera-controllers): use the engine's orbit controller once it
// is in scene3d, where a host without Flutter can reach it.
final class _OrbitRig extends Component {
  _OrbitRig(this.camera, this.window);

  final PerspectiveCamera camera;
  final SceneWindow window;
  final Vector3 _target = Vector3(0, 0.9, 0);
  double _yaw = 0.58;
  double _pitch = 0.26;
  double _distance = 5.0;
  bool _steered = false;

  @override
  void update(double deltaSeconds) {
    final input = node.playerInput;
    if (input == null) return;
    if (input.button(_close).justPressed) {
      window.close();
      return;
    }
    final drag = input.delta(DefaultActions.orbit);
    final turn = input.vector(_turn);
    final zoom = input.delta(DefaultActions.zoom).y;
    if (drag.x != 0 || drag.y != 0 || turn.x != 0 || turn.y != 0 || zoom != 0) {
      _steered = true;
    }
    if (!_steered) _yaw += deltaSeconds * 0.6;
    _yaw += -drag.x * 0.005 + turn.x * deltaSeconds * 1.8;
    _pitch = (_pitch + -drag.y * 0.005 + turn.y * deltaSeconds * 1.2).clamp(
      -1.3,
      1.3,
    );
    _distance = (_distance * math.exp(-zoom / 600)).clamp(1.8, 30.0);
    camera.position =
        _target +
        Vector3(
              math.sin(_yaw) * math.cos(_pitch),
              math.sin(_pitch),
              math.cos(_yaw) * math.cos(_pitch),
            ) *
            _distance;
  }
}
