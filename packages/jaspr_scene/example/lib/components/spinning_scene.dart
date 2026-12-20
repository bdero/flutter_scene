import 'dart:math' as math;

import 'package:jaspr/jaspr.dart';
import 'package:jaspr_scene/jaspr_scene.dart';
// Jaspr and the engine each have a Component.
import 'package:scene3d/scene.dart' hide Component;
import 'package:universal_web/web.dart' as web;
import 'package:vector_math/vector_math.dart';

/// A lit scene with an orbit camera. `@client` makes Jaspr hydrate it in the
/// browser, which is where [SceneView] builds and draws the scene.
@client
class SpinningScene extends StatefulComponent {
  const SpinningScene({super.key});

  @override
  State<SpinningScene> createState() => _SpinningSceneState();
}

class _SpinningSceneState extends State<SpinningScene> {
  var _yaw = 0.9;
  var _pitch = 0.42;
  var _dragging = false;

  SceneViewContent _create() {
    final scene = Scene();

    scene.add(
      Node()..addComponent(
        DirectionalLightComponent.aimed(
          DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
          Vector3(-0.4, -1.0, -0.35),
        ),
      ),
    );

    final ground = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(0.55, 0.57, 0.6, 1.0)
      ..roughnessFactor = 0.9;
    scene.add(Node(mesh: Mesh(PlaneGeometry(width: 8.0, depth: 8.0), ground)));

    // A row of spheres across the metallic and roughness range.
    for (var i = 0; i < 5; i++) {
      final material = PhysicallyBasedMaterial()
        ..baseColorFactor = Vector4(0.95, 0.64, 0.54, 1.0)
        ..metallicFactor = i.isEven ? 1.0 : 0.0
        ..roughnessFactor = 0.1 + 0.2 * i;
      scene.add(
        Node(mesh: Mesh(SphereGeometry(radius: 0.35), material))
          ..localTransform = Matrix4.translation(
            Vector3(-1.8 + 0.9 * i, 0.35, -1.0),
          ),
      );
    }

    final cuboid = Node(
      mesh: Mesh(
        CuboidGeometry(Vector3.all(0.8)),
        PhysicallyBasedMaterial()
          ..baseColorFactor = Vector4(0.2, 0.55, 0.95, 1.0)
          ..roughnessFactor = 0.35,
      ),
    );
    scene.add(cuboid);

    final camera = PerspectiveCamera(target: Vector3(0, 0.6, 0));
    var elapsed = 0.0;
    var frames = 0;
    return SceneViewContent(
      scene: scene,
      camera: camera,
      onFrame: (deltaSeconds) {
        elapsed += deltaSeconds;
        if (!_dragging) _yaw += deltaSeconds * 0.15;
        camera.position = Vector3(
          5.6 * math.cos(_pitch) * math.sin(_yaw),
          5.6 * math.sin(_pitch) + 0.6,
          5.6 * math.cos(_pitch) * math.cos(_yaw),
        );
        cuboid.localTransform =
            Matrix4.translation(Vector3(0, 0.9, 0.6)) *
            Matrix4.rotationY(elapsed * 0.9) *
            Matrix4.rotationX(0.5);
        if (++frames == 2) {
          // A page test waits for this before it reads the canvas.
          web.document.documentElement!.setAttribute('data-scene', 'ready');
        }
      },
    );
  }

  @override
  Component build(BuildContext context) {
    return SceneView(
      classes: 'scene',
      create: _create,
      onError: (error, stackTrace) {
        web.document.documentElement!.setAttribute('data-scene', 'failed');
        Error.throwWithStackTrace(error, stackTrace);
      },
      events: {
        'pointerdown': (event) => _dragging = true,
        'pointerup': (event) => _dragging = false,
        'pointerleave': (event) => _dragging = false,
        'pointermove': (event) {
          if (!_dragging) return;
          final move = event as web.PointerEvent;
          _yaw -= move.movementX * 0.008;
          _pitch = (_pitch + move.movementY * 0.008).clamp(0.05, 1.45);
        },
      },
    );
  }
}
