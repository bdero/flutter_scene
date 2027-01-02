import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_clock.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  setUp(() => dev.host = null);

  group('SceneDevClock', () {
    test('passes wall time through untouched while idle', () {
      final clock = SceneDevClock();
      expect(clock.isIdle, isTrue);
      for (final wall in [0.0, 1 / 60, 0.123456789, 5.0]) {
        expect(identical(clock.takeFrameDelta(wall), wall), isTrue);
        expect(identical(clock.peekFrameDelta(wall), wall), isTrue);
      }
    });

    test('is held while paused or stepping', () {
      final clock = SceneDevClock();
      expect(clock.isHeld, isFalse);
      clock.scale = 2;
      expect(clock.isHeld, isFalse);
      clock.paused = true;
      expect(clock.isHeld, isTrue);
      clock.paused = false;
      clock.queueSteps(1, 0.1);
      expect(clock.isHeld, isTrue);
    });

    test('paused gives zero', () {
      final clock = SceneDevClock()..paused = true;
      expect(clock.isIdle, isFalse);
      expect(clock.takeFrameDelta(0.5), 0.0);
      clock.paused = false;
      expect(clock.takeFrameDelta(0.5), 0.5);
    });

    test('scale multiplies wall time', () {
      final clock = SceneDevClock()..scale = 0.25;
      expect(clock.takeFrameDelta(0.4), 0.1);
      clock.scale = 3;
      expect(clock.takeFrameDelta(0.5), 1.5);
      expect(() => clock.scale = 0, throwsArgumentError);
      expect(() => clock.scale = -1, throwsArgumentError);
      expect(() => clock.scale = double.nan, throwsArgumentError);
      expect(clock.scale, 3);
    });

    test('a step is the exact fixed delta, whatever the wall time', () {
      final clock = SceneDevClock()
        ..paused = true
        ..scale = 4
        ..queueSteps(2, 1 / 30);
      expect(clock.pendingSteps, 2);
      // Looking ahead does not take the step.
      expect(clock.peekFrameDelta(9), 1 / 30);
      expect(clock.pendingSteps, 2);
      expect(clock.takeFrameDelta(9), 1 / 30);
      expect(clock.takeFrameDelta(0.001), 1 / 30);
      expect(clock.pendingSteps, 0);
      expect(clock.takeFrameDelta(9), 0.0);

      clock
        ..queueSteps(3, 0.1)
        ..cancelSteps();
      expect(clock.takeFrameDelta(9), 0.0);
      expect(() => clock.queueSteps(0, 0.1), throwsArgumentError);
      expect(() => clock.queueSteps(1, -0.1), throwsArgumentError);
    });
  });

  group('a scene frame tick', () {
    late Scene scene;
    late DeltaRecorder recorder;

    setUp(() {
      scene = Scene();
      addTearDown(scene.dispose);
      recorder = DeltaRecorder();
      scene.addTickListener(recorder);
    });

    test('advances by wall time while the clock is idle', () async {
      scene.debugTickFrame();
      await Future<void>.delayed(const Duration(milliseconds: 40));
      scene.debugTickFrame();
      expect(recorder.deltas, hasLength(2));
      expect(recorder.deltas.first, 0.0);
      expect(recorder.deltas.last, inInclusiveRange(0.03, 2.0));
    });

    test('advances by zero while paused, and still ticks', () async {
      scene.devClock.paused = true;
      scene.debugTickFrame();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      scene.debugTickFrame();
      scene.debugTickFrame();
      expect(recorder.deltas, [0.0, 0.0, 0.0]);

      // Time does not jump on resume by the length of the pause.
      scene.devClock.paused = false;
      scene.debugTickFrame();
      expect(recorder.deltas.last, lessThan(0.02));
    });

    test('a paused clock still refreshes a node that changed', () {
      final node = Node(name: 'Moved');
      scene.add(node);
      scene.devClock.paused = true;
      scene.debugTickFrame();
      node.position = Vector3(1, 0, 0);
      final before = Node.debugPrePassVisits;
      scene.debugTickFrame();
      expect(Node.debugPrePassVisits, greaterThan(before));
    });

    test('the scene clock holds while paused and moves by a step', () async {
      scene.debugTickFrame();
      scene.devClock.paused = true;
      final held = scene.elapsedSeconds;
      await Future<void>.delayed(const Duration(milliseconds: 40));
      scene.debugTickFrame();
      expect(scene.elapsedSeconds, held);
      scene.devClock.queueSteps(1, 0.125);
      scene.debugTickFrame();
      expect(scene.elapsedSeconds, closeTo(held + 0.125, 1e-9));
    });

    test('scales wall time', () async {
      scene.devClock.scale = 1000;
      scene.debugTickFrame();
      await Future<void>.delayed(const Duration(milliseconds: 20));
      scene.debugTickFrame();
      expect(recorder.deltas.last, greaterThan(10));
    });

    test('takes queued steps at their exact delta', () {
      scene.devClock
        ..paused = true
        ..queueSteps(3, 0.125);
      for (var i = 0; i < 5; i++) {
        scene.debugTickFrame();
      }
      expect(recorder.deltas, [0.125, 0.125, 0.125, 0.0, 0.0]);
    });

    test('leaves an explicit update alone', () {
      scene.devClock
        ..paused = true
        ..scale = 8;
      scene.update(0.25);
      expect(recorder.deltas, [0.25]);
      // The render after an explicit update does not tick again.
      scene.debugTickFrame();
      expect(recorder.deltas, [0.25]);
    });
  });

  group('time', () {
    late Scene scene;
    late DeltaRecorder recorder;

    setUp(() {
      scene = Scene();
      addTearDown(scene.dispose);
      recorder = DeltaRecorder();
      scene.addTickListener(recorder);
    });

    test('reads and sets paused and scale', () async {
      expect(await dev.call('time'), {'paused': false, 'scale': 1.0});
      expect(await dev.call('time', {'paused': true, 'scale': 0.5}), {
        'paused': true,
        'scale': 0.5,
      });
      expect(scene.devClock.paused, isTrue);
      expect(scene.devClock.scale, 0.5);
      expect(await dev.call('time', {'paused': false}), {
        'paused': false,
        'scale': 0.5,
      });
      for (final args in [
        {'scale': 0},
        {'scale': -2},
        {'step': 0},
        {'step': 1, 'delta': -1},
        {'delta': 0.1},
      ]) {
        await expectLater(
          dev.call('time', args),
          throwsDev(SceneDevException.invalidArgument),
          reason: '$args',
        );
      }
    });

    test('step without a host updates the scene and says so', () async {
      final result = await dev.call('time', {'step': 3, 'delta': 0.05});
      expect(result, {
        'paused': true,
        'scale': 1.0,
        'stepped': 3,
        'delta': 0.05,
        'rendered': false,
      });
      expect(recorder.deltas, [0.05, 0.05, 0.05]);
    });

    test('step defaults to a sixtieth of a second', () async {
      await dev.call('time', {'step': 2});
      expect(recorder.deltas, [1 / 60, 1 / 60]);
    });

    test('step with a host renders a frame per step', () async {
      final host = FakeDevHost()..views.add(FakeDevView(scene));
      dev.host = host;
      final result = await dev.call('time', {'step': 4, 'delta': 0.1});
      expect(result['rendered'], isTrue);
      expect(result['paused'], isTrue);
      expect(recorder.deltas, [0.1, 0.1, 0.1, 0.1]);
      expect(host.log, ['frame', 'frame', 'frame', 'frame']);
      expect(scene.devClock.pendingSteps, 0);

      // Frames after the step hold still.
      await host.pumpFrame();
      expect(recorder.deltas.last, 0.0);
    });

    test('step fails when no frame renders the scene', () async {
      dev.host = FakeDevHost()
        ..views.add(FakeDevView(scene))
        ..rendersFrames = false;
      await expectLater(
        dev.call('time', {'step': 2}),
        // The idle backend never loads, so the engine is not ready.
        throwsDev(SceneDevException.notReady),
      );
      expect(scene.devClock.pendingSteps, 0);
      expect(recorder.deltas, isEmpty);
    });
  });
}
