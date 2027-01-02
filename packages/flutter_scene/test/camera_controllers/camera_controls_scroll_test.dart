// Covers how CameraControls shares input with a scrollable around it, the
// wheel policy, the drag that yields to the scroll axis, and the interaction
// and focus hooks.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

class _RecordingController extends CameraController {
  Offset dragTotal = Offset.zero;
  double scrollTotal = 0.0;
  double scaleProduct = 1.0;
  int starts = 0;
  int ends = 0;
  final List<int> keys = [];

  @override
  void handleDragUpdate(Vector2 delta) => dragTotal += Offset(delta.x, delta.y);

  @override
  void handleScroll(double scrollDelta) => scrollTotal += scrollDelta;

  @override
  void handleScaleUpdate(double scaleFactor, Vector2 focalDelta) =>
      scaleProduct *= scaleFactor;

  @override
  void handleInteractionStart() => starts++;

  @override
  void handleInteractionEnd() => ends++;

  @override
  bool handleKey(int usage, {required bool down, bool repeat = false}) {
    if (down && !repeat) keys.add(usage);
    return true;
  }
}

Widget _inList(
  _RecordingController controller,
  ScrollController scroll, {
  WheelZoom wheelZoom = WheelZoom.always,
  bool yieldToScrollable = false,
  Axis axis = Axis.vertical,
}) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(
    data: const MediaQueryData(),
    child: ListView(
      controller: scroll,
      scrollDirection: axis,
      children: [
        SizedBox(
          width: 300,
          height: 300,
          child: CameraControls(
            controller: controller,
            wheelZoom: wheelZoom,
            yieldToScrollable: yieldToScrollable,
            child: const SizedBox.expand(),
          ),
        ),
        const SizedBox(width: 3000, height: 3000),
      ],
    ),
  ),
);

const _center = Offset(150, 150);

Future<void> _wheel(WidgetTester tester, double dy) async {
  final pointer = TestPointer(7, PointerDeviceKind.mouse);
  await tester.sendEventToBinding(pointer.hover(_center));
  await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
  await tester.pump();
}

