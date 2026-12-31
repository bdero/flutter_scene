// Covers how a ModelViewer shares pointer input with the page around it. A
// drag along the page's scroll axis scrolls, a drag across it orbits, and the
// wheel zooms only when the policy says so.

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/camera_controls.dart' show WheelZoom;
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_view.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_viewer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support.dart';

const _initial = ModelView(azimuth: 0.0, polar: 0.0);

Widget _page(Widget child) => Directionality(
  textDirection: TextDirection.ltr,
  child: MediaQuery(data: const MediaQueryData(), child: child),
);

Widget _inVerticalList(
  ModelViewerController controller,
  ScrollController scroll, {
  ModelViewerInteraction interaction = const ModelViewerInteraction(),
}) => _page(
  ListView(
    controller: scroll,
    children: [
      SizedBox(
        height: 300,
        child: ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: _initial,
          interaction: interaction,
        ),
      ),
      const SizedBox(height: 3000),
    ],
  ),
);

// The center of the viewer in the 800 by 600 test view.
const _center = Offset(400, 150);

void main() {
  useHeadlessViewer();

  group('inside a vertical ListView', () {
    testWidgets('a vertical drag scrolls the list and does not orbit', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);

      await tester.dragFrom(_center, const Offset(0, -120));
      await pumpUntilIdle(tester);
      expect(scroll.offset, greaterThan(80.0));
      expect(controller.view.azimuth, 0.0);
      expect(controller.view.polar, 0.0);
    });

    testWidgets('a horizontal drag orbits and does not scroll', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);

      await tester.dragFrom(_center, const Offset(120, 0));
      await pumpUntilIdle(tester);
      expect(scroll.offset, 0.0);
      expect(controller.view.azimuth, lessThan(-0.5));
    });

    testWidgets('the first movement decides the whole gesture', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);

      // Sideways first, then mostly down. It stays an orbit.
      final gesture = await tester.startGesture(_center);
      await gesture.moveBy(const Offset(30, 4));
      await gesture.moveBy(const Offset(10, 150));
      await gesture.up();
      await pumpUntilIdle(tester);
      expect(scroll.offset, 0.0);
      expect(controller.view.azimuth, lessThan(0.0));
      expect(controller.view.polar, isNot(0.0));
    });

    testWidgets('a second finger zooms and does not scroll', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);
      // Zoomed out first, so a spread has room to zoom in.
      controller.jumpTo(
        ModelView(
          azimuth: 0.0,
          polar: 0.0,
          distance: controller.view.distance! * 1.8,
        ),
      );
      await pumpUntilIdle(tester);
      final before = controller.view.distance!;

      final first = await tester.startGesture(
        _center - const Offset(0, 20),
        pointer: 1,
      );
      final second = await tester.startGesture(
        _center + const Offset(0, 20),
        pointer: 2,
      );
      // Apart along the scroll axis, which one finger would have yielded.
      await first.moveBy(const Offset(0, -40));
      await second.moveBy(const Offset(0, 40));
      await first.moveBy(const Offset(0, -40));
      await second.moveBy(const Offset(0, 40));
      await first.up();
      await second.up();
      await pumpUntilIdle(tester);
      expect(scroll.offset, 0.0);
      expect(controller.view.distance!, lessThan(before));
    });

    testWidgets('a mouse drag orbits in any direction', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);

      // A list does not scroll by mouse drag, so nothing is yielded to.
      await tester.dragFrom(
        _center,
        const Offset(0, 100),
        kind: PointerDeviceKind.mouse,
      );
      await pumpUntilIdle(tester);
      expect(scroll.offset, 0.0);
      expect(controller.view.polar, isNot(0.0));
    });

    testWidgets('with yielding off the drag competes on distance', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inVerticalList(
          controller,
          scroll,
          interaction: const ModelViewerInteraction(yieldToScrollable: false),
        ),
      );
      await settleLoad(tester);

      await tester.dragFrom(_center, const Offset(120, 0));
      await pumpUntilIdle(tester);
      expect(scroll.offset, 0.0);
      expect(controller.view.azimuth, lessThan(0.0));
    });

    testWidgets('a list with nothing to scroll is not yielded to', (
      tester,
    ) async {
      final controller = ModelViewerController();
      await tester.pumpWidget(
        _page(
          ListView(
            // Not the primary scroll view, which takes drags even when its
            // content fits.
            primary: false,
            children: [
              SizedBox(
                height: 300,
                child: ModelViewer(
                  source: FakeModelSource(),
                  controller: controller,
                  initialView: _initial,
                ),
              ),
            ],
          ),
        ),
      );
      await settleLoad(tester);

      await tester.dragFrom(_center, const Offset(0, 100));
      await pumpUntilIdle(tester);
      expect(controller.view.polar, isNot(0.0));
    });
  });

  group('inside a horizontal PageView', () {
    Widget build(ModelViewerController controller, PageController pages) =>
        _page(
          PageView(
            controller: pages,
            children: [
              ModelViewer(
                source: FakeModelSource(),
                controller: controller,
                initialView: _initial,
              ),
              const SizedBox.expand(),
            ],
          ),
        );

    testWidgets('a horizontal drag turns the page and does not orbit', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final pages = PageController();
      addTearDown(pages.dispose);
      await tester.pumpWidget(build(controller, pages));
      await settleLoad(tester);

      final gesture = await tester.startGesture(const Offset(600, 300));
      await gesture.moveBy(const Offset(-30, 0));
      await gesture.moveBy(const Offset(-200, 0));
      await tester.pump();
      expect(pages.offset, greaterThan(150.0));
      expect(controller.view.azimuth, 0.0);
      await gesture.up();
      await tester.pumpAndSettle();
    });

    testWidgets('a vertical drag orbits and does not turn the page', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final pages = PageController();
      addTearDown(pages.dispose);
      await tester.pumpWidget(build(controller, pages));
      await settleLoad(tester);

      await tester.dragFrom(const Offset(400, 300), const Offset(0, 150));
      await pumpUntilIdle(tester);
      expect(pages.offset, 0.0);
      expect(controller.view.polar, lessThan(-0.3));
      expect(controller.view.azimuth, closeTo(0.0, 1e-9));
    });
  });

  group('with no enclosing scrollable', () {
    testWidgets('every drag orbits', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: _initial,
        ),
      );
      await settleLoad(tester);

      await tester.dragFrom(const Offset(200, 150), const Offset(0, 100));
      await pumpUntilIdle(tester);
      expect(controller.view.polar, lessThan(-0.3));

      await tester.dragFrom(const Offset(200, 150), const Offset(100, 0));
      await pumpUntilIdle(tester);
      expect(controller.view.azimuth, lessThan(-0.3));
    });

    testWidgets('a drag does nothing with orbit off', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: _initial,
          interaction: const ModelViewerInteraction(orbit: false),
        ),
      );
      await settleLoad(tester);
      await tester.dragFrom(const Offset(200, 150), const Offset(100, 60));
      await pumpUntilIdle(tester);
      expect(controller.view.azimuth, 0.0);
      expect(controller.view.polar, 0.0);
    });

    testWidgets('the orbit stays inside its limits', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: _initial,
          interaction: const ModelViewerInteraction(
            minAzimuth: -0.2,
            maxAzimuth: 0.2,
            minPolar: 0.0,
            maxPolar: 0.3,
          ),
        ),
      );
      await settleLoad(tester);
      await tester.dragFrom(const Offset(200, 150), const Offset(180, 140));
      await pumpUntilIdle(tester);
      expect(controller.view.azimuth, closeTo(-0.2, 1e-3));
      expect(controller.view.polar, closeTo(0.0, 1e-3));
    });
  });

  group('wheel', () {
    Future<void> scrollWheel(WidgetTester tester, double dy) async {
      final pointer = TestPointer(9, PointerDeviceKind.mouse);
      await tester.sendEventToBinding(pointer.hover(_center));
      await tester.sendEventToBinding(pointer.scroll(Offset(0, dy)));
      await pumpUntilIdle(tester);
    }

    testWidgets('with no modifier it scrolls the page and does not zoom', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);
      final distance = controller.view.distance;

      await scrollWheel(tester, 120);
      expect(scroll.offset, 120.0);
      expect(controller.view.distance, distance);
    });

    testWidgets('with a modifier it zooms and does not scroll the page', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(_inVerticalList(controller, scroll));
      await settleLoad(tester);
      final distance = controller.view.distance!;

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await scrollWheel(tester, 120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(scroll.offset, 0.0);
      expect(controller.view.distance!, greaterThan(distance));
    });

    testWidgets('always zooms under the always policy', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inVerticalList(
          controller,
          scroll,
          interaction: const ModelViewerInteraction(
            wheelZoom: WheelZoom.always,
          ),
        ),
      );
      await settleLoad(tester);
      final distance = controller.view.distance!;

      await scrollWheel(tester, 120);
      expect(scroll.offset, 0.0);
      expect(controller.view.distance!, greaterThan(distance));
    });

    testWidgets('never zooms under the never policy, modifier or not', (
      tester,
    ) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inVerticalList(
          controller,
          scroll,
          interaction: const ModelViewerInteraction(wheelZoom: WheelZoom.never),
        ),
      );
      await settleLoad(tester);
      final distance = controller.view.distance;

      await tester.sendKeyDownEvent(LogicalKeyboardKey.controlLeft);
      await scrollWheel(tester, 120);
      await tester.sendKeyUpEvent(LogicalKeyboardKey.controlLeft);
      expect(scroll.offset, 120.0);
      expect(controller.view.distance, distance);
    });

    testWidgets('scrolls the page when zoom is off', (tester) async {
      final controller = ModelViewerController();
      final scroll = ScrollController();
      addTearDown(scroll.dispose);
      await tester.pumpWidget(
        _inVerticalList(
          controller,
          scroll,
          interaction: const ModelViewerInteraction(
            zoom: false,
            wheelZoom: WheelZoom.always,
          ),
        ),
      );
      await settleLoad(tester);
      await scrollWheel(tester, 120);
      expect(scroll.offset, 120.0);
    });
  });
}
