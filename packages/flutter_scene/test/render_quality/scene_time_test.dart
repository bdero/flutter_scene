import 'package:clock/clock.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import '../dev/dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  late DeltaRecorder recorder;

  setUp(() {
    scene = Scene();
    addTearDown(scene.dispose);
    recorder = DeltaRecorder();
    scene.addTickListener(recorder);
  });

  Future<double> tickAfter(int milliseconds) async {
    scene.debugTickFrame();
    await Future<void>.delayed(Duration(milliseconds: milliseconds));
    scene.debugTickFrame();
    return recorder.deltas.last;
  }

  test('timeScale multiplies the implicit tick', () {
    expect(scene.timeScale, 1.0);
    expect(scene.tickDeltaFor(0.1), 0.1);
    scene.timeScale = 0.5;
    expect(scene.tickDeltaFor(0.1), 0.05);
    scene.timeScale = 0;
    expect(scene.tickDeltaFor(0.1), 0.0);
    for (final bad in [-0.1, double.nan, double.infinity]) {
      expect(() => scene.timeScale = bad, throwsArgumentError);
    }
  });

  test('a rendered frame ticks scaled time', () async {
    scene.timeScale = 0.5;
    scene.maxTickDelta = 0.01;
    // Any wait past the limit gives one exact answer.
    expect(await tickAfter(30), 0.005);
    scene.timeScale = 0;
    expect(await tickAfter(30), 0.0);
    scene.timeScale = 1;
    expect(await tickAfter(30), 0.01);
  });

  test('a frozen scene still refreshes a node that changed', () {
    final node = Node(name: 'Moved');
    scene.add(node);
    scene.timeScale = 0;
    scene.debugTickFrame();
    node.position = Vector3(1, 0, 0);
    final before = Node.debugPrePassVisits;
    scene.debugTickFrame();
    expect(Node.debugPrePassVisits, greaterThan(before));
  });

  test('update is neither scaled nor limited', () {
    scene.timeScale = 0.5;
    scene.update(3);
    expect(recorder.deltas, [3.0]);
  });

  test('the dev clock multiplies on top', () {
    scene.timeScale = 0.5;
    scene.devClock.scale = 0.5;
    expect(scene.tickDeltaFor(0.2), closeTo(0.05, 1e-12));
    scene.devClock.queueSteps(1, 0.1);
    scene.debugTickFrame();
    expect(recorder.deltas.last, closeTo(0.05, 1e-12));
  });

  test('maxTickDelta bounds a long gap', () async {
    expect(scene.maxTickDelta, 0.25);
    expect(scene.tickDeltaFor(9), 0.25);
    expect(scene.tickDeltaFor(-1), 0.0);
    expect(await tickAfter(300), 0.25);
    scene.maxTickDelta = double.infinity;
    expect(scene.tickDeltaFor(9), 9);
    for (final bad in [0.0, -1.0, double.nan]) {
      expect(() => scene.maxTickDelta = bad, throwsArgumentError);
    }
  });

  test('the scene clock slows with the scene', () async {
    await tickAfter(30);
    final running = scene.elapsedSeconds;
    expect(running, greaterThan(0.02));
    scene.timeScale = 0;
    await tickAfter(40);
    expect(scene.elapsedSeconds, running);
  });

  test('a restarted tick clock forgets the time away', () async {
    scene.debugTickFrame();
    final before = scene.elapsedSeconds;
    await Future<void>.delayed(const Duration(milliseconds: 80));
    scene.restartTickClock();
    scene.debugTickFrame();
    expect(recorder.deltas.last, lessThan(0.06));
    expect(scene.elapsedSeconds - before, lessThan(0.06));
  });

  testWidgets('onTick reports the delta the scene ticks by', (tester) async {
    var now = DateTime(2026);
    final deltas = <double>[];
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Offstage(
          child: SceneView(
            scene,
            clock: Clock(() => now),
            onTick: (_, delta) => deltas.add(delta),
          ),
        ),
      ),
    );
    Future<double> tick(int milliseconds) async {
      now = now.add(Duration(milliseconds: milliseconds));
      await tester.pump(Duration(milliseconds: milliseconds));
      return deltas.last;
    }

    expect(await tick(20), closeTo(0.02, 1e-9));
    scene.timeScale = 0.5;
    expect(await tick(20), closeTo(0.01, 1e-9));
    scene.timeScale = 0;
    expect(await tick(20), 0.0);
    scene.timeScale = 1;
    expect(await tick(4000), 0.25);
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
