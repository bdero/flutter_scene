import 'dart:js_interop';
import 'dart:math' as math;

import 'package:scene_world_3d/browser.dart';
import 'package:scene_world_3d/scene.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

// The backend is a compile-time choice, so the one left out is not shipped.
const bool _webGpu = bool.fromEnvironment('flutter_scene.webgpu');

/// A lit scene, two `.fmat` materials and an animated model, drawn on a
/// canvas element with no Flutter on the page.
Future<void> main() async {
  final status = web.document.querySelector('#status')! as web.HTMLElement;
  try {
    await _run(status);
  } catch (error, stack) {
    status.textContent = 'failed: $error\n$stack';
    web.document.documentElement!.setAttribute('data-scene', 'failed');
    rethrow;
  }
}

Future<void> _run(web.HTMLElement status) async {
  installBrowserHost();
  final canvas = web.document.querySelector('#scene')! as web.HTMLCanvasElement;

  // Before the first scene, since WebGPU acquires its device here.
  await Scene.preload();
  final scene = Scene();

  scene.add(
    Node()..addComponent(
      DirectionalLightComponent.aimed(
        DirectionalLight(castsShadow: true, shadowMaxDistance: 20.0),
        Vector3(-0.4, -1.0, -0.35),
      ),
    ),
  );

  // The ground wears the lit .fmat material.
  final checker = await loadFmatMaterial('assets/checker.fmat');
  scene.add(Node(mesh: Mesh(PlaneGeometry(width: 8.0, depth: 8.0), checker)));

  // A row of spheres across the metallic and roughness range.
  for (var i = 0; i < 5; i++) {
    final material = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(0.95, 0.64, 0.54, 1.0)
      ..metallicFactor = i.isEven ? 1.0 : 0.0
      ..roughnessFactor = 0.1 + 0.2 * i
      ..vertexColorWeight = 0.0;
    scene.add(
      Node(mesh: Mesh(SphereGeometry(radius: 0.35), material))
        ..localTransform = Matrix4.translation(
          Vector3(-1.8 + 0.9 * i, 0.35, -1.4),
        ),
    );
  }

  // A spinning cuboid in the unlit toon .fmat material.
  final toon = await loadFmatMaterial('assets/toon.fmat');
  toon.parameters
    ..setVec4('base_color', Vector4(0.95, 0.55, 0.2, 1.0))
    ..setVec4('rim_color', Vector4(1.0, 0.95, 0.8, 1.0));
  final cuboid = Node(mesh: Mesh(CuboidGeometry(Vector3.all(0.7)), toon));
  scene.add(cuboid);

  // A skinned, animated model built from a .glb by the asset build.
  final dash = await loadScene('assets_src/dash.glb');
  final walk = dash.findAnimationByName('Walk');
  if (walk != null) {
    dash.createAnimationClip(walk)
      ..loop = true
      ..play();
  }
  scene.add(
    dash
      ..localTransform =
          Matrix4.translation(Vector3(1.3, 0, 0.5)) *
          Matrix4.diagonal3Values(0.45, 0.45, 0.45),
  );

  final camera = PerspectiveCamera(
    position: Vector3(3.2, 2.4, 4.2),
    target: Vector3(0, 0.6, 0),
  );

  var yaw = 0.9;
  var pitch = 0.42;
  var distance = 5.6;
  var dragging = false;
  canvas.addEventListener(
    'pointerdown',
    ((web.PointerEvent event) {
      dragging = true;
      canvas.setPointerCapture(event.pointerId);
    }).toJS,
  );
  canvas.addEventListener(
    'pointerup',
    ((web.PointerEvent event) => dragging = false).toJS,
  );
  canvas.addEventListener(
    'pointermove',
    ((web.PointerEvent event) {
      if (!dragging) return;
      yaw -= event.movementX * 0.008;
      pitch = (pitch + event.movementY * 0.008).clamp(0.05, 1.45);
    }).toJS,
  );
  canvas.addEventListener(
    'wheel',
    ((web.WheelEvent event) {
      distance = (distance * math.exp(event.deltaY * 0.001)).clamp(2.0, 14.0);
    }).toJS,
  );

  var elapsed = 0.0;
  late final BrowserSceneView view;
  view = BrowserSceneView(
    canvas: canvas,
    scene: scene,
    camera: camera,
    onFrame: (delta) {
      elapsed += delta;
      if (!dragging) yaw += delta * 0.15;
      camera.position = Vector3(
        distance * math.cos(pitch) * math.sin(yaw),
        distance * math.sin(pitch) + 0.6,
        distance * math.cos(pitch) * math.cos(yaw),
      );
      checker.parameters.setFloat('time', elapsed);
      cuboid.localTransform =
          Matrix4.translation(Vector3(-1.2, 0.75, 0.6)) *
          Matrix4.rotationY(elapsed * 0.9) *
          Matrix4.rotationX(0.5);
      if (view.frameCount == 2) {
        // A page test waits for this before it reads the canvas.
        web.document.documentElement!.setAttribute('data-scene', 'ready');
      }
    },
  );
  view.start();

  status.textContent = _webGpu ? 'WebGPU' : 'WebGL2';
}
