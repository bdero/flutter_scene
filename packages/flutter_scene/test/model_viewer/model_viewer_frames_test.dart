// Covers when a ModelViewer draws, on demand while the camera moves, while
// auto-rotating and while a clip plays, and never while hidden.

import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _frame = Duration(milliseconds: 16);

Future<void> _pumpFrames(WidgetTester tester, int count) async {
  for (var i = 0; i < count; i++) {
    await tester.pump(_frame);
  }
}

void main() {
  useHeadlessViewer();

  testWidgets('draws nothing once the model has been shown', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
    );
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    await pumpUntilIdle(tester);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a drag draws until the damping settles, then stops', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        initialView: const ModelView(azimuth: 0.0, polar: 0.0),
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);

    await tester.dragFrom(const Offset(200, 150), const Offset(120, 0));
    expect(tester.binding.hasScheduledFrame, isTrue);
    // The first frame after a sleep carries no time, the second moves.
    await _pumpFrames(tester, 2);
    final early = controller.view.azimuth;
    expect(early, lessThan(0.0));

    final frames = await pumpUntilIdle(tester);
    // The damping tail was drawn, not cut at the last pointer event.
    expect(controller.view.azimuth, lessThan(early));
    expect(frames, greaterThan(3));
    expect(frames, lessThan(120));
    expect(tester.binding.hasScheduledFrame, isFalse);

    final settled = controller.view.azimuth;
    await _pumpFrames(tester, 10);
    expect(controller.view.azimuth, settled);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('auto-rotate starts after the delay and stops on touch', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        autoRotate: true,
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    final start = controller.view.azimuth;

    // Idle, and asleep, through the delay.
    await tester.pump(const Duration(milliseconds: 2900));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(controller.view.azimuth, start);

    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await _pumpFrames(tester, 120);
    final turned = controller.view.azimuth;
    expect(turned, greaterThan(start + 0.3));
    expect(tester.binding.hasScheduledFrame, isTrue);

    // A touch stops the turn at once, and the view goes back to sleep.
    final gesture = await tester.startGesture(const Offset(200, 150));
    await tester.pump(_frame);
    final held = controller.view.azimuth;
    await pumpUntilIdle(tester);
    expect(controller.view.azimuth, closeTo(held, 1e-3));
    expect(tester.binding.hasScheduledFrame, isFalse);

    // Lifting the finger starts the delay again.
    await gesture.up();
    await pumpUntilIdle(tester);
    await tester.pump(const Duration(milliseconds: 2500));
    expect(tester.binding.hasScheduledFrame, isFalse);
    await tester.pump(const Duration(milliseconds: 500));
    expect(tester.binding.hasScheduledFrame, isTrue);
    await _pumpFrames(tester, 60);
    expect(controller.view.azimuth, greaterThan(held + 0.1));
  });

  testWidgets('auto-rotate honors the speed', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        autoRotate: true,
        autoRotateDelay: Duration.zero,
        autoRotateSpeed: 1.0,
      ),
    );
    await settleLoad(tester);
    // Past the ramp up to speed.
    await _pumpFrames(tester, 250);
    final before = controller.view.azimuth;
    await _pumpFrames(tester, 125);
    expect(controller.view.azimuth - before, closeTo(2.0, 0.05));
  });

  testWidgets('reduced motion turns auto-rotate off', (tester) async {
    final controller = ModelViewerController();
    await tester.pumpWidget(
      MediaQuery(
        data: const MediaQueryData(disableAnimations: true),
        child: Directionality(
          textDirection: TextDirection.ltr,
          child: ModelViewer(
            source: FakeModelSource(),
            controller: controller,
            autoRotate: true,
            autoRotateDelay: Duration.zero,
          ),
        ),
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    final start = controller.view.azimuth;
    await tester.pump(const Duration(seconds: 5));
    expect(tester.binding.hasScheduledFrame, isFalse);
    expect(controller.view.azimuth, start);
  });

  group('while hidden', () {
    Widget host(Widget child) => Directionality(
      textDirection: TextDirection.ltr,
      child: Align(
        alignment: Alignment.topLeft,
        child: SizedBox(width: 400, height: 300, child: child),
      ),
    );

    ModelViewer rotatingViewer(
      ModelViewerController controller,
      SceneModelSource source,
    ) => ModelViewer(
      key: const ValueKey('viewer'),
      source: source,
      controller: controller,
      autoRotate: true,
      autoRotateDelay: Duration.zero,
    );

    testWidgets('an offstage viewer requests no frames', (tester) async {
      final controller = ModelViewerController();
      final source = FakeModelSource();
      Widget build({required bool offstage}) => host(
        Offstage(offstage: offstage, child: rotatingViewer(controller, source)),
      );

      await tester.pumpWidget(build(offstage: false));
      await settleLoad(tester);
      await _pumpFrames(tester, 30);
      expect(tester.binding.hasScheduledFrame, isTrue);

      await tester.pumpWidget(build(offstage: true));
      await pumpUntilIdle(tester, limit: 10);
      expect(tester.binding.hasScheduledFrame, isFalse);
      final hidden = controller.view.azimuth;
      await tester.pump(const Duration(seconds: 5));
      expect(tester.binding.hasScheduledFrame, isFalse);
      expect(controller.view.azimuth, hidden);

      // Shown again, it picks the turn up.
      await tester.pumpWidget(build(offstage: false));
      await _pumpFrames(tester, 90);
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(controller.view.azimuth, greaterThan(hidden));
    });

    testWidgets('a viewer scrolled out of its viewport requests no frames', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final source = FakeModelSource();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        host(
          SingleChildScrollView(
            controller: scroll,
            child: Column(
              children: [
                SizedBox(
                  height: 200,
                  child: rotatingViewer(controller, source),
                ),
                const SizedBox(height: 3000),
              ],
            ),
          ),
        ),
      );
      await settleLoad(tester);
      await _pumpFrames(tester, 30);
      expect(tester.binding.hasScheduledFrame, isTrue);

      scroll.jumpTo(1000);
      await pumpUntilIdle(tester, limit: 10);
      expect(tester.binding.hasScheduledFrame, isFalse);
      final hidden = controller.view.azimuth;
      await tester.pump(const Duration(seconds: 5));
      expect(controller.view.azimuth, hidden);

      scroll.jumpTo(0);
      await _pumpFrames(tester, 90);
      expect(tester.binding.hasScheduledFrame, isTrue);
      expect(controller.view.azimuth, greaterThan(hidden));
    });

    testWidgets('a viewer with its tickers muted requests no frames', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final source = FakeModelSource();
      Widget build({required bool enabled}) => host(
        TickerMode(enabled: enabled, child: rotatingViewer(controller, source)),
      );

      await tester.pumpWidget(build(enabled: true));
      await settleLoad(tester);
      await _pumpFrames(tester, 30);
      expect(tester.binding.hasScheduledFrame, isTrue);

      await tester.pumpWidget(build(enabled: false));
      await pumpUntilIdle(tester, limit: 10);
      expect(tester.binding.hasScheduledFrame, isFalse);
      final hidden = controller.view.azimuth;
      await tester.pump(const Duration(seconds: 5));
      expect(controller.view.azimuth, hidden);

      await tester.pumpWidget(build(enabled: true));
      await _pumpFrames(tester, 90);
      expect(controller.view.azimuth, greaterThan(hidden));
    });

    testWidgets('a playing animation stops drawing while hidden', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final source = FakeModelSource();
      Widget build({required bool offstage}) => host(
        Offstage(
          offstage: offstage,
          child: ModelViewer(
            key: const ValueKey('viewer'),
            source: source,
            controller: controller,
            animation: 'Spin',
            autoplay: true,
          ),
        ),
      );

      await tester.pumpWidget(build(offstage: false));
      await settleLoad(tester);
      expect(controller.animation, 'Spin');
      // A playing clip keeps the view drawing.
      await _pumpFrames(tester, 30);
      expect(tester.binding.hasScheduledFrame, isTrue);

      await tester.pumpWidget(build(offstage: true));
      await pumpUntilIdle(tester, limit: 10);
      expect(tester.binding.hasScheduledFrame, isFalse);

      await tester.pumpWidget(build(offstage: false));
      await _pumpFrames(tester, 5);
      expect(tester.binding.hasScheduledFrame, isTrue);
    });
  });

  testWidgets('stopping the animation lets the view sleep', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);

    controller.play('Wave');
    expect(controller.animation, 'Wave');
    await _pumpFrames(tester, 20);
    expect(tester.binding.hasScheduledFrame, isTrue);

    controller.stopAnimation();
    expect(controller.animation, isNull);
    await pumpUntilIdle(tester, limit: 10);
    expect(tester.binding.hasScheduledFrame, isFalse);

    controller.play('nothing by this name');
    expect(controller.animation, isNull);
  });

  testWidgets('arrow keys orbit and plus and minus zoom while focused', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    final start = controller.view;

    // Unfocused, the keys are not the viewer's.
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await pumpUntilIdle(tester);
    expect(controller.view.azimuth, start.azimuth);

    await tester.tapAt(const Offset(200, 150));
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
    await pumpUntilIdle(tester);
    expect(
      controller.view.azimuth,
      closeTo(start.azimuth + math.pi / 16, 1e-3),
    );

    await tester.sendKeyEvent(LogicalKeyboardKey.arrowUp);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    await pumpUntilIdle(tester);
    expect(controller.view.azimuth, closeTo(start.azimuth, 1e-3));
    expect(controller.view.polar, closeTo(start.polar + math.pi / 16, 1e-3));

    // The model opens fully zoomed in on its frame, so minus is what moves.
    await tester.sendKeyEvent(LogicalKeyboardKey.minus);
    await pumpUntilIdle(tester);
    final zoomedOut = controller.view.distance!;
    expect(zoomedOut, greaterThan(start.distance!));
    await tester.sendKeyEvent(LogicalKeyboardKey.equal);
    await pumpUntilIdle(tester);
    expect(controller.view.distance!, lessThan(zoomedOut));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('animateTo eases to the view and jumpTo lands at once', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        initialView: const ModelView(azimuth: 0.0, polar: 0.0),
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    final framed = controller.view.distance!;

    controller.animateTo(
      const ModelView(azimuth: 1.0, polar: 0.5),
      duration: const Duration(milliseconds: 600),
    );
    await _pumpFrames(tester, 5);
    expect(controller.view.azimuth, inExclusiveRange(0.0, 1.0));
    await pumpUntilIdle(tester);
    expect(controller.view.azimuth, closeTo(1.0, 1e-3));
    expect(controller.view.polar, closeTo(0.5, 1e-3));
    // A null distance keeps the framed one.
    expect(controller.view.distance, closeTo(framed, 1e-6));
    expect(tester.binding.hasScheduledFrame, isFalse);

    controller.jumpTo(
      ModelView(azimuth: -0.5, polar: 0.1, distance: framed * 1.5),
    );
    expect(controller.view.azimuth, -0.5);
    expect(controller.view.distance, closeTo(framed * 1.5, 1e-9));
    await pumpUntilIdle(tester);
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a view with its own field of view eases the lens too', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    final start = controller.view;
    expect(start.fovRadiansY, ModelViewer.defaultFovRadiansY);

    controller.animateTo(const ModelView(fovRadiansY: 0.9));
    await _pumpFrames(tester, 2);
    expect(controller.view.fovRadiansY, inExclusiveRange(0.52, 0.9));
    await pumpUntilIdle(tester);
    expect(controller.view.fovRadiansY, 0.9);
    // A wider lens frames the model from closer.
    expect(controller.view.distance!, lessThan(start.distance!));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });

  testWidgets('a resize keeps the orbit and refits the distance', (
    tester,
  ) async {
    final controller = ModelViewerController();
    final source = FakeModelSource();
    Widget build() => ModelViewer(
      key: const ValueKey('viewer'),
      source: source,
      controller: controller,
    );
    await pumpViewer(tester, build());
    await settleLoad(tester);
    await tester.dragFrom(const Offset(200, 150), const Offset(90, 30));
    await pumpUntilIdle(tester);
    final before = controller.view;

    // Narrow, so the horizontal field of view now decides the fit.
    await pumpViewer(tester, build(), size: const Size(150, 300));
    await pumpUntilIdle(tester);
    final after = controller.view;
    expect(after.azimuth, before.azimuth);
    expect(after.polar, before.polar);
    expect(after.target, before.target);
    expect(after.distance!, greaterThan(before.distance! * 1.5));
    expect(tester.binding.hasScheduledFrame, isFalse);
  });
}
