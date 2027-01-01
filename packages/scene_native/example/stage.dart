import 'dart:io';

import 'package:scene3d/scene.dart';
import 'package:scene_native/scene_native.dart';
import 'package:vector_math/vector_math.dart';

/// Renders a lit sphere on a shadow catching ground to a PNG, with no window
/// and no Flutter.
///
/// Build the engine's assets first, from this package's directory:
///
///     dart run scene3d:build --target macos --output build/scene_assets
///     dart run example/stage.dart
Future<void> main(List<String> arguments) async {
  final output = arguments.isEmpty ? 'build/stage.png' : arguments.first;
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

  final capture = SceneCapture(
    scene,
    view: RenderView(
      camera: PerspectiveCamera(
        position: Vector3(2.6, 2.2, 4.0),
        target: Vector3(0, 0.9, 0),
      ),
    ),
    width: 1280,
    height: 720,
  );
  await capture.prepare();
  final frame = await capture.next();
  capture.dispose();

  File(output)
    ..parent.createSync(recursive: true)
    ..writeAsBytesSync(encodePng(frame.width, frame.height, frame.rgba));
  stdout.writeln('Wrote $output (${frame.width} x ${frame.height}).');
  exit(0);
}
