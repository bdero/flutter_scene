// `Scene.separateAdditiveLayer` keeps additive light from being capped by an
// overlapping translucent surface's alpha. Needs Flutter GPU/impeller.
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

UnskinnedGeometry _quad() {
  final positions = <double>[
    -1, -1, 0, 1, -1, 0, 1, 1, 0, //
    -1, 1, 0, //
  ];
  return MeshGeometry.fromArrays(
    positions: Float32List.fromList(positions),
    indices: const [0, 1, 2, 0, 2, 3],
  );
}

Scene _scene({
  required bool separate,
  AntiAliasingMode antiAliasingMode = AntiAliasingMode.none,
  bool withOccluder = false,
}) {
  final scene = Scene()
    ..separateAdditiveLayer = separate
    ..antiAliasingMode = antiAliasingMode
    ..toneMapping = ToneMappingMode.linear;
  // Translucent red smoke at 50% coverage.
  scene.add(
    Node(
      mesh: Mesh(
        _quad(),
        UnlitMaterial()
          ..baseColorFactor = Vector4(1.0, 0.0, 0.0, 0.5)
          ..alphaMode = AlphaMode.blend
          ..doubleSided = true,
      ),
    )..position = Vector3(0, 0, 0),
  );
  // Pure additive green light in front of the smoke.
  scene.add(
    Node(
      mesh: Mesh(
        _quad(),
        UnlitMaterial()
          ..baseColorFactor = Vector4(0.0, 1.0, 0.0, 1.0)
          ..alphaMode = AlphaMode.blend
          ..doubleSided = true
          ..blending = MaterialBlending.additive,
      ),
    )..position = Vector3(0, 0, 0.2),
  );
  if (withOccluder) {
    // Opaque blue quad in front of both, so the additive pass must honor the
    // scene's depth attachment.
    scene.add(
      Node(
        mesh: Mesh(
          _quad(),
          UnlitMaterial()
            ..baseColorFactor = Vector4(0.0, 0.0, 1.0, 1.0)
            ..doubleSided = true,
        ),
      )..position = Vector3(0, 0, 0.4),
    );
  }
  return scene;
}

Future<List<int>> _centerPixel(Scene scene) async {
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(
      position: Vector3(0, 0, 3),
      target: Vector3.zero(),
      fovNear: 0.1,
      fovFar: 50,
    ),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  final image = await recorder.endRecording().toImage(_size, _size);
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  final offset = ((_size ~/ 2) * _size + _size ~/ 2) * 4;
  return [for (var i = 0; i < 4; i++) bytes.getUint8(offset + i)];
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('separates additive light from translucent surface coverage', () async {
    final folded = await _centerPixel(_scene(separate: false));
    final separate = await _centerPixel(_scene(separate: true));
    // The smoke's red surface survives in both paths.
    expect(separate[0], greaterThan(40));
    // With separation, the additive green light is not capped by the smoke's
    // 50% alpha, so it is much brighter than the folded path.
    // ignore: avoid_print
    print('folded=$folded separate=$separate');
    expect(separate[1], greaterThan(folded[1] + 40));
  }, skip: noGpu);

  test('separate additive layer honors opaque depth', () async {
    final pixel = await _centerPixel(
      _scene(separate: true, withOccluder: true),
    );
    expect(pixel[2], greaterThan(150));
    expect(pixel[1], lessThan(40));
  }, skip: noGpu);

  test('separate additive layer resolves with MSAA', () async {
    final scene = _scene(
      separate: true,
      antiAliasingMode: AntiAliasingMode.msaa,
    );
    final pixel = await _centerPixel(scene);
    expect(pixel[0], greaterThan(40));
    expect(pixel[1], greaterThan(180));
  }, skip: noGpu);

  test('separate additive layer feeds bloom and auto exposure', () async {
    final scene = _scene(separate: true);
    scene.postProcess.bloom
      ..enabled = true
      ..threshold = 0.5
      ..intensity = 1.0;
    scene.autoExposure.enabled = true;
    final pixel = await _centerPixel(scene);
    expect(pixel[3], greaterThan(50));
    expect(pixel[1], greaterThan(20));
  }, skip: noGpu);
}
