// Sequences written in code, and what moves their playhead. GPU-free.

import 'dart:math' as math;

import 'package:flutter/widgets.dart' as flutter;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/animation_poses.dart';

void main() {
  late RenderScene scene;
  late Node root;

  setUp(() {
    scene = RenderScene();
    root = Node(name: 'root');
  });

  Future<SequenceDirectorComponent> play(
    SceneTimeline timeline, {
    SequenceClock? clock,
    double clockSmoothing = 0,
    double? duration,
  }) async {
    final director = SequenceDirectorComponent(
      sequences: [timeline.build('tour', duration: duration)],
      autoplay: 'tour',
      clock: clock,
      clockSmoothing: clockSmoothing,
    );
    root.addComponent(director);
    root.debugMountInto(scene);
    await Future<void>.delayed(Duration.zero);
    expect(director.bindingDiagnostics, isEmpty);
    return director;
  }

  void tick([double deltaSeconds = 0]) =>
      scene.ensureAnimationResolver().update(deltaSeconds);

  Node child(String name) {
    final node = Node(name: name);
    root.add(node);
    return node;
  }

  test('keys are met on time, and eased between', () async {
    final box = child('box');
    final director = await play(
      SceneTimeline()
        ..position(box, {
          1: Vector3(0, 0, 0),
          3: Vector3(4, 0, 0),
          4: Vector3(4, 2, 0),
        }, ease: TimelineEases.linear)
        ..scale(box, {0: Vector3.all(1), 4: Vector3.all(3)})
        ..rotation(box, {
          0: Quaternion.identity(),
          4: Quaternion.axisAngle(Vector3(0, 0, 1), 1),
        }, ease: TimelineEases.linear),
    );
    expect(director.current!.duration, 4);
    for (final (time, x, y) in [
      (0.0, 0.0, 0.0),
      (1.5, 1.0, 0.0),
      (3.0, 4.0, 0.0),
      (3.5, 4.0, 1.0),
      (4.0, 4.0, 2.0),
    ]) {
      director.seek(time);
      tick();
      expect(box.position.x, closeTo(x, 1e-6), reason: 'at $time');
      expect(box.position.y, closeTo(y, 1e-6), reason: 'at $time');
      expect(2 * math.acos(box.rotation.w), closeTo(time / 4, 1e-3));
    }
    // A quarter of the way, smooth is 0.15625.
    director.seek(1);
    tick();
    expect(box.scale.x, closeTo(1 + 2 * 0.15625, 1e-5));
  });

  test('a node travels a path at an even speed, facing a point', () async {
    final camera = child('camera');
    final path = PolylinePath([
      Vector3(-1, 1, 5),
      Vector3(0, 1, 5),
      Vector3(9, 1, 5),
    ]);
    final director = await play(
      SceneTimeline()..travel(
        camera,
        path,
        from: 2,
        to: 4,
        ease: TimelineEases.linear,
        lookAt: Vector3.zero(),
      ),
    );
    director.seek(3);
    tick();
    expect(camera.position.x, closeTo(4, 1e-5));
    final facing = camera.forward;
    final to = (Vector3.zero() - camera.position).normalized();
    expect(facing.dot(to), closeTo(1, 1e-6));
    expect(camera.right.y, closeTo(0, 1e-6));
    // Before it sets off it waits at the start.
    director.seek(0);
    tick();
    expect(camera.position.x, closeTo(-1, 1e-6));
  });

  test('a later path takes over from the one before', () async {
    final camera = child('camera');
    final director = await play(
      SceneTimeline()
        ..travel(
          camera,
          PolylinePath([Vector3(10, 0, 0), Vector3(20, 0, 0)]),
          from: 2,
          to: 4,
        )
        ..travel(
          camera,
          PolylinePath([Vector3(0, 0, 0), Vector3(5, 0, 0)]),
          from: 0,
          to: 1,
        ),
    );
    for (final (time, x) in [
      (1.0, 5.0),
      (1.9, 5.0),
      (2.0, 10.0),
      (4.0, 20.0),
    ]) {
      director.seek(time);
      tick();
      expect(camera.position.x, closeTo(x, 1e-5), reason: 'at $time');
    }
  });

  test('a clip fits its span, and two cross-fade over their fades', () async {
    final (robot, bone) = slideRig();
    root.add(robot);
    final director = await play(
      SceneTimeline()
        ..clip(robot, slideClip('open', 0, 8), from: 0, to: 4, fit: true)
        ..clip(robot, holdClip('shut', 2), from: 5, to: 7, fade: 1)
        ..clip(robot, holdClip('wave', 6), from: 6, to: 8, fade: 1),
    );
    for (final (time, x) in [(1.0, 2.0), (3.0, 6.0), (6.0, 2.0), (6.5, 4.0)]) {
      director.seek(time);
      tick();
      expect(bone.position.x, closeTo(x, 1e-5), reason: 'at $time');
    }
  });

  test('values of any kind are driven, and given back', () async {
    final light = PointLight()..intensity = 5;
    final paint = PhysicallyBasedMaterial()
      ..baseColorFactor = Vector4(1, 1, 1, 1);
    final director = await play(
      SceneTimeline()
        ..number(
          {0: 0, 2: 10},
          get: () => light.intensity,
          set: (value) => light.intensity = value,
          ease: TimelineEases.linear,
        )
        ..number(
          {0: 1, 2: 0},
          get: () => paint.roughnessFactor,
          set: (value) => paint.roughnessFactor = value,
          ease: TimelineEases.hold,
        )
        ..color(
          {0: Vector4(1, 0, 0, 1), 2: Vector4(0, 0, 1, 1)},
          get: () => paint.baseColorFactor,
          set: (value) => paint.baseColorFactor = value,
          ease: TimelineEases.linear,
        ),
    );
    director.seek(1);
    tick();
    expect(light.intensity, closeTo(5, 1e-6));
    expect(paint.roughnessFactor, closeTo(1, 1e-6));
    expect(paint.baseColorFactor.r, closeTo(0.5, 1e-6));
    expect(paint.baseColorFactor.b, closeTo(0.5, 1e-6));
    director.seek(2);
    tick();
    expect(paint.roughnessFactor, closeTo(0, 1e-6));
    director.stop();
    tick();
    expect(light.intensity, closeTo(5, 1e-6));
    expect(paint.baseColorFactor.r, closeTo(1, 1e-6));
  });

  test('a cast of other nodes runs the same choreography', () async {
    final box = child('box');
    final ball = child('ball');
    final director = await play(
      SceneTimeline()..position(box, {0: Vector3(3, 0, 0)}),
    );
    director.play('tour', roles: {'box': ball});
    tick();
    expect(ball.position.x, closeTo(3, 1e-6));
    expect(box.position.x, 0);
  });

  test('an empty span or no keys is refused', () {
    final timeline = SceneTimeline();
    expect(() => timeline.view(root, from: 1, to: 1), throwsArgumentError);
    expect(() => timeline.position(root, {}), throwsArgumentError);
  });

  group('a clock', () {
    test('moves the playhead both ways, and time does not', () async {
      final box = child('box');
      final clock = ManualSequenceClock();
      final director = await play(
        SceneTimeline()
          ..position(box, {
            0: Vector3.zero(),
            10: Vector3(10, 0, 0),
          }, ease: TimelineEases.linear)
          ..event(5, 'half')
          ..hold(6, 'wait'),
        clock: clock,
      );
      final heard = <String>[];
      director.events.listen((event) => heard.add(event.name));
      for (final (progress, x) in [
        (0.0, 0.0),
        (0.7, 7.0),
        (0.2, 2.0),
        (0.5, 5.0),
        (1.5, 10.0),
        (-1.0, 0.0),
      ]) {
        clock.progress = progress;
        tick(0.5);
        expect(box.position.x, closeTo(x, 1e-6), reason: 'at $progress');
      }
      tick(3);
      expect(box.position.x, closeTo(0, 1e-6));
      await Future<void>.delayed(Duration.zero);
      // Each time it is passed going forward, and a hold never.
      expect(heard, ['half', 'half']);

      director.clock = null;
      tick(3);
      expect(box.position.x, closeTo(3, 1e-6));
    });

    test('eases after its clock, then rests', () async {
      final box = child('box');
      final clock = ManualSequenceClock();
      final director = await play(
        SceneTimeline()..position(box, {
          0: Vector3.zero(),
          10: Vector3(10, 0, 0),
        }, ease: TimelineEases.linear),
        clock: clock,
        clockSmoothing: 0.2,
      );
      tick(0.1);
      expect(director.requiresContinuousTick, isFalse);
      var mutations = 0;
      scene.onSceneMutated = () => mutations++;
      clock.progress = 1;
      expect(mutations, 1);
      expect(director.requiresContinuousTick, isTrue);
      tick(0.2);
      expect(box.position.x, closeTo(10 * (1 - math.exp(-1)), 1e-5));
      for (var i = 0; i < 30; i++) {
        tick(0.1);
      }
      expect(box.position.x, closeTo(10, 1e-9));
      expect(director.requiresContinuousTick, isFalse);
    });

    testWidgets('a scroll view and an animation are clocks', (tester) async {
      final controller = flutter.ScrollController();
      await tester.pumpWidget(
        flutter.Directionality(
          textDirection: flutter.TextDirection.ltr,
          child: flutter.SingleChildScrollView(
            controller: controller,
            child: const flutter.SizedBox(height: 1600),
          ),
        ),
      );
      final whole = ScrollSequenceClock(controller);
      final part = ScrollSequenceClock(controller, start: 100, end: 300);
      var told = 0;
      whole.addListener(() => told++);
      expect(whole.progress, 0);
      controller.jumpTo(250);
      expect(told, 1);
      expect(whole.progress, closeTo(250 / 1000, 1e-9));
      expect(part.progress, closeTo(0.75, 1e-9));
      controller.jumpTo(1000);
      expect(whole.progress, 1);
      expect(part.progress, 1);
      whole.dispose();
      part.dispose();

      final animation = flutter.AnimationController(
        vsync: tester,
        duration: const Duration(seconds: 1),
      );
      final clock = AnimationSequenceClock(animation);
      animation.value = 0.4;
      expect(clock.progress, 0.4);
      clock.dispose();
      animation.dispose();
      controller.dispose();
    });
  });
}
