import 'dart:convert';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/dev/dev_keyboard.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/dev/flutter_dev_host.dart';
import 'package:flutter_test/flutter_test.dart';

// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart' show debugPrintSink;

import 'dev_test_support.dart';

void main() {
  useIdleGpuBackend();

  // The idle backend never loads, and a view says so every frame.
  final print = debugPrintSink;
  setUpAll(() => debugPrintSink = (_) {});
  tearDownAll(() => debugPrintSink = print);

  final host = FlutterSceneDevHost.instance;

  // Drives the host from the test's fake clock in place of real frames.
  void driveWith(WidgetTester tester) {
    host
      ..debugFrame = (() => tester.pump(const Duration(milliseconds: 16)))
      ..debugDelay = tester.pump;
    addTearDown(() {
      host
        ..debugFrame = null
        ..debugDelay = null;
    });
  }

  // A 200 by 100 view with its top left at (40, 30).
  Widget app(Widget child) => Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: Padding(
        padding: const EdgeInsets.only(left: 40, top: 30),
        child: SizedBox(width: 200, height: 100, child: child),
      ),
    ),
  );

  testWidgets('a mounted SceneView installs the host and lists itself', (
    tester,
  ) async {
    final scene = Scene();
    addTearDown(scene.dispose);
    final camera = PerspectiveCamera();
    await tester.pumpWidget(app(SceneView(scene, camera: camera)));

    expect(dev.host, same(host));
    expect(host.views, hasLength(1));
    final view = host.views.single;
    expect(view.scene, same(scene));
    expect(view.camera, same(camera));
    expect((view.width, view.height), (200.0, 100.0));
    expect((view.originX, view.originY), (40.0, 30.0));
    expect(view.pixelRatio, tester.view.devicePixelRatio);
    expect(view.captureBlocker, isNull);

    final scenes = await dev.call('scenes');
    expect(scenes['host'], isTrue);
    expect(scenes['views'], [
      {
        'index': 0,
        'scene': dev.ids.ofScene(scene),
        'width': 200.0,
        'height': 100.0,
        'pixelRatio': tester.view.devicePixelRatio,
        'origin': [40.0, 30.0],
        'capturable': true,
      },
    ]);

    await tester.pumpWidget(const SizedBox.shrink());
    expect(host.views, isEmpty);
    // The host stays installed, so a later call says there is no view.
    expect(dev.host, same(host));
    await expectLater(
      dev.call('pick', {'x': 1, 'y': 1}),
      throwsDev(SceneDevException.notFound),
    );
  });

  testWidgets('each view registers, in mount order', (tester) async {
    final first = Scene();
    final second = Scene();
    addTearDown(first.dispose);
    addTearDown(second.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: Row(
          children: [
            SizedBox(
              width: 120,
              height: 80,
              child: SceneView(first, camera: PerspectiveCamera()),
            ),
            SizedBox(
              width: 60,
              height: 80,
              child: SceneView(second, camera: PerspectiveCamera()),
            ),
          ],
        ),
      ),
    );
    expect(host.views.map((view) => view.scene), [first, second]);
    expect(host.views.last.originX, 120);
    expect(host.views.last.width, 60);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a tap in view coordinates reaches a gesture callback', (
    tester,
  ) async {
    driveWith(tester);
    final scene = Scene();
    addTearDown(scene.dispose);
    final taps = <Offset>[];
    await tester.pumpWidget(
      app(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTapUp: (details) => taps.add(details.localPosition),
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );

    final result = await dev.call('pointer', {'x': 50, 'y': 25});
    expect(taps, [const Offset(50, 25)]);
    expect(result['rendered'], isTrue);

    // A position outside the view misses it.
    await dev.call('pointer', {'x': 500, 'y': 400});
    expect(taps, hasLength(1));

    // A global position is the app's, so the view's corner is at (40, 30).
    await dev.call('pointer', {'global': true, 'x': 41, 'y': 31});
    expect(taps.last, const Offset(1, 1));

    await dev.call('pointer', {'x': 10, 'y': 10, 'count': 2});
    expect(taps, hasLength(4));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a tap is a touch on mobile and a mouse on desktop', (
    tester,
  ) async {
    driveWith(tester);
    final scene = Scene();
    addTearDown(scene.dispose);
    final kinds = <ui.PointerDeviceKind>[];
    await tester.pumpWidget(
      app(
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: (event) => kinds.add(event.kind),
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );
    await dev.call('pointer', {'x': 5, 'y': 5});
    if (kIsWeb) {
      // A browser's pointer is a mouse whatever it runs on.
      expect(kinds, [ui.PointerDeviceKind.mouse]);
      await tester.pumpWidget(const SizedBox.shrink());
      return;
    }
    debugDefaultTargetPlatformOverride = TargetPlatform.macOS;
    try {
      await dev.call('pointer', {'x': 5, 'y': 5, 'button': 'secondary'});
    } finally {
      debugDefaultTargetPlatformOverride = null;
    }
    expect(kinds, [ui.PointerDeviceKind.touch, ui.PointerDeviceKind.mouse]);
    await expectLater(
      dev.call('pointer', {'x': 5, 'y': 5, 'button': 'secondary'}),
      throwsDev(SceneDevException.unsupported),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a drag reaches a pan recognizer with its whole distance', (
    tester,
  ) async {
    driveWith(tester);
    final scene = Scene();
    addTearDown(scene.dispose);
    var travelled = Offset.zero;
    var ended = false;
    await tester.pumpWidget(
      app(
        GestureDetector(
          behavior: HitTestBehavior.opaque,
          onPanUpdate: (details) => travelled += details.delta,
          onPanEnd: (_) => ended = true,
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );
    await dev.call('pointer', {
      'action': 'drag',
      'x': 20,
      'y': 20,
      'toX': 150,
      'toY': 70,
      'steps': 10,
      'durationMs': 200,
    });
    expect(ended, isTrue);
    // The recognizer spends its slop before the first update.
    expect(travelled.dx, inInclusiveRange(100, 130));
    expect(travelled.dy, inInclusiveRange(30, 50));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a scroll reaches a pointer signal listener', (tester) async {
    driveWith(tester);
    final scene = Scene();
    addTearDown(scene.dispose);
    final scrolls = <Offset>[];
    await tester.pumpWidget(
      app(
        Listener(
          behavior: HitTestBehavior.opaque,
          onPointerSignal: (event) {
            if (event is PointerScrollEvent) scrolls.add(event.scrollDelta);
          },
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );
    await dev.call('pointer', {'action': 'scroll', 'x': 9, 'y': 9, 'dy': 48});
    expect(scrolls, [const Offset(0, 48)]);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('a chord reaches the focused widget with its modifiers', (
    tester,
  ) async {
    driveWith(tester);
    final scene = Scene();
    addTearDown(scene.dispose);
    final events = <String>[];
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      app(
        Focus(
          focusNode: focus,
          autofocus: true,
          onKeyEvent: (node, event) {
            final control = HardwareKeyboard.instance.isControlPressed;
            events.add(
              '${event is KeyDownEvent ? 'down' : 'up'} '
              '${event.logicalKey.keyLabel}${control ? ' +ctrl' : ''}',
            );
            return event.logicalKey == LogicalKeyboardKey.keyZ
                ? KeyEventResult.handled
                : KeyEventResult.ignored;
          },
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );
    await tester.pump();
    expect(focus.hasFocus, isTrue);
    if (kIsWeb) {
      await expectLater(
        dev.call('key', {'chord': 'ctrl+z'}),
        throwsDev(SceneDevException.unsupported),
      );
      expect(events, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      return;
    }

    // On the real clock, since the framework answers a raw key message
    // from outside the test's fake one.
    host
      ..debugDelay = null
      ..debugFrame = () async {};
    final result = (await tester.runAsync(
      () => dev.call('key', {'chord': 'ctrl+z'}),
    ))!;
    driveWith(tester);
    expect(events, [
      'down Control Left +ctrl',
      'down Z +ctrl',
      'up Z +ctrl',
      'up Control Left',
    ]);
    expect(result['handled'], isTrue);
    expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);

    events.clear();
    await dev.call('key', {'chord': 'shift', 'action': 'press'});
    expect(HardwareKeyboard.instance.isShiftPressed, isTrue);
    await dev.call('key', {'chord': 'shift', 'action': 'release'});
    expect(HardwareKeyboard.instance.isShiftPressed, isFalse);
    expect(events, ['down Shift Left', 'up Shift Left']);

    await expectLater(
      dev.call('key', {'chord': 'ctrl+nokey'}),
      throwsDev(SceneDevException.invalidArgument),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });

  test('key names resolve by letter, digit, name and alias', () {
    expect(DevKeyInjector.keyNamed('z'), LogicalKeyboardKey.keyZ);
    expect(DevKeyInjector.keyNamed('7'), LogicalKeyboardKey.digit7);
    expect(DevKeyInjector.keyNamed('Space'), LogicalKeyboardKey.space);
    expect(DevKeyInjector.keyNamed('arrowLeft'), LogicalKeyboardKey.arrowLeft);
    expect(DevKeyInjector.keyNamed('left'), LogicalKeyboardKey.arrowLeft);
    expect(DevKeyInjector.keyNamed('F5'), LogicalKeyboardKey.f5);
    expect(DevKeyInjector.parseChord('cmd+shift+z'), [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.keyZ,
    ]);
    expect(DevKeyInjector.parseChord('ctrl++'), [
      LogicalKeyboardKey.controlLeft,
      LogicalKeyboardKey.equal,
    ]);
  });

  testWidgets('the onTick delta follows the dev clock', (tester) async {
    final scene = Scene();
    addTearDown(scene.dispose);
    final deltas = <double>[];
    await tester.pumpWidget(
      app(
        SceneView(
          scene,
          camera: PerspectiveCamera(),
          onTick: (_, delta) => deltas.add(delta),
        ),
      ),
    );
    const frame = Duration(milliseconds: 20);
    await tester.pump(frame);
    await tester.pump(frame);
    expect(deltas.last, closeTo(0.02, 1e-9));

    scene.devClock.scale = 0.5;
    await tester.pump(frame);
    expect(deltas.last, closeTo(0.01, 1e-9));

    scene.devClock.paused = true;
    await tester.pump(frame);
    expect(deltas.last, 0.0);

    // The scene tick takes the step, so until a frame renders the view
    // keeps reporting it.
    scene.devClock.queueSteps(1, 0.25);
    await tester.pump(frame);
    expect(deltas.last, 0.25);
    scene.debugTickFrame();
    await tester.pump(frame);
    expect(deltas.last, 0.0);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('snapshot reads the composited frame, cropped to the view', (
    tester,
  ) async {
    final scene = Scene();
    addTearDown(scene.dispose);
    host.debugFrame = () async {};
    addTearDown(() => host.debugFrame = null);
    await tester.pumpWidget(
      app(
        // The idle backend draws nothing, so the color behind the view is
        // what its part of the frame holds.
        ColoredBox(
          color: const Color(0xFF2040C0),
          child: SceneView(scene, camera: PerspectiveCamera()),
        ),
      ),
    );
    final dpr = tester.view.devicePixelRatio;

    Future<({Map<String, Object?> result, ui.Image image})> shoot(
      Map<String, Object?> args,
    ) async {
      final result = (await tester.runAsync(
        () => dev.call('snapshot', {'timeoutMs': 0, ...args}),
      ))!;
      final image = (await tester.runAsync(() async {
        final codec = await ui.instantiateImageCodec(
          base64Decode(result['png']! as String),
        );
        return (await codec.getNextFrame()).image;
      }))!;
      addTearDown(image.dispose);
      return (result: result, image: image);
    }

    Future<Color> pixel(ui.Image image, int x, int y) async {
      final data = (await tester.runAsync(
        () => image.toByteData(format: ui.ImageByteFormat.rawStraightRgba),
      ))!;
      final o = (y * image.width + x) * 4;
      return Color.fromARGB(
        data.getUint8(o + 3),
        data.getUint8(o),
        data.getUint8(o + 1),
        data.getUint8(o + 2),
      );
    }

    final view = await shoot({});
    expect(view.result['width'], (200 * dpr).round());
    expect(view.result['height'], (100 * dpr).round());
    expect(view.result['pixelRatio'], dpr);
    expect(
      (view.image.width, view.image.height),
      ((200 * dpr).round(), (100 * dpr).round()),
    );
    expect(await pixel(view.image, 3, 3), const Color(0xFF2040C0));
    expect(view.result['settled'], isFalse);
    expect(view.result['pending'], contains('static_resources'));

    final capped = await shoot({'maxSize': 100});
    expect((capped.image.width, capped.image.height), (100, 50));
    expect(capped.result['pixelRatio'], closeTo(0.5, 1e-9));

    final whole = await shoot({'target': 'app'});
    final size = tester.view.physicalSize;
    expect(
      (whole.image.width, whole.image.height),
      (size.width.round(), size.height.round()),
    );
    // Outside the view the app has painted nothing.
    expect((await pixel(whole.image, 2, 2)).a, 0);
    expect(
      await pixel(whole.image, (45 * dpr).round(), (35 * dpr).round()),
      const Color(0xFF2040C0),
    );
    await tester.pumpWidget(const SizedBox.shrink());
  });
}
