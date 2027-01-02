// Frame time of a lit scene at full resolution and at a render scale of 0.67
// and 0.5, each stretched by the display and brought up by the spatial
// upscaler. One frame is encode start to the last GPU completion, so the
// numbers show what a lower scale saves and what the upscale pass costs back.
// Run on a device, for example
// `flutter test integration_test/upscale_cost_test.dart -d <id>` (add
// `--flavor vulkan` on Android), or serve it for a browser with
// `flutter run -d web-server --target integration_test/upscale_cost_test.dart`.
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/frame_transients.dart'
    show rendererSubmissions;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:smoke_render/smoke_scenes.dart';

const _warmup = 30;
const _frames = 60;

// The render scale and the filter that brings it up to the display.
const _modes = [
  (1.0, UpscaleFilter.display),
  (0.67, UpscaleFilter.display),
  (0.67, UpscaleFilter.spatial),
  (0.5, UpscaleFilter.display),
  (0.5, UpscaleFilter.spatial),
];

void main() {
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('upscale cost', (tester) async {
    await tester.pumpWidget(const SizedBox.expand());
    await tester.pump();
    await tester.runAsync(() => Scene.preload(smaa: true));
    // Ambient occlusion over lit geometry, so the frame has fragment work a
    // lower scale can save.
    final source = kSmokeScenes.firstWhere(
      (s) => s.id == 'ambient_occlusion_gtao',
    );
    final report = <String, Object?>{};
    for (var round = 0; round < 3; round++) {
      for (final (scale, filter) in _modes) {
        final setup = source.setup();
        final scene = setup.scene..renderScale = scale;
        scene.renderQuality.upscaling = filter;
        final watch = Stopwatch()..start();
        var encodeStart = 0;
        var completed = -1;
        void onCompleted() {
          if (rendererSubmissions.framesInFlight == 0) {
            completed = watch.elapsedMicroseconds;
          }
        }

        final key = GlobalKey();
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            home: RepaintBoundary(
              key: key,
              child: SizedBox.expand(
                child: CustomPaint(
                  size: Size.infinite,
                  painter: _Painter(scene, setup.camera, () {
                    encodeStart = watch.elapsedMicroseconds;
                  }),
                ),
              ),
            ),
          ),
        );
        final boundary =
            key.currentContext!.findRenderObject() as RenderRepaintBoundary;
        rendererSubmissions.addCompletionListener(onCompleted);
        final ms = <double>[];
        for (var i = 0; i < _warmup + _frames; i++) {
          completed = -1;
          boundary.markNeedsPaint();
          await tester.pump(const Duration(milliseconds: 16));
          await _settleGpu(tester);
          if (i < _warmup || completed < 0) continue;
          ms.add((completed - encodeStart) / 1000.0);
        }
        rendererSubmissions.removeCompletionListener(onCompleted);
        final size = boundary.size;
        scene.dispose();
        ms.sort();
        final name = '${scale}_${filter.name}';
        final runs = (report[name] ??= <Object?>[]) as List<Object?>;
        runs.add(ms.isEmpty ? null : ms[ms.length ~/ 2]);
        // ignore: avoid_print
        print(
          'upscale run scale=$scale filter=${filter.name} round=$round '
          'median_ms=${ms.isEmpty ? 'none' : ms[ms.length ~/ 2]} '
          'frames=${ms.length} view=${size.width.round()}x'
          '${size.height.round()} '
          'dpr=${tester.view.devicePixelRatio}',
        );
      }
    }
    // ignore: avoid_print
    print('upscale cost: ${jsonEncode(report)}');
    binding.reportData = {
      'upscale_cost.json': base64Encode(utf8.encode(jsonEncode(report))),
    };
  });
}

class _Painter extends CustomPainter {
  _Painter(this.scene, this.camera, this.onPaint);
  final Scene scene;
  final Camera camera;
  final VoidCallback onPaint;

  @override
  void paint(Canvas canvas, Size size) {
    onPaint();
    scene.render(camera, canvas, viewport: Offset.zero & size);
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}

Future<void> _settleGpu(WidgetTester tester) => tester.runAsync(() async {
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (rendererSubmissions.framesInFlight > 0 &&
      DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 1));
  }
  await Future<void>.delayed(const Duration(milliseconds: 5));
});
