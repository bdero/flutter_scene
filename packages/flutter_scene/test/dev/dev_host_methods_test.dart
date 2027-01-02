import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_host.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/dev/dev_methods_host.dart';
import 'package:vector_math/vector_math.dart';

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  late Scene scene;
  late FakeDevHost host;
  late FakeDevView view;
  late PerspectiveCamera camera;

  setUp(() {
    scene = Scene();
    addTearDown(scene.dispose);
    // At +Z looking down -Z at the origin, so +X is right and +Y is up.
    camera = PerspectiveCamera(
      position: Vector3(0, 0, 10),
      target: Vector3.zero(),
    );
    view = FakeDevView(scene, camera: camera);
    host = FakeDevHost()..views.add(view);
    dev.host = host;
    addTearDown(() => dev.host = null);
  });

  test('scenes lists the mounted views with the scene they show', () async {
    final other = Scene();
    addTearDown(other.dispose);
    host.views.add(FakeDevView(other)..captureBlocker = 'No.');
    final result = await dev.call('scenes');
    expect(result['host'], isTrue);
    expect(result['views'], [
      {
        'index': 0,
        'scene': dev.ids.ofScene(scene),
        'width': 200.0,
        'height': 100.0,
        'pixelRatio': 2.0,
        'origin': [10.0, 20.0],
        'capturable': true,
      },
      {
        'index': 1,
        'scene': dev.ids.ofScene(other),
        'width': 200.0,
        'height': 100.0,
        'pixelRatio': 2.0,
        'origin': [10.0, 20.0],
        'capturable': false,
      },
    ]);
    final scenes = (result['scenes']! as List).cast<Map>();
    final entry = scenes.firstWhere((s) => s['id'] == dev.ids.ofScene(scene));
    expect(entry['views'], [0]);
    expect((await dev.call('hello'))['host'], isTrue);
  });

  group('snapshot', () {
    test('returns the PNG as base64 and reports the open gates', () async {
      final result = await dev.call('snapshot', {'timeoutMs': 0});
      expect(base64Decode(result['png']! as String), FakeDevHost.png);
      expect(result['bytes'], FakeDevHost.png.length);
      expect(result['width'], 2);
      expect(result['height'], 2);
      expect(result['pixelRatio'], 2.0);
      expect(result['target'], 'view');
      expect(result['view'], 0);
      // The idle backend never loads, so the frame is not a finished one,
      // and the result says so in place of a quiet default.
      expect(result['settled'], isFalse);
      expect(result['pending'], contains('static_resources'));
      expect(result.containsKey('path'), isFalse);
      expect(result.containsKey('annotations'), isFalse);
      expect(host.log, ['frame', 'capture']);
    });

    test('path writes the file through the host and leaves png out', () async {
      final result = await dev.call('snapshot', {
        'timeoutMs': 0,
        'path': '/tmp/shot.png',
      });
      expect(result['path'], '/tmp/shot.png');
      expect(result.containsKey('png'), isFalse);
      expect(result['bytes'], FakeDevHost.png.length);
      expect(host.files, {'/tmp/shot.png': FakeDevHost.png});
    });

    test('app captures the whole app', () async {
      final result = await dev.call('snapshot', {
        'timeoutMs': 0,
        'target': 'app',
      });
      expect(result['target'], 'app');
      expect(host.log.last, 'capture app');
      await expectLater(
        dev.call('snapshot', {'target': 'window'}),
        throwsDev(SceneDevException.invalidArgument),
      );
    });

    test(
      'a view that cannot be captured is unsupported, with the reason',
      () async {
        view.captureBlocker = 'It presents to its own canvas.';
        await expectLater(
          dev.call('snapshot', {'timeoutMs': 0}),
          throwsA(
            isA<SceneDevException>()
                .having((e) => e.code, 'code', SceneDevException.unsupported)
                .having(
                  (e) => e.hint,
                  'hint',
                  'It presents to its own canvas.',
                ),
          ),
        );
      },
    );

    test('an unknown view is not found', () async {
      await expectLater(
        dev.call('snapshot', {'view': 3}),
        throwsDev(SceneDevException.notFound),
      );
      host.views.clear();
      await expectLater(
        dev.call('snapshot', {'timeoutMs': 0}),
        throwsDev(SceneDevException.notFound),
      );
    });

    test(
      'settle freezes the clock until two frames match, then restores it',
      () async {
        Uint8List frame(int value) => Uint8List(16)..fillRange(0, 16, value);
        host.frames = [frame(0), frame(90), frame(200), frame(200)];
        final recorder = DeltaRecorder();
        scene.addTickListener(recorder);
        scene.devClock.scale = 2;

        final result = await dev.call('snapshot', {
          'timeoutMs': 0,
          'settle': true,
        });
        expect(result['pending'], isNot(contains('image_converged')));
        // One frame for the gates, four compared, and one PNG of the last.
        expect(host.log, [
          'frame',
          'frame',
          'capture rgba',
          'frame',
          'capture rgba',
          'frame',
          'capture rgba',
          'frame',
          'capture rgba',
          'capture',
        ]);
        // Every frame after the gate frame rendered with time stopped.
        expect(recorder.deltas.skip(1), everyElement(0.0));
        expect(scene.devClock.paused, isFalse);
        expect(scene.devClock.scale, 2);
      },
    );

    test(
      'settle that never converges says so and still restores the clock',
      () async {
        var value = 0;
        host.frames = [
          for (var i = 0; i < 40; i++)
            Uint8List(16)..fillRange(0, 16, value = (value + 50) % 250),
        ];
        scene.devClock.paused = true;
        final result = await dev.call('snapshot', {
          'timeoutMs': 0,
          'settle': true,
        });
        expect(result['settled'], isFalse);
        expect(result['pending'], contains('image_converged'));
        expect(
          host.log.where((entry) => entry == 'capture rgba'),
          hasLength(30),
        );
        expect(scene.devClock.paused, isTrue);
      },
    );

    test('annotate needs the view to have a camera', () async {
      view.camera = null;
      await expectLater(
        dev.call('snapshot', {'timeoutMs': 0, 'annotate': true}),
        throwsDev(SceneDevException.unsupported),
      );
      view.camera = camera;
      final result = await dev.call('snapshot', {
        'timeoutMs': 0,
        'annotate': true,
      });
      // Nothing in the scene has a mesh.
      expect(result['annotations'], isEmpty);
    });
  });

  group('projectBounds', () {
    final viewProjection = PerspectiveCamera(
      position: Vector3(0, 0, 10),
      target: Vector3.zero(),
    ).getViewTransform(const Size2D(200, 100));

    Aabb3 box(Vector3 center, double half) =>
        Aabb3.minMax(center - Vector3.all(half), center + Vector3.all(half));

    test('a box ahead of the camera lands around the view center', () {
      final rect = projectBounds(
        box(Vector3.zero(), 1),
        viewProjection,
        200,
        100,
      )!;
      expect((rect[0] + rect[2]) / 2, closeTo(100, 0.01));
      expect((rect[1] + rect[3]) / 2, closeTo(50, 0.01));
      expect(rect[2] - rect[0], closeTo(rect[3] - rect[1], 0.01));
      expect(rect[2] - rect[0], greaterThan(6));
    });

    test('+X is right and +Y is up on screen', () {
      final right = projectBounds(
        box(Vector3(2, 0, 0), 0.5),
        viewProjection,
        200,
        100,
      )!;
      final up = projectBounds(
        box(Vector3(0, 2, 0), 0.5),
        viewProjection,
        200,
        100,
      )!;
      expect(right[0], greaterThan(100));
      expect(up[3], lessThan(50));
    });

    test('a box off to the side or behind the camera has no box', () {
      expect(
        projectBounds(box(Vector3(500, 0, 0), 1), viewProjection, 200, 100),
        isNull,
      );
      expect(
        projectBounds(box(Vector3(0, 0, 50), 1), viewProjection, 200, 100),
        isNull,
      );
    });

    test('a box the camera is inside is clamped to the view', () {
      final rect = projectBounds(
        box(Vector3(0, 0, 10), 30),
        viewProjection,
        200,
        100,
      )!;
      expect(rect, [0, 0, 200, 100]);
    });
  });

  test('differingFraction counts pixels that moved past the slack', () {
    final a = Uint8List.fromList([10, 10, 10, 255, 10, 10, 10, 255]);
    final near = Uint8List.fromList([12, 9, 10, 255, 10, 10, 10, 255]);
    final far = Uint8List.fromList([40, 10, 10, 255, 10, 10, 10, 255]);
    expect(differingFraction(a, a), 0);
    expect(differingFraction(a, near), 0);
    expect(differingFraction(a, far), 0.5);
    expect(differingFraction(a, Uint8List(4)), 1);
  });

  group('pointer', () {
    test('sends the gesture, then renders the frame that takes it', () async {
      final result = await dev.call('pointer', {'x': 30, 'y': 40});
      expect(result, {
        'action': 'tap',
        'view': 0,
        'x': 30.0,
        'y': 40.0,
        'rendered': true,
      });
      expect(host.log, ['pointer', 'frame']);
      final gesture = host.pointers.single;
      expect(gesture.action, SceneDevPointerAction.tap);
      expect(gesture.view, same(view));
      expect((gesture.x, gesture.y), (30.0, 40.0));
      expect(gesture.count, 1);
      expect(gesture.button, 'primary');
    });

    test('aims at a node through the view camera', () async {
      scene.add(Node(name: 'Center'));
      scene.add(Node(name: 'Right')..position = Vector3(1, 0, 0));
      scene.add(Node(name: 'Behind')..position = Vector3(0, 0, 50));
      scene.add(Node(name: 'Aside')..position = Vector3(900, 0, 0));

      final center = await dev.call('pointer', {'node': '/Center'});
      expect(center['x'], closeTo(100, 0.01));
      expect(center['y'], closeTo(50, 0.01));
      final right = await dev.call('pointer', {'node': '/Right'});
      expect(right['x'], greaterThan(100));

      for (final name in ['/Behind', '/Aside']) {
        await expectLater(
          dev.call('pointer', {'node': name}),
          throwsA(
            isA<SceneDevException>()
                .having((e) => e.code, 'code', SceneDevException.notFound)
                .having((e) => e.message, 'message', contains('not on screen')),
          ),
          reason: name,
        );
      }
      expect(host.pointers, hasLength(2));
    });

    test('a drag carries its end, duration and steps', () async {
      scene.add(Node(name: 'Right')..position = Vector3(1, 0, 0));
      final result = await dev.call('pointer', {
        'action': 'drag',
        'x': 10,
        'y': 20,
        'toNode': '/Right',
        'durationMs': 500,
        'steps': 8,
        'button': 'secondary',
      });
      final gesture = host.pointers.single;
      expect(gesture.action, SceneDevPointerAction.drag);
      expect(gesture.toX, result['toX']);
      expect(gesture.toX, greaterThan(100));
      expect(gesture.duration, const Duration(milliseconds: 500));
      expect(gesture.steps, 8);
      expect(gesture.button, 'secondary');
      await expectLater(
        dev.call('pointer', {'action': 'drag', 'x': 1, 'y': 1}),
        throwsDev(SceneDevException.invalidArgument),
      );
    });

    test('a scroll carries its distance', () async {
      await dev.call('pointer', {
        'action': 'scroll',
        'x': 5,
        'y': 5,
        'dy': -120,
      });
      expect(host.pointers.single.action, SceneDevPointerAction.scroll);
      expect(host.pointers.single.deltaY, -120);
    });

    test('global positions address the app, with no view', () async {
      final result = await dev.call('pointer', {
        'global': true,
        'x': 400,
        'y': 300,
      });
      expect(host.pointers.single.view, isNull);
      expect(result.containsKey('view'), isFalse);
      await expectLater(
        dev.call('pointer', {'global': true, 'node': '/Center'}),
        throwsDev(SceneDevException.invalidArgument),
      );
    });

    test('rejects what it cannot aim', () async {
      for (final args in [
        <String, Object?>{},
        {'x': 1},
        {'action': 'pinch', 'x': 1, 'y': 1},
        {'x': 1, 'y': 1, 'button': 'fourth'},
      ]) {
        await expectLater(
          dev.call('pointer', args),
          throwsDev(SceneDevException.invalidArgument),
          reason: '$args',
        );
      }
      view.camera = null;
      await expectLater(
        dev.call('pointer', {'node': '/'}),
        throwsDev(SceneDevException.unsupported),
      );
      expect(host.pointers, isEmpty);
    });
  });

  test('key sends the chord, then renders the frame that takes it', () async {
    final result = await dev.call('key', {'chord': 'ctrl+z'});
    expect(result, {
      'chord': 'ctrl+z',
      'action': 'tap',
      'handled': true,
      'rendered': true,
    });
    expect(host.log, ['key', 'frame']);
    await dev.call('key', {'chord': 'shift', 'action': 'press'});
    expect(host.keys.last.action, SceneDevKeyAction.press);
    await expectLater(
      dev.call('key', {'chord': 'a', 'action': 'mash'}),
      throwsDev(SceneDevException.invalidArgument),
    );
    await expectLater(
      dev.call('key'),
      throwsDev(SceneDevException.invalidArgument),
    );
  });

  group('pick', () {
    test('a ray that meets nothing is a miss, not an error', () async {
      scene.add(Node(name: 'Empty'));
      expect(await dev.call('pick', {'x': 100, 'y': 50}), {
        'view': 0,
        'hit': false,
      });
    });

    test('needs the view to have a camera', () async {
      view.camera = null;
      await expectLater(
        dev.call('pick', {'x': 100, 'y': 50}),
        throwsDev(SceneDevException.unsupported),
      );
    });
  });
}
