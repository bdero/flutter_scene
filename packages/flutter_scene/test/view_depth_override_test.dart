// Covers the per-view reversedDepth and fitNearPlane overrides reaching the
// camera passes without changing the scene-wide defaults for other views.
//
//   flutter test --enable-flutter-gpu test/view_depth_override_test.dart
@TestOn('vm')
library;

import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

const int _size = 32;

Scene _scene() => Scene()
  ..add(
    Node(mesh: Mesh(CuboidGeometry(Vector3.all(1)), UnlitMaterial()))
      ..position = Vector3(0, 0, 0),
  );

PerspectiveCamera _camera() => PerspectiveCamera(
  position: Vector3(0, 0, -10),
  target: Vector3(0, 0, 0),
  fovNear: 0.1,
  fovFar: 100,
);

void _renderView(Scene scene, RenderView view) {
  final recorder = ui.PictureRecorder();
  scene.renderViews(
    [view],
    ui.Canvas(recorder),
    region: const ui.Rect.fromLTWH(0, 0, _size + 0.0, _size + 0.0),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
}

({bool reversed, bool floatDepth, double? near}) _renderAndCapture(
  Scene scene,
  RenderView view,
) {
  ({bool reversed, bool floatDepth, double? near})? captured;
  scene.debugOnDepthSettingsPlanned =
      ({
        required bool reversed,
        required bool floatDepth,
        required double? near,
      }) {
        captured = (reversed: reversed, floatDepth: floatDepth, near: near);
      };
  _renderView(scene, view);
  return captured!;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  setUpAll(() async {
    if (noGpu == null) await Scene.initializeStaticResources();
  });

  test('a view inherits the scene depth settings', () {
    final scene = _scene();
    final raster = _renderAndCapture(scene, RenderView(camera: _camera()));

    expect(raster.reversed, isTrue);
    expect(raster.near, greaterThan(0.1));
  }, skip: noGpu);

  test('a view can turn off reversed depth and the near fit', () {
    final scene = _scene();
    final raster = _renderAndCapture(
      scene,
      RenderView(camera: _camera(), reversedDepth: false, fitNearPlane: false),
    );

    expect(raster.reversed, isFalse);
    expect(raster.near, isNull);
    expect(
      raster.floatDepth,
      DepthRaster.depthStencilFormatFor(reversed: false) ==
          gpu.PixelFormat.d32FloatS8UInt,
    );
    // The scene defaults are unchanged for other views.
    expect(scene.reversedDepth, isTrue);
    expect(scene.fitNearPlane, isTrue);
  }, skip: noGpu);

  test('a view can opt in while the scene defaults are off', () {
    final scene = _scene()
      ..reversedDepth = false
      ..fitNearPlane = false;
    final raster = _renderAndCapture(
      scene,
      RenderView(camera: _camera(), reversedDepth: true, fitNearPlane: true),
    );

    expect(raster.reversed, isTrue);
    expect(raster.near, greaterThan(0.1));
  }, skip: noGpu);
}
