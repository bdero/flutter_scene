import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene_driver/flutter_scene_driver.dart';
import 'package:flutter_test/flutter_test.dart';

UiDriver _driver(WidgetTester tester) => UiDriver(
  timing: DriverTiming(delay: tester.pump, frame: () => tester.pump()),
);

Widget _app(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: Align(alignment: Alignment.topLeft, child: child),
  ),
);

Widget _box(String label, {double width = 100, double height = 40}) => SizedBox(
  width: width,
  height: height,
  child: Center(child: Text(label)),
);

void main() {
  testWidgets('taps and double taps a widget found by text', (tester) async {
    var taps = 0;
    var doubleTaps = 0;
    await tester.pumpWidget(
      _app(
        Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            GestureDetector(onTap: () => taps++, child: _box('Tap me')),
            GestureDetector(
              onDoubleTap: () => doubleTaps++,
              child: _box('Double'),
            ),
          ],
        ),
      ),
    );
    final driver = _driver(tester);
    final result = await driver.call('ui_tap', {'text': 'Tap me'});
    expect(taps, 1);
    expect((result['target'] as Map)['text'], 'Tap me');

    await driver.call('ui_tap', {'text': 'Double', 'count': 2});
    await tester.pump(const Duration(milliseconds: 500));
    expect(doubleTaps, 1);
    await driver.dispose();
  });

  testWidgets('taps at a pixel offset inside the target', (tester) async {
    Offset? at;
    await tester.pumpWidget(
      _app(
        GestureDetector(
          key: const ValueKey('ruler'),
          behavior: HitTestBehavior.opaque,
          onTapDown: (d) => at = d.localPosition,
          child: _box('Ruler', width: 300, height: 40),
        ),
      ),
    );
    final driver = _driver(tester);
    await driver.call('ui_tap', {'key': 'ruler', 'ox': 25, 'fy': 0.25});
    expect(at, const Offset(25, 10));
    await driver.dispose();
  });

  testWidgets('waits for a target that appears a moment later', (tester) async {
    var taps = 0;
    var shown = false;
    await tester.pumpWidget(
      _app(
        StatefulBuilder(
          builder: (context, setState) {
            if (!shown) {
              Future<void>.delayed(
                const Duration(milliseconds: 300),
                () => setState(() => shown = true),
              );
            }
            return shown
                ? GestureDetector(onTap: () => taps++, child: _box('Late'))
                : const SizedBox.shrink();
          },
        ),
      ),
    );
    final driver = _driver(tester);
    await driver.call('ui_tap', {'text': 'Late'});
    expect(taps, 1);
    await expectLater(
      driver.call('ui_tap', {'text': 'Never', 'waitMs': 100}),
      throwsA(isA<DriverError>()),
    );
    await driver.dispose();
  });

  testWidgets('drags past the pan threshold', (tester) async {
    var moved = Offset.zero;
    var ended = false;
    await tester.pumpWidget(
      _app(
        GestureDetector(
          onPanUpdate: (d) => moved += d.delta,
          onPanEnd: (_) => ended = true,
          child: _box('Drag', width: 300, height: 300),
        ),
      ),
    );
    final driver = _driver(tester);
    await driver.call('ui_drag', {'text': 'Drag', 'dx': 120, 'dy': -30});
    expect(ended, isTrue);
    // The pan recognizer swallows the slop before reporting deltas.
    expect(moved.dx, greaterThan(100));
    expect(moved.dy, lessThan(-15));
    await driver.dispose();
  });

  testWidgets('hovers, scrolls, and pinches', (tester) async {
    var entered = false;
    Offset? scrolled;
    double? scale;
    await tester.pumpWidget(
      _app(
        MouseRegion(
          onEnter: (_) => entered = true,
          child: Listener(
            onPointerSignal: (e) {
              if (e is PointerScrollEvent) scrolled = e.scrollDelta;
            },
            child: GestureDetector(
              onScaleUpdate: (d) => scale = d.scale,
              child: _box('Surface', width: 300, height: 300),
            ),
          ),
        ),
      ),
    );
    final driver = _driver(tester);
    await driver.call('ui_hover', {'text': 'Surface'});
    expect(entered, isTrue);
    await driver.call('ui_scroll', {'text': 'Surface', 'dy': 120});
    expect(scrolled, const Offset(0, 120));
    await driver.call('ui_pinch', {'text': 'Surface', 'scale': 2.0});
    // Scale is measured from where the recognizer accepted, as on a real
    // trackpad, so it lands just short of the gesture's total.
    expect(scale, greaterThan(1.8));
    await driver.dispose();
  });

  testWidgets('a key chord reaches shortcuts', (tester) async {
    var undos = 0;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      _app(
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): () =>
                undos++,
          },
          child: Focus(focusNode: focus, autofocus: true, child: _box('Doc')),
        ),
      ),
    );
    await tester.pump();
    final driver = _driver(tester);
    await driver.call('ui_key', {
      'keys': ['cmd+z', 'z', 'shift+cmd+z'],
    });
    expect(undos, 1);
    expect(HardwareKeyboard.instance.logicalKeysPressed, isEmpty);
    await driver.dispose();
  });

  testWidgets('activates an inactive app so focus returns for keys', (
    tester,
  ) async {
    var undos = 0;
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      _app(
        CallbackShortcuts(
          bindings: {
            const SingleActivator(LogicalKeyboardKey.keyZ, meta: true): () =>
                undos++,
          },
          child: Focus(focusNode: focus, autofocus: true, child: _box('Doc')),
        ),
      ),
    );
    await tester.pump();
    // A background desktop app parks focus on the root scope.
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    await tester.pump();
    expect(focus.hasPrimaryFocus, isFalse);

    final driver = _driver(tester);
    expect(await driver.activate(), isTrue);
    expect(tester.binding.lifecycleState, AppLifecycleState.resumed);
    // The restore is a microtask in the zone the framework's lifecycle
    // handler runs in, which the fake clock does not drain.
    await tester.runAsync(() => Future<void>.delayed(Duration.zero));
    expect(focus.hasPrimaryFocus, isTrue);

    await driver.call('ui_key', {
      'keys': ['cmd+z'],
    });
    expect(undos, 1);
    expect(await driver.activate(), isFalse);
    await driver.dispose();
  }, variant: TargetPlatformVariant.only(TargetPlatform.macOS));

  testWidgets('types into the focused field and submits', (tester) async {
    final controller = TextEditingController(text: 'old');
    final focus = FocusNode();
    addTearDown(controller.dispose);
    addTearDown(focus.dispose);
    String? submitted;
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 200,
          child: EditableText(
            controller: controller,
            focusNode: focus,
            style: const TextStyle(fontSize: 14),
            cursorColor: const Color(0xff000000),
            backgroundCursorColor: const Color(0xff808080),
            onSubmitted: (value) => submitted = value,
          ),
        ),
      ),
    );
    final driver = _driver(tester);
    await driver.call('ui_tap', {'type': 'EditableText'});
    expect(focus.hasFocus, isTrue);
    final result = await driver.call('ui_type_text', {
      'text': 'Walk cycle',
      'replace': true,
      'submit': true,
    });
    expect(result['text'], 'Walk cycle');
    expect(controller.text, 'Walk cycle');
    expect(submitted, 'Walk cycle');
    await driver.dispose();
  });

  testWidgets('prefers the hittable match and explains ambiguity', (
    tester,
  ) async {
    var front = 0;
    await tester.pumpWidget(
      _app(
        SizedBox(
          width: 200,
          height: 200,
          child: Stack(
            children: [
              GestureDetector(onTap: () {}, child: _box('Save')),
              Positioned.fill(
                child: GestureDetector(
                  onTap: () => front++,
                  child: const ColoredBox(
                    color: Color(0xff000000),
                    child: Align(
                      alignment: Alignment.bottomRight,
                      child: Text('Save'),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
    final driver = _driver(tester);
    final found = await driver.call('ui_find', {'text': 'Save'});
    final matches = found['matches'] as List;
    expect(matches, hasLength(2));
    expect([for (final m in matches) (m as Map)['hittable']], [false, true]);

    await driver.call('ui_tap', {'text': 'Save'});
    expect(front, 1);

    await expectLater(
      driver.call('ui_tap', {'text': 'Missing'}),
      throwsA(isA<DriverError>()),
    );
    await driver.dispose();
  });

  test('parses chords', () {
    expect(KeyInjector.parseChord('cmd+shift+z'), [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.shiftLeft,
      LogicalKeyboardKey.keyZ,
    ]);
    expect(KeyInjector.parseChord('enter'), [LogicalKeyboardKey.enter]);
    expect(KeyInjector.parseChord('f5'), [LogicalKeyboardKey.f5]);
    expect(KeyInjector.parseChord('cmd++'), [
      LogicalKeyboardKey.metaLeft,
      LogicalKeyboardKey.equal,
    ]);
    expect(
      () => KeyInjector.parseChord('cmd+nope'),
      throwsA(isA<KeySpecError>()),
    );
  });
}
