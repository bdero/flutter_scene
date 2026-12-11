import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';

/// Renders [scene] through [camera] at [width] by [height] and returns its
/// RGBA bytes.
///
/// Draws [frames] frames, for passes that build up over more than one.
Future<Uint8List> renderPixels(
  Scene scene,
  Camera camera, {
  int width = 96,
  int height = 64,
  int frames = 1,
}) async {
  // Never paced, so every render encodes its frame, with every shader loaded.
  scene.maxGpuFramesInFlight = 0;
  await scene.warmUp([RenderView(camera: camera)]);
  late ui.Image image;
  for (var i = 0; i < frames; i++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: ui.Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
      pixelRatio: 1.0,
    );
    image = await recorder.endRecording().toImage(width, height);
    if (i < frames - 1) image.dispose();
  }
  final bytes = (await image.toByteData(format: ui.ImageByteFormat.rawRgba))!;
  image.dispose();
  return bytes.buffer.asUint8List(bytes.offsetInBytes, bytes.lengthInBytes);
}

/// Mean absolute channel difference between two RGBA buffers.
double meanDifference(Uint8List a, Uint8List b) {
  var sum = 0;
  for (var i = 0; i < a.length; i++) {
    sum += (a[i] - b[i]).abs();
  }
  return sum / a.length;
}

/// The fraction of pixels whose red channel differs by more than [threshold].
double changedFraction(Uint8List a, Uint8List b, {int threshold = 24}) {
  var changed = 0;
  for (var i = 0; i < a.length; i += 4) {
    if ((a[i] - b[i]).abs() > threshold) changed++;
  }
  return changed / (a.length ~/ 4);
}
