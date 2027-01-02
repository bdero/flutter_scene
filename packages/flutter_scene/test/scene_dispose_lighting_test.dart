// A disposed Scene lets go of the lighting the engine kept from its last
// frame, and a scene still alive draws as before.
//
// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/material/engine_lighting.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const _size = ui.Size(64, 64);

Scene _litScene() {
  final scene = Scene()
    ..maxGpuFramesInFlight = 0
    ..antiAliasingMode = AntiAliasingMode.none;
  scene.add(
    Node(
      name: 'box',
      mesh: Mesh(
        CuboidGeometry(Vector3.all(1.0)),
        PhysicallyBasedMaterial()
          ..baseColorFactor = Vector4(0.8, 0.3, 0.2, 1.0)
          ..roughnessFactor = 0.4,
      ),
    ),
  );
  scene.add(
    Node(name: 'sun')..addComponent(
      DirectionalLightComponent.aimed(
        DirectionalLight(),
        Vector3(-0.4, -1.0, -0.6),
      ),
    ),
  );
  return scene;
}

Future<Uint8List> _render(Scene scene) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(position: Vector3(2.0, 2.0, 3.0), target: Vector3.zero()),
    ui.Canvas(recorder),
    viewport: ui.Offset.zero & _size,
    pixelRatio: 1.0,
  );
  final image = await recorder.endRecording().toImage(
    _size.width.toInt(),
    _size.height.toInt(),
  );
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List();
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // Frames are compared with each other, so the lighting must be final from
  // the first one.
  EnvironmentMap.synchronousRadiancePrefilter = true;
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  test('dispose lets go of the last frame lighting and render pass', () async {
    await Scene.initializeStaticResources();
    final scene = _litScene();
    await _render(scene);
    expect(
      EngineLightingUniforms.debugHoldsLighting,
      isTrue,
      reason: 'a lit draw keeps its lighting for the next one',
    );
    scene.dispose();
    expect(EngineLightingUniforms.debugHoldsLighting, isFalse);
  }, skip: noGpu);

  test(
    'a scene still alive draws the same after another is disposed',
    () async {
      await Scene.initializeStaticResources();
      final kept = _litScene();
      addTearDown(kept.dispose);
      await _render(kept);
      await _render(kept);
      final before = await _render(kept);

      final closed = _litScene();
      await _render(closed);
      closed.dispose();
      expect(EngineLightingUniforms.debugHoldsLighting, isFalse);

      final after = await _render(kept);
      expect(before.any((byte) => byte != 0), isTrue, reason: 'it drew');
      expect(after, before);
    },
    skip: noGpu,
  );
}
