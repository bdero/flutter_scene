import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/dev/flutter_dev_host.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_quality.dart';

import '../dev/dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  final deltas = <double>[];
  final elapsed = <Duration>[];
  var now = DateTime(2026);

  setUp(() {
    deltas.clear();
    elapsed.clear();
    now = DateTime(2026);
    scene = Scene();
    addTearDown(scene.dispose);
  });

  Widget view({
    bool pause = true,
    bool autoTick = true,
    SceneRenderMode mode = SceneRenderMode.continuous,
    double? maxFrameRate,
  }) => Directionality(
    textDirection: TextDirection.ltr,
    child: Offstage(
      child: SceneView(
        scene,
        clock: maxFrameRate == null ? Clock(() => now) : null,
        renderMode: mode,
        autoTick: autoTick,
        maxFrameRate: maxFrameRate,
        pauseWhenBackgrounded: pause,
        onTick: (at, delta) {
          elapsed.add(at);
          deltas.add(delta);
        },
      ),
    ),
  );

  Future<void> frames(WidgetTester tester, int count) async {
    for (var i = 0; i < count; i++) {
      now = now.add(const Duration(milliseconds: 16));
      // A hidden app schedules no frames of its own, which would hide a view
      // that still asks for them.
      tester.binding.scheduleForcedFrame();
      await tester.pump(const Duration(milliseconds: 16));
    }
  }

  void enter(WidgetTester tester, AppLifecycleState state) =>
      tester.binding.handleAppLifecycleStateChanged(state);

  Future<void> unmount(WidgetTester tester) async {
    enter(tester, AppLifecycleState.resumed);
    await tester.pumpWidget(const SizedBox.shrink());
  }

  testWidgets('stops while hidden and resumes with a small delta', (
    tester,
  ) async {
    await tester.pumpWidget(view());
    await frames(tester, 3);
    enter(tester, AppLifecycleState.inactive);
    final focused = deltas.length;
    await frames(tester, 3);
    expect(deltas.length, focused + 3, reason: 'inactive still shows');

    enter(tester, AppLifecycleState.hidden);
    final away = deltas.length;
    final lastElapsed = elapsed.last;
    await frames(tester, 5);
    enter(tester, AppLifecycleState.paused);
    await frames(tester, 5);
    enter(tester, AppLifecycleState.detached);
    await frames(tester, 5);
    expect(deltas.length, away);

    now = now.add(const Duration(hours: 1));
    enter(tester, AppLifecycleState.resumed);
    await frames(tester, 1);
    expect(deltas.length, away + 1);
    expect(deltas.last, lessThan(0.02));
    expect(elapsed.last - lastElapsed, lessThan(const Duration(seconds: 1)));
    await frames(tester, 2);
    expect(deltas.last, closeTo(0.016, 1e-9));
    await unmount(tester);
  });

  testWidgets('coming back drops the window and starts grace over', (
    tester,
  ) async {
    const window = AdaptiveQualityController.windowFrames;
    var micros = 0;
    scene.debugFrameMicros = () => micros;
    scene.renderQuality
      ..tier = RenderQualityTier.high
      ..adaptive = true
      ..debugEndGrace();
    void render(int count) {
      for (var i = 0; i < count; i++) {
        micros += 30000;
        scene.debugFrameRendered();
      }
    }

    await tester.pumpWidget(view());
    render(window);
    enter(tester, AppLifecycleState.hidden);
    enter(tester, AppLifecycleState.resumed);
    // One frame starts the clock. Three windows of these frames begin within
    // the grace period, and the next one counts.
    render(1 + 3 * window + window - 1);
    expect(scene.adaptiveRenderScale, 1.0);
    render(1);
    expect(scene.adaptiveRenderScale, lessThan(1.0));
    await unmount(tester);
  });

  testWidgets('pauseWhenBackgrounded false keeps ticking', (tester) async {
    await tester.pumpWidget(view(pause: false));
    await frames(tester, 2);
    enter(tester, AppLifecycleState.hidden);
    final before = deltas.length;
    await frames(tester, 3);
    expect(deltas.length, before + 3);

    tester.binding.scheduleForcedFrame();
    await tester.pumpWidget(view());
    final paused = deltas.length;
    await frames(tester, 3);
    expect(deltas.length, paused);
    await tester.pumpWidget(view(pause: false));
    await frames(tester, 3);
    expect(deltas.length, greaterThan(paused));
    await unmount(tester);
  });

  testWidgets('a view mounted while hidden starts on resume', (tester) async {
    enter(tester, AppLifecycleState.hidden);
    await tester.pumpWidget(view());
    await frames(tester, 3);
    expect(deltas, isEmpty);
    enter(tester, AppLifecycleState.resumed);
    await frames(tester, 2);
    expect(deltas, isNotEmpty);
    await unmount(tester);
  });

  testWidgets('an on-demand view sleeps through changes while hidden', (
    tester,
  ) async {
    await tester.pumpWidget(view(mode: SceneRenderMode.onDemand));
    await frames(tester, 4);
    final settled = deltas.length;
    enter(tester, AppLifecycleState.hidden);
    scene.add(Node());
    await frames(tester, 3);
    expect(deltas.length, settled);
    enter(tester, AppLifecycleState.resumed);
    await frames(tester, 3);
    expect(deltas.length, settled + 1);
    await unmount(tester);
  });

  testWidgets('a paced view leaves no timer behind and resumes', (
    tester,
  ) async {
    await tester.pumpWidget(view(maxFrameRate: 10));
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    enter(tester, AppLifecycleState.hidden);
    final away = deltas.length;
    await tester.pump(const Duration(seconds: 2));
    expect(deltas.length, away);
    enter(tester, AppLifecycleState.resumed);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(deltas.length, greaterThan(away + 1));
    await unmount(tester);
  });

  testWidgets('a tool still gets frames from a hidden view', (tester) async {
    await tester.pumpWidget(view());
    await frames(tester, 2);
    enter(tester, AppLifecycleState.hidden);
    final away = deltas.length;
    final mounted = FlutterSceneDevHost.instance.views
        .cast<FlutterSceneDevView>()
        .singleWhere((v) => identical(v.scene, scene));
    for (var i = 1; i <= 3; i++) {
      mounted.requestFrame();
      await frames(tester, 2);
      expect(deltas.length, away + i, reason: 'one frame per request');
    }
    enter(tester, AppLifecycleState.resumed);
    await frames(tester, 2);
    expect(deltas.length, greaterThan(away + 3));
    await unmount(tester);
  });
}
