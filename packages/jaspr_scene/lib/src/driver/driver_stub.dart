import 'dart:typed_data';

import 'package:scene3d/scene.dart';

/// Stands in for the browser's view driver where nothing draws, which is
/// component tests on the VM. The server never loads this, since its
/// `SceneView` is another class.
final class SceneViewDriver {
  Camera Function(Duration elapsed)? cameraBuilder;
  void Function(double deltaSeconds)? onFrame;
  void Function()? onFrameShown;
  double? pixelRatio;
  SceneRenderMode renderMode = SceneRenderMode.continuous;
  int settleFrames = 1;
  double? maxFrameRate;
  ReducedMotionPolicy reducedMotionPolicy = ReducedMotionPolicy.respectPlatform;
  void Function(bool reducedMotion)? onReducedMotionChanged;
  bool cameraInput = true;
  void Function(bool takesInput)? onTakesInputChanged;

  void setPointerCallbacks({
    void Function(ScenePointerEvent event)? onClick,
    void Function(ScenePointerEvent event)? onPointerMove,
  }) {}

  Duration get elapsed => Duration.zero;
  int get frameCount => 0;
  bool get reducedMotion => false;
  Size2D get viewSize => const Size2D(1, 1);
  Camera get activeCamera => PerspectiveCamera();

  void start() {}
  void dispose() {}
  void requestFrame({int? settleFrames}) {}
}

void installHost(String assetBase) =>
    throw UnsupportedError('The engine only runs in the browser.');

SceneViewDriver createDriver(Object canvas, Scene scene) => SceneViewDriver();

void placeElement(
  Object element,
  double? left,
  double? top, {
  double opacity = 1,
}) {}

Future<Uint8List> fetchBytes(String url) =>
    throw UnsupportedError('Fetching a model needs a browser.');
