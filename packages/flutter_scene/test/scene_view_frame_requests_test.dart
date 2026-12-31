import 'dart:async';

import 'package:clock/clock.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart' show debugPrintSink;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart' show Vector3;

// The widget's scheduler works before the first render. Keep static resources
// loading so these tests can run without a GPU or built shader assets.
final class _IdleGpuBackend extends gpu.GpuBackend {
  @override
  final gpu.GpuContext context = _IdleGpuContext();

  @override
  Future<void> initialize() => Completer<void>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _IdleGpuContext extends gpu.GpuContext {
  @override
  bool get doesSupportOffscreenMSAA => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

Widget _withoutPainting(SceneView view) => Directionality(
  textDirection: TextDirection.ltr,
  child: Offstage(child: view),
);

void main() {
  setUpAll(() => gpu.installGpuBackend(_IdleGpuBackend()));

  for (final (refreshRate, updateScene) in [
    (60, false),
    (60, true),
    (90, false),
    (120, false),
    (144, false),
  ]) {
    final variedVsync = refreshRate == 120;
    final state = updateScene
        ? ' while changing the scene in onTick'
        : variedVsync
        ? ' with vsync jitter'
        : '';
    testWidgets('30 fps skips Flutter frames at $refreshRate Hz$state', (
      tester,
    ) async {
      final scene = Scene();
      addTearDown(scene.dispose);
      final vsync = Duration(microseconds: (1000000 / refreshRate).round());

      Future<({int frames, List<int> ticks})> measure({Clock? clock}) async {
        var frames = 0;
        var refresh = 0;
        final ticks = <int>[];
        await tester.pumpWidget(
          _withoutPainting(
            SceneView(
              scene,
              camera: PerspectiveCamera(),
              maxFrameRate: 30,
              clock: clock,
              onTick: (_, _) {
                ticks.add(refresh);
                if (updateScene) scene.add(Node());
              },
            ),
          ),
        );
        void countFrame(Duration _) {
          if (refresh > refreshRate * 2) return;
          frames++;
          // Queuing a post-frame callback never requests its own frame.
          tester.binding.addPostFrameCallback(countFrame);
        }

        tester.binding.addPostFrameCallback(countFrame);
        for (refresh = 1; refresh <= refreshRate * 2; refresh++) {
          final jitter = variedVsync ? (refresh % 3 - 1) * 400 : 0;
          await tester.pump(vsync + Duration(microseconds: jitter));
        }
        await tester.pumpWidget(const SizedBox.shrink());
        return (frames: frames, ticks: ticks);
      }

      // A driver-owned clock keeps the ticker running, so it is a reference
      // for which refreshes the same pacing deadlines select without sleep.
      final awake = await measure(clock: Clock.fixed(DateTime(2026)));
      final paced = await measure();

      expect(awake.frames, refreshRate * 2);
      expect(paced.ticks, awake.ticks);
      expect(paced.ticks.length, inInclusiveRange(59, 61));
      if (refreshRate == 60 && !kIsWeb) {
        // A frame every other refresh leaves a native timer too little margin.
        expect(paced.frames, awake.frames);
      } else {
        expect(paced.frames, lessThan(awake.frames - 30));
      }
    });
  }

  testWidgets('a scene change outside onTick waits for the next paced frame', (
    tester,
  ) async {
    final scene = Scene();
    addTearDown(scene.dispose);
    var ticks = 0;
    const vsync = Duration(microseconds: 11111);
    await tester.pumpWidget(
      _withoutPainting(
        SceneView(
          scene,
          camera: PerspectiveCamera(),
          maxFrameRate: 30,
          onTick: (_, _) => ticks++,
        ),
      ),
    );
    for (var i = 0; i < 8 && tester.binding.hasScheduledFrame; i++) {
      await tester.pump(vsync);
    }
    expect(tester.binding.hasScheduledFrame, isFalse);
    final ticksBeforeChange = ticks;
    scene.add(Node());
    expect(tester.binding.hasScheduledFrame, isFalse);
    // The sleep ends on its own, two refreshes later, for the third refresh.
    await tester.pump(vsync);
    await tester.pump(vsync);
    expect(ticks, ticksBeforeChange);
    await tester.pump(vsync);
    expect(ticks, ticksBeforeChange + 1);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a scene change after every refresh keeps the frame rate cap', (
    tester,
  ) async {
    final scene = Scene();
    addTearDown(scene.dispose);
    const vsync = Duration(microseconds: 11111);

    Future<List<int>> tickRefreshes({Clock? clock}) async {
      var refresh = 0;
      final ticks = <int>[];
      await tester.pumpWidget(
        _withoutPainting(
          SceneView(
            scene,
            camera: PerspectiveCamera(),
            maxFrameRate: 30,
            clock: clock,
            onTick: (_, _) => ticks.add(refresh),
          ),
        ),
      );
      for (refresh = 1; refresh <= 180; refresh++) {
        await tester.pump(vsync);
        scene.add(Node());
      }
      await tester.pumpWidget(const SizedBox.shrink());
      return ticks;
    }

    final awake = await tickRefreshes(clock: Clock.fixed(DateTime(2026)));
    final paced = await tickRefreshes();
    expect(awake.length, inInclusiveRange(59, 61));
    expect(paced, awake);
  });

  testWidgets('a declarative rebuild from onTick keeps the frame rate cap', (
    tester,
  ) async {
    // The view paints here, since a paint is what lets the next scene change
    // ask for a repaint. Each paint reports that the engine is not ready.
    final printSink = debugPrintSink;
    debugPrintSink = (_) {};
    addTearDown(() => debugPrintSink = printSink);
    const vsync = Duration(microseconds: 11111);

    Future<List<int>> tickRefreshes({Clock? clock}) async {
      var refresh = 0;
      final ticks = <int>[];
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: _MovedByRebuild(
            clock: clock,
            onTick: () => ticks.add(refresh),
          ),
        ),
      );
      for (refresh = 1; refresh <= 180; refresh++) {
        await tester.pump(vsync);
      }
      await tester.pumpWidget(const SizedBox.shrink());
      return ticks;
    }

    final awake = await tickRefreshes(clock: Clock.fixed(DateTime(2026)));
    final paced = await tickRefreshes();
    expect(awake.length, inInclusiveRange(59, 61));
    expect(paced, awake);
  });
}

// Moves a declarative node by rebuilding the view from its own onTick.
class _MovedByRebuild extends StatefulWidget {
  const _MovedByRebuild({required this.clock, required this.onTick});

  final Clock? clock;
  final VoidCallback onTick;

  @override
  State<_MovedByRebuild> createState() => _MovedByRebuildState();
}

class _MovedByRebuildState extends State<_MovedByRebuild> {
  double _x = 0;

  @override
  Widget build(BuildContext context) => SceneView.declarative(
    camera: PerspectiveCamera(),
    maxFrameRate: 30,
    clock: widget.clock,
    onTick: (_, _) {
      widget.onTick();
      setState(() => _x += 0.01);
    },
    children: [SceneNode(position: Vector3(_x, 0, 0))],
  );
}
