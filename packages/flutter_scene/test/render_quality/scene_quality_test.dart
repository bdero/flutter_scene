// How a scene and its view feed the adaptive controller.

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/render_quality.dart';

import '../dev/dev_test_support.dart';

const int window = AdaptiveQualityController.windowFrames;

void main() {
  useIdleGpuBackend();

  late Scene scene;
  // The time frames are measured with.
  var micros = 0;

  setUp(() {
    micros = 0;
    scene = Scene();
    addTearDown(scene.dispose);
    scene.debugFrameMicros = () => micros;
    scene.renderQuality
      ..tier = RenderQualityTier.high
      ..adaptive = true;
  });

  void render(int count, {int milliseconds = 20}) {
    for (var i = 0; i < count; i++) {
      micros += milliseconds * 1000;
      scene.debugFrameRendered();
    }
  }

  test('rendered frames move the tier and scale the scene reports', () {
    render(window + 1);
    expect(scene.adaptiveRenderScale, lessThan(1.0));
    expect(scene.adaptiveRenderScale, scene.renderQuality.renderScale);
    render(window * 2, milliseconds: 60);
    expect(scene.effectiveRenderQualityTier, RenderQualityTier.medium);
    expect(scene.renderQuality.effectiveTier, RenderQualityTier.medium);
  });

  test('nothing is measured during a warm-up', () {
    // The idle backend never loads, so this warm-up never ends.
    scene.warmUp([RenderView(camera: PerspectiveCamera())]).ignore();
    render(window * 5, milliseconds: 100);
    expect(scene.adaptiveRenderScale, 1.0);
  });

  test('a frame skipped for loading discards the window', () {
    render(window);
    final canvas = ui.Canvas(ui.PictureRecorder());
    scene.render(
      PerspectiveCamera(),
      canvas,
      viewport: const Rect.fromLTWH(0, 0, 10, 10),
    );
    render(window);
    expect(scene.adaptiveRenderScale, 1.0);
    render(1);
    expect(scene.adaptiveRenderScale, lessThan(1.0));
  });

  test('nothing is measured while the dev clock holds the scene', () {
    render(window);
    scene.devClock.paused = true;
    render(window * 3, milliseconds: 100);
    scene.devClock.queueSteps(1, 0.1);
    render(1, milliseconds: 100);
    scene.devClock.cancelSteps();
    expect(scene.adaptiveRenderScale, 1.0);
    scene.devClock.paused = false;
    render(window);
    expect(scene.adaptiveRenderScale, 1.0, reason: 'a whole window first');
    render(1);
    expect(scene.adaptiveRenderScale, lessThan(1.0));
  });

  test('the pixel ratio cap bounds the device ratio, not an explicit one', () {
    double resolve({double? explicit}) => SceneView.resolvePixelRatio(
      scene,
      explicit: explicit,
      devicePixelRatio: 3,
    );
    expect(resolve(), 3);
    final uncapped = scene.defaultPixelRatio;
    scene.renderQuality.maxPixelRatio = 0.5;
    expect(uncapped, greaterThan(0.5));
    expect(scene.defaultPixelRatio, 0.5);
    expect(resolve(), 0.5);
    expect(resolve(explicit: 2), 2);
  });

  // Lays the view out without painting it, since nothing can render.
  Widget host(Widget child) => Directionality(
    textDirection: TextDirection.ltr,
    child: Offstage(child: child),
  );

  testWidgets('maxFrameRate reaches the controller', (tester) async {
    final quality = scene.renderQuality;
    await tester.pumpWidget(host(SceneView(scene, maxFrameRate: 30)));
    expect(quality.frameRateCap, 30);
    render(window * 5, milliseconds: 33);
    expect(scene.adaptiveRenderScale, 1.0);

    await tester.pumpWidget(host(SceneView(scene)));
    expect(quality.frameRateCap, isNull);
    await tester.pumpWidget(host(SceneView(scene, maxFrameRate: 24)));
    expect(quality.frameRateCap, 24);
    await tester.pumpWidget(
      host(SceneView(scene, maxFrameRate: 24, autoTick: false)),
    );
    expect(quality.frameRateCap, isNull, reason: 'the app sets the pace');
    await tester.pumpWidget(host(SceneView(scene, maxFrameRate: 24)));
    await tester.pumpWidget(const SizedBox.shrink());
    expect(quality.frameRateCap, isNull);
  });

  testWidgets('time asleep on demand is not a slow frame', (tester) async {
    final controller = SceneViewController();
    await tester.pumpWidget(
      host(
        SceneView(
          scene,
          renderMode: SceneRenderMode.onDemand,
          settleFrames: 2,
          controller: controller,
          onTick: (_, _) => scene.debugFrameRendered(),
        ),
      ),
    );
    Future<void> frame(int milliseconds) async {
      micros += milliseconds * 1000;
      await tester.pump(Duration(milliseconds: milliseconds));
    }

    for (var i = 0; i < 6; i++) {
      await frame(16);
    }
    for (var wake = 0; wake < window * 3; wake++) {
      expect(tester.binding.hasScheduledFrame, isFalse);
      micros += 300 * 1000;
      controller.requestFrame();
      await frame(16);
      await frame(16);
    }
    expect(scene.adaptiveRenderScale, 1.0);
    expect(
      scene.renderQuality.lastDecision.reason,
      RenderQualityDecisionReason.none,
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
