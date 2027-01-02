// Covers translucent strokes blending in a world layer, once over themselves
// and normally over the draws before them.
//
//   flutter test --enable-impeller --enable-flutter-gpu \
//     test/canvas/canvas_world_overdraw_gpu_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('vm')
library;

import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

const _size = 128;
const _halfBlack = Rgba(0, 0, 0, 0.5);

// Draws [onDraw] in a world layer facing the camera and returns a reader of
// the red channel at a point in the list's units, 100 across the view.
Future<int Function(double x, double y)> _render(
  void Function(DrawList2D list) onDraw,
) async {
  await Scene.preload(canvas: true);
  final scene = Scene()
    ..environment = EnvironmentMap.empty()
    ..toneMapping = ToneMappingMode.linear
    ..add(
      Node()
        ..addComponent(CanvasLayer(space: CanvasSpace.world))
        ..add(Node2D()..addComponent(DrawList2DComponent(onDraw: onDraw))),
    );
  final camera = PerspectiveCamera(
    fovRadiansY: math.pi / 2,
    position: Vector3(0, 0, 0.5),
    target: Vector3.zero(),
  );
  late ui.Image image;
  for (var frame = 0; frame < 3; frame++) {
    final recorder = ui.PictureRecorder();
    scene.render(
      camera,
      ui.Canvas(recorder),
      viewport: ui.Offset.zero & const ui.Size(_size + 0.0, _size + 0.0),
      pixelRatio: 1,
    );
    // The tester rasterizes a picture at once but posts GPU work, so wait.
    final submitted = rendererSubmissions.latestSubmission;
    final watch = Stopwatch()..start();
    while (rendererSubmissions.completedThrough < submitted) {
      if (watch.elapsed > const Duration(seconds: 10)) {
        fail('GPU work submitted 10 seconds ago has not completed.');
      }
      await Future<void>.delayed(const Duration(milliseconds: 1));
    }
    image = await recorder.endRecording().toImage(_size, _size);
  }
  final bytes = (await image.toByteData())!;
  return (x, y) {
    final px = ((x / 100 + 0.5) * _size).floor();
    final py = ((y / 100 + 0.5) * _size).floor();
    return bytes.getUint8((py * _size + px) * 4);
  };
}

void _white(DrawList2D list) =>
    list.drawRect(const Rect2D.fromLTRB(-60, -60, 60, 60), const Rgba(1, 1, 1));

CanvasPath _bar(double y) => CanvasPath()
  ..moveTo(-40, y)
  ..lineTo(0, y)
  ..lineTo(40, y);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!gpuAvailable()) {
    test('world layer overdraw requires a GPU context', () {
      markTestSkipped('No Impeller GPU context');
    });
    return;
  }

  test('strokes blend where they cross each other', () async {
    final red = await _render((list) {
      _white(list);
      list.drawCanvasPath(_bar(0), _halfBlack, strokeWidth: 20);
      final down = CanvasPath()
        ..moveTo(0, -40)
        ..lineTo(0, 0)
        ..lineTo(0, 40);
      list.drawCanvasPath(down, _halfBlack, strokeWidth: 20);
    });
    expect(red(30, 30), greaterThan(250));
    expect(red(30, 0), closeTo(128, 4));
    expect(red(0, 30), closeTo(128, 4));
    expect(red(0, 0), closeTo(64, 4));
  });

  test('a stroke blends once where it crosses itself', () async {
    final red = await _render((list) {
      _white(list);
      final loop = CanvasPath()
        ..moveTo(-40, 0)
        ..lineTo(30, 0)
        ..lineTo(30, 30)
        ..lineTo(0, 30)
        ..lineTo(0, -40);
      list.drawCanvasPath(loop, _halfBlack, strokeWidth: 16);
    });
    expect(red(-20, 0), closeTo(128, 4));
    expect(red(0, 0), closeTo(128, 4));
  });

  test('more strokes than the stencil counts still blend', () async {
    final red = await _render((list) {
      _white(list);
      final bar = _bar(0);
      for (var i = 0; i < 255; i++) {
        list.drawCanvasPath(bar, const Rgba(1, 1, 1, 0.5), strokeWidth: 20);
      }
      list
        ..drawCanvasPath(bar, _halfBlack, strokeWidth: 20)
        ..drawCanvasPath(bar, _halfBlack, strokeWidth: 20);
    });
    expect(red(20, 0), closeTo(64, 4));
  });
}
