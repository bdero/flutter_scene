// Covers per-view background color/image rendering and the skybox toggle
// reaching the HDR scene color before post-processing.
//
//   flutter test --enable-flutter-gpu test/view_background_test.dart
@TestOn('vm')
library;

import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 16;

PerspectiveCamera _camera() =>
    PerspectiveCamera(position: Vector3(0, 0, 5), target: Vector3.zero());

Future<Uint8List> _renderViewToPixels(RenderView view) async {
  final scene = Scene()..antiAliasingMode = AntiAliasingMode.none;
  final target = RenderTexture(
    width: _size,
    height: _size,
    update: RenderTextureUpdate.everyFrame,
  );
  view.target = target;
  scene.views.add(view);
  addTearDown(scene.dispose);

  final recorder = ui.PictureRecorder();
  scene.render(
    _camera(),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  final image = target.texture!.asImage();
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-flutter-gpu.';

  test(
    'RenderView background settings default to transparent and skybox on',
    () {
      final view = RenderView(camera: _camera());
      expect(view.background, isNull);
      expect(view.backgroundIsLinear, isFalse);
      expect(view.backgroundColor, isNull);
      expect(view.includeSkybox, isTrue);
    },
  );

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('a view background color fills the HDR scene before resolve', () async {
    final pixels = await _renderViewToPixels(
      RenderView(camera: _camera(), backgroundColor: Vector4(1, 0, 0, 1)),
    );
    final i = (_size ~/ 2 * _size + _size ~/ 2) * 4;
    expect(pixels[i], greaterThan(180));
    expect(pixels[i + 1], lessThan(80));
    expect(pixels[i + 2], lessThan(80));
    expect(pixels[i + 3], 255);
  }, skip: noGpu);

  test('a view background image draws over the background color', () async {
    final green = Texture2D.fromPixels(
      Uint8List.fromList([0, 255, 0, 255]),
      1,
      1,
      sampling: const TextureSampling(mipmaps: false),
    );
    final pixels = await _renderViewToPixels(
      RenderView(
        camera: _camera(),
        backgroundColor: Vector4(1, 0, 0, 1),
        background: green,
      ),
    );
    final i = (_size ~/ 2 * _size + _size ~/ 2) * 4;
    expect(pixels[i], lessThan(80));
    expect(pixels[i + 1], greaterThan(180));
    expect(pixels[i + 2], lessThan(80));
    expect(pixels[i + 3], 255);
  }, skip: noGpu);
}
