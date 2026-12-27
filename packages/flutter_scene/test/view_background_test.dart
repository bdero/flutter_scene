// Covers a view's clear color and its skybox switch reaching the scene color
// before post-processing.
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

Future<Uint8List> _renderViewToPixels(RenderView view, {Skybox? skybox}) async {
  final scene = Scene()
    ..antiAliasingMode = AntiAliasingMode.none
    ..skybox = skybox;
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

  test('a view clears transparent and draws the skybox by default', () {
    final view = RenderView(camera: _camera());
    expect(view.clearColor, isNull);
    expect(view.includeSkybox, isTrue);
  });

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('a view clear color fills the scene color before resolve', () async {
    final pixels = await _renderViewToPixels(
      RenderView(camera: _camera(), clearColor: Vector4(1, 0, 0, 1)),
    );
    final i = (_size ~/ 2 * _size + _size ~/ 2) * 4;
    expect(pixels[i], greaterThan(180));
    expect(pixels[i + 1], lessThan(80));
    expect(pixels[i + 2], lessThan(80));
    expect(pixels[i + 3], 255);
  }, skip: noGpu);

  test('a clear color keeps its coverage', () async {
    final pixels = await _renderViewToPixels(
      RenderView(camera: _camera(), clearColor: Vector4(0.5, 0, 0, 0.5)),
    );
    final i = (_size ~/ 2 * _size + _size ~/ 2) * 4;
    expect(pixels[i + 3], inInclusiveRange(118, 138));
    // Premultiplied, so red never exceeds the coverage.
    expect(pixels[i], inInclusiveRange(60, 138));
    expect(pixels[i + 1], lessThan(40));
  }, skip: noGpu);

  test('includeSkybox false leaves the sky out of one view', () async {
    Skybox sky() => Skybox(GradientSkySource());
    final i = (_size ~/ 2 * _size + _size ~/ 2) * 4;

    final withSky = await _renderViewToPixels(
      RenderView(camera: _camera()),
      skybox: sky(),
    );
    expect(withSky[i + 3], 255);

    final withoutSky = await _renderViewToPixels(
      RenderView(camera: _camera(), includeSkybox: false),
      skybox: sky(),
    );
    expect(withoutSky[i + 3], 0);

    // The skybox covers a clear color unless the view leaves it out.
    final covered = await _renderViewToPixels(
      RenderView(camera: _camera(), clearColor: Vector4(1, 0, 0, 1)),
      skybox: sky(),
    );
    expect(covered[i + 2], greaterThan(covered[i]));
  }, skip: noGpu);
}
