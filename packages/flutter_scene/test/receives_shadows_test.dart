// Covers Material.receivesShadows: a material that opts out draws with its
// no-shadow shader while the frame still renders shadows, so it looks as if
// the sun cast none, and one that opts in is darkened by them.

@TestOn('vm')
library;

import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';
import 'support/render_pixels.dart';

// A cube over a ground plane under a sun, both drawn with [receives].
Future<Uint8List> _render({
  required bool castsShadow,
  required bool receives,
}) async {
  await Scene.initializeStaticResources();
  PhysicallyBasedMaterial material(Vector4 color) => PhysicallyBasedMaterial()
    ..baseColorFactor = color
    ..metallicFactor = 0
    ..roughnessFactor = 0.9
    ..receivesShadows = receives;
  final scene = Scene()
    ..antiAliasingMode = AntiAliasingMode.none
    ..environmentIntensity = 0.1
    ..add(
      Node(
        mesh: Mesh(
          CuboidGeometry(Vector3(1, 1, 1)),
          material(Vector4(0.8, 0.3, 0.2, 1)),
        ),
      )..localTransform = Matrix4.translation(Vector3(0.3, 0.5, 0)),
    )
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 8, depth: 8),
          material(Vector4(0.6, 0.6, 0.6, 1)),
        ),
      ),
    )
    ..directionalLight = DirectionalLight(
      direction: Vector3(-0.5, -1, -0.3),
      castsShadow: castsShadow,
    );
  return renderPixels(
    scene,
    PerspectiveCamera(
      position: Vector3(0, 2.5, 4),
      target: Vector3(0, 0.3, 0),
      fovNear: 0.1,
      fovFar: 50,
    ),
  );
}

void main() {
  // Without a binding gpuAvailable() is false everywhere.
  TestWidgetsFlutterBinding.ensureInitialized();
  test(
    'a material that does not receive shadows draws as if none were cast',
    () async {
      final unshadowed = await _render(castsShadow: false, receives: true);
      final optedOut = await _render(castsShadow: true, receives: false);
      final shadowed = await _render(castsShadow: true, receives: true);

      // Opting out matches a sun that casts nothing.
      expect(changedFraction(optedOut, unshadowed), 0);
      // Receiving shows the shadow.
      expect(changedFraction(shadowed, unshadowed), greaterThan(0.01));
    },
    skip: gpuAvailable() ? false : 'needs a GPU',
  );
}
