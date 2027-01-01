/// Small scenes every backend renders the same way, so their frames can be
/// compared.
library;

import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'orrery.dart';
import 'stress_scenes.dart';

/// The size every parity frame is rendered at.
const int parityWidth = 640;
const int parityHeight = 360;

/// One scene, the camera it is seen through and how it is anti-aliased.
final class ParityScene {
  ParityScene(
    this.name,
    this.scene,
    this.camera, {
    this.antiAliasingMode = AntiAliasingMode.none,
  });

  final String name;
  final Scene scene;
  final Camera camera;
  final AntiAliasingMode antiAliasingMode;
}

/// Builds every parity scene. Call it once `Scene.preload` has completed.
List<ParityScene> buildParityScenes() {
  final resources = BenchResources();
  ParityScene field(String name) {
    final scenario = scenarioNamed(name, resources)..build();
    return ParityScene(name, Scene()..add(scenario.mount), scenario.camera);
  }

  final turned = Orrery()..animate(2.5);
  final still = Orrery();
  return [
    _stage('stage', AntiAliasingMode.none),
    _stage('stage_msaa', AntiAliasingMode.msaa),
    ParityScene('orrery', still.scene, still.camera),
    ParityScene('orrery_turned', turned.scene, turned.camera),
    field('static_10k'),
    field('instanced_50k'),
    field('lit_shadow_4k'),
  ];
}

// A lit sphere over a ground that catches its shadow, under the studio
// environment.
ParityScene _stage(String name, AntiAliasingMode antiAliasingMode) {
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
  return ParityScene(
    name,
    scene,
    PerspectiveCamera(
      position: Vector3(2.6, 2.2, 4.0),
      target: Vector3(0, 0.9, 0),
    ),
    antiAliasingMode: antiAliasingMode,
  );
}

/// Renders the first frame of every parity scene and hands each to [write]
/// as premultiplied RGBA8, top row first.
Future<void> captureParityScenes(
  Future<void> Function(String name, CapturedFrame frame) write,
) async {
  for (final parity in buildParityScenes()) {
    final capture = SceneCapture(
      parity.scene,
      view: RenderView(
        camera: parity.camera,
        antiAliasingMode: parity.antiAliasingMode,
      ),
      width: parityWidth,
      height: parityHeight,
    );
    await capture.prepare();
    await write(parity.name, await capture.next());
    capture.dispose();
  }
}