void main() {
  group('wheel', () {
    testWidgets('by default zooms and keeps the page from scrolling', (
      tester,
    ) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inList(controller, scroll));

      await _wheel(tester, 100);
      expect(controller.scrollTotal, 100.0);
      // One event, one effect.
      expect(scroll.offset, 0.0);
    });

    testWidgets(
      'with a modifier policy scrolls the page until the key is held',
      (tester) async {
        final controller = _RecordingController();
        final scroll = ScrollController();
        addTearDown(scroll.dispose);
        await tester.pumpWidget(
          _inList(controller, scroll, wheelZoom: WheelZoom.withModifier),
        );

        await _wheel(tester, 100);
        expect(controller.scrollTotal, 0.0);
        expect(scroll.offset, 100.0);

        for (final key in [
          LogicalKeyboardKey.controlLeft,
          LogicalKeyboardKey.metaLeft,
        ]) {
          final before = controller.scrollTotal;
          await tester.sendKeyDownEvent(key);
          await _wheel(tester, 100);
          await tester.sendKeyUpEvent(key);
          expect(controller.scrollTotal, before + 100.0);
          expect(scroll.offset, 100.0);
        }
      },
    );

    testWidgets('never zooms under the never policy', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, wheelZoom: WheelZoom.never),
      );
      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await _wheel(tester, 100);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(controller.scrollTotal, 0.0);
      expect(scroll.offset, 100.0);
    });

    testWidgets('is ignored while disabled', (tester) async {
      final controller = _RecordingController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CameraControls(
            controller: controller,
            enabled: false,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await _wheel(tester, 100);
      expect(controller.scrollTotal, 0.0);
    });
  });

  group('yieldToScrollable', () {
    testWidgets('leaves a drag along the scroll axis to the list', (
      tester,
    ) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      await tester.dragFrom(_center, const Offset(0, -100));
      await tester.pump();
      expect(controller.dragTotal, Offset.zero);
      expect(scroll.offset, greaterThan(60.0));
    });

    testWidgets('takes a drag across the scroll axis', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      await tester.dragFrom(_center, const Offset(100, 0));
      await tester.pump();
      expect(controller.dragTotal.dx, greaterThan(60.0));
      expect(scroll.offset, 0.0);
    });

    testWidgets('follows the axis of a horizontal list', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(
          controller,
          scroll,
          yieldToScrollable: true,
          axis: Axis.horizontal,
        ),
      );
      await tester.dragFrom(_center, const Offset(-100, 0));
      await tester.pump();
      expect(controller.dragTotal, Offset.zero);
      expect(scroll.offset, greaterThan(60.0));

      scroll.jumpTo(0);
      await tester.dragFrom(_center, const Offset(0, 100));
      await tester.pump();
      expect(controller.dragTotal.dy, greaterThan(60.0));
      expect(scroll.offset, 0.0);
    });

    testWidgets('claims a diagonal drag by its larger part', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      // Mostly sideways.
      var gesture = await tester.startGesture(_center);
      await gesture.moveBy(const Offset(24, 16));
      await gesture.moveBy(const Offset(24, 16));
      await gesture.up();
      expect(controller.dragTotal, isNot(Offset.zero));
      expect(scroll.offset, 0.0);

      // Mostly down the page.
      controller.dragTotal = Offset.zero;
      gesture = await tester.startGesture(_center);
      await gesture.moveBy(const Offset(-16, -24));
      await gesture.moveBy(const Offset(-16, -24));
      await gesture.up();
      await tester.pump();
      expect(controller.dragTotal, Offset.zero);
      expect(scroll.offset, greaterThan(0.0));
    });

    testWidgets('takes every drag with no scrollable around it', (
      tester,
    ) async {
      final controller = _RecordingController();
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CameraControls(
            controller: controller,
            yieldToScrollable: true,
            child: const SizedBox.expand(),
          ),
        ),
      );
      await tester.dragFrom(_center, const Offset(0, 100));
      expect(controller.dragTotal.dy, greaterThan(60.0));
      await tester.dragFrom(_center, const Offset(100, 0));
      expect(controller.dragTotal.dx, greaterThan(60.0));
    });

    testWidgets('a tap is not a drag', (tester) async {
      final controller = _RecordingController();
      var taps = 0;
      await tester.pumpWidget(
        Directionality(
          textDirection: TextDirection.ltr,
          child: CameraControls(
            controller: controller,
            yieldToScrollable: true,
            child: GestureDetector(
              behavior: HitTestBehavior.opaque,
              onTap: () => taps++,
              child: const SizedBox.expand(),
            ),
          ),
        ),
      );
      await tester.tapAt(_center);
      expect(taps, 1);
      expect(controller.dragTotal, Offset.zero);
      // And the next gesture starts clean.
      await tester.dragFrom(_center, const Offset(100, 0));
      expect(controller.dragTotal.dx, greaterThan(60.0));
      expect(taps, 1);
    });

    testWidgets('two fingers pinch whatever the axis', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      final first = await tester.startGesture(
        _center - const Offset(0, 20),
        pointer: 1,
      );
      final second = await tester.startGesture(
        _center + const Offset(0, 20),
        pointer: 2,
      );
      await first.moveBy(const Offset(0, -30));
      await second.moveBy(const Offset(0, 30));
      await first.moveBy(const Offset(0, -30));
      await second.moveBy(const Offset(0, 30));
      await first.up();
      await second.up();
      await tester.pump();
      expect(controller.scaleProduct, greaterThan(1.5));
      expect(scroll.offset, 0.0);
    });
  });

  group('trackpad', () {
    testWidgets('a two-finger scroll along the axis scrolls the list', (
      tester,
    ) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomStart(_center);
      await gesture.panZoomUpdate(_center, pan: const Offset(0, -40));
      await gesture.panZoomUpdate(_center, pan: const Offset(0, -120));
      await gesture.panZoomEnd();
      await tester.pump();
      expect(scroll.offset, greaterThan(60.0));
      expect(controller.scaleProduct, 1.0);
      expect(controller.dragTotal, Offset.zero);
    });

    testWidgets('a pinch zooms and does not scroll', (tester) async {
      final controller = _RecordingController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inList(controller, scroll, yieldToScrollable: true),
      );
      final gesture = await tester.createGesture(
        kind: PointerDeviceKind.trackpad,
      );
      await gesture.panZoomStart(_center);
      await gesture.panZoomUpdate(_center, scale: 1.2);
      await gesture.panZoomUpdate(_center, scale: 1.6);
      await gesture.panZoomEnd();
      await tester.pump();
      expect(controller.scaleProduct, greaterThan(1.2));
      expect(scroll.offset, 0.0);
      expect(controller.starts, 1);
      expect(controller.ends, 1);
    });
  });

  testWidgets('without yielding the drag competes on distance, as before', (
    tester,
  ) async {
    final controller = _RecordingController();
    final scroll = ScrollController();
    addTearDown(scroll.dispose);
    await tester.pumpWidget(_inList(controller, scroll));
    await tester.dragFrom(_center, const Offset(100, 0));
    await tester.pump();
    expect(controller.dragTotal.dx, greaterThan(0.0));
    // The list's own recognizer wins a drag along its axis first.
    await tester.dragFrom(_center, const Offset(0, -100));
    await tester.pump();
    expect(scroll.offset, greaterThan(60.0));
  });

  testWidgets('reports when the user starts and stops touching', (
    tester,
  ) async {
    final controller = _RecordingController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CameraControls(
          controller: controller,
          child: const SizedBox.expand(),
        ),
      ),
    );
    final first = await tester.startGesture(_center, pointer: 1);
    expect(controller.starts, 1);
    expect(controller.ends, 0);
    // A second finger is the same interaction.
    final second = await tester.startGesture(
      _center + const Offset(40, 0),
      pointer: 2,
    );
    expect(controller.starts, 1);
    await first.up();
    expect(controller.ends, 0);
    await second.up();
    expect(controller.ends, 1);

    final cancelled = await tester.startGesture(_center, pointer: 3);
    expect(controller.starts, 2);
    await cancelled.cancel();
    expect(controller.ends, 2);
  });

  testWidgets('ends the interaction when removed mid-touch', (tester) async {
    final controller = _RecordingController();
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CameraControls(
          controller: controller,
          child: const SizedBox.expand(),
        ),
      ),
    );
    final gesture = await tester.startGesture(_center);
    expect(controller.starts, 1);
    await tester.pumpWidget(const SizedBox());
    expect(controller.ends, 1);
    await gesture.up();
    expect(controller.ends, 1);
  });

  testWidgets('takes keys through a focus node it is given', (tester) async {
    final controller = _RecordingController();
    final focus = FocusNode();
    addTearDown(focus.dispose);
    await tester.pumpWidget(
      Directionality(
        textDirection: TextDirection.ltr,
        child: CameraControls(
          controller: controller,
          autofocus: false,
          focusNode: focus,
          child: const SizedBox.expand(),
        ),
      ),
    );
    await tester.pump();
    expect(focus.hasFocus, isFalse);
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(controller.keys, isEmpty);

    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
    expect(controller.keys, [PhysicalKeyboardKey.arrowLeft.usbHidUsage]);
  });
}
