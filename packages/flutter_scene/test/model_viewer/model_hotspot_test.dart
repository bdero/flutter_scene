// Covers hotspot placement, the projection into the view, hiding behind the
// camera and outside the view, the facing fade, and the widgets laid over a
// viewer.

import 'dart:math' as math;

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_hotspot.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'support.dart';

const _viewSize = Size(400, 300);

void main() {
  group('ModelHotspot.facingOpacity', () {
    test('is one facing the camera and zero facing away', () {
      expect(ModelHotspot.facingOpacity(1.0), 1.0);
      expect(ModelHotspot.facingOpacity(0.5), 1.0);
      expect(ModelHotspot.facingOpacity(-0.5), 0.0);
      expect(ModelHotspot.facingOpacity(-1.0), 0.0);
    });

    test('steps smoothly across a short band around edge-on', () {
      expect(ModelHotspot.facingBand, 0.1);
      expect(ModelHotspot.facingOpacity(0.1), 1.0);
      expect(ModelHotspot.facingOpacity(-0.1), 0.0);
      expect(ModelHotspot.facingOpacity(0.0), closeTo(0.5, 1e-12));
      // Smoothstep of three quarters and of one quarter.
      expect(ModelHotspot.facingOpacity(0.05), closeTo(0.84375, 1e-12));
      expect(ModelHotspot.facingOpacity(-0.05), closeTo(0.15625, 1e-12));
      var previous = 0.0;
      for (var facing = -0.1; facing <= 0.1; facing += 0.01) {
        final opacity = ModelHotspot.facingOpacity(facing);
        expect(opacity, greaterThanOrEqualTo(previous));
        previous = opacity;
      }
    });
  });

  group('ModelHotspotPlacement.project', () {
    // On +Z looking at the origin, as the viewer's front view does.
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 5),
      target: Vector3.zero(),
      fovRadiansY: math.pi / 3,
    );

    ModelHotspotPlacement place(Vector3 position, {Vector3? normal}) =>
        ModelHotspotPlacement.project(
          camera: camera,
          viewSize: _viewSize,
          worldPosition: position,
          worldNormal: normal,
        );

    test('puts the target at the center of the view', () {
      final placement = place(Vector3.zero());
      expect(placement.isVisible, isTrue);
      expect(placement.opacity, 1.0);
      expect(placement.position!.dx, closeTo(200, 1e-3));
      expect(placement.position!.dy, closeTo(150, 1e-3));
    });

    test('maps world right and up to screen right and up', () {
      final right = place(Vector3(1, 0, 0)).position!;
      final up = place(Vector3(0, 1, 0)).position!;
      // One unit at distance 5 under a 60 degree lens, in a 300 pixel view.
      final pixels = 150 / (5 * math.tan(math.pi / 6));
      expect(right.dx, closeTo(200 + pixels, 1e-2));
      expect(right.dy, closeTo(150, 1e-3));
      expect(up.dx, closeTo(200, 1e-3));
      expect(up.dy, closeTo(150 - pixels, 1e-2));
    });

    test('hides a point behind the camera', () {
      expect(place(Vector3(0, 0, 6)).isVisible, isFalse);
      expect(place(Vector3(0, 0, 6)).position, isNull);
      expect(place(Vector3(0, 0, 5)).isVisible, isFalse);
      expect(place(Vector3(0.3, 0.2, 40)), ModelHotspotPlacement.hidden);
    });

    test('hides a point outside the view', () {
      expect(place(Vector3(50, 0, 0)).isVisible, isFalse);
      expect(place(Vector3(-50, 0, 0)).isVisible, isFalse);
      expect(place(Vector3(0, 50, 0)).isVisible, isFalse);
      expect(place(Vector3(0, -50, 0)).isVisible, isFalse);
    });

    test('fades by the angle between the normal and the eye', () {
      expect(place(Vector3.zero(), normal: Vector3(0, 0, 1)).opacity, 1.0);
      // Edge-on is half way through the band.
      final edgeOn = place(Vector3.zero(), normal: Vector3(1, 0, 0));
      expect(edgeOn.opacity, closeTo(0.5, 1e-9));
      expect(edgeOn.isVisible, isTrue);
      // Turned away, it is gone.
      final away = place(Vector3.zero(), normal: Vector3(0, 0, -1));
      expect(away.isVisible, isFalse);
      // Just inside the band.
      final angle = math.acos(0.05);
      final grazing = place(
        Vector3.zero(),
        normal: Vector3(math.sin(angle), 0, math.cos(angle)),
      );
      expect(grazing.opacity, closeTo(0.84375, 1e-4));
    });

    test('the normal need not be unit length', () {
      final placement = place(Vector3.zero(), normal: Vector3(0, 0, 25));
      expect(placement.opacity, 1.0);
    });

    test('an empty view hides everything', () {
      final placement = ModelHotspotPlacement.project(
        camera: camera,
        viewSize: Size.zero,
        worldPosition: Vector3.zero(),
      );
      expect(placement.isVisible, isFalse);
    });
  });

  group('over a viewer', () {
    useHeadlessViewer();

    // A 2 unit cube seen from the front, level.
    const front = ModelView(azimuth: 0.0, polar: 0.0);

    testWidgets('pins each child to its point', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(
              position: Vector3(0, 0, 1),
              normal: Vector3(0, 0, 1),
              child: const SizedBox(
                width: 20,
                height: 10,
                child: Text('front'),
              ),
            ),
            ModelHotspot(
              position: Vector3(0.5, 0, 1),
              alignment: Alignment.topLeft,
              child: const SizedBox(width: 20, height: 10, child: Text('side')),
            ),
            ModelHotspot(
              position: Vector3(0, 0, -1),
              normal: Vector3(0, 0, -1),
              child: const SizedBox(width: 20, height: 10, child: Text('back')),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);

      expect(tester.getCenter(find.text('front')).dx, closeTo(200, 0.5));
      expect(tester.getCenter(find.text('front')).dy, closeTo(150, 0.5));
      // Aligned by its top left corner, to the right of center.
      final side = tester.getTopLeft(find.text('side'));
      expect(side.dx, greaterThan(210));
      expect(side.dy, closeTo(150, 0.5));
      // Facing away, the back hotspot is not drawn and takes no input.
      expect(find.text('front').hitTestable(), findsOneWidget);
      expect(find.text('back').hitTestable(), findsNothing);
    });

    testWidgets('follows the camera, and swaps sides with it', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(
              position: Vector3(1, 0, 1),
              normal: Vector3(0, 0, 1),
              child: const Text('front'),
            ),
            ModelHotspot(
              position: Vector3(0, 0, -1),
              normal: Vector3(0, 0, -1),
              child: const Text('back'),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);
      final before = tester.getCenter(find.text('front'));
      expect(before.dx, greaterThan(200));

      controller.jumpTo(const ModelView(azimuth: 0.4, polar: 0.0));
      await pumpUntilIdle(tester);
      // The eye moved toward +X, so the point slid left in the view.
      expect(tester.getCenter(find.text('front')).dx, lessThan(before.dx));

      controller.jumpTo(const ModelView(azimuth: math.pi, polar: 0.0));
      await pumpUntilIdle(tester);
      expect(find.text('front').hitTestable(), findsNothing);
      expect(find.text('back').hitTestable(), findsOneWidget);
      expect(tester.getCenter(find.text('back')).dx, closeTo(200, 0.5));
    });

    testWidgets('follows a named node of the model', (tester) async {
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(position: Vector3.zero(), child: const Text('root')),
            ModelHotspot(
              position: Vector3.zero(),
              nodeName: 'part',
              child: const Text('part'),
            ),
            ModelHotspot(
              position: Vector3.zero(),
              nodeName: 'no such node',
              child: const Text('fallback'),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);
      final root = tester.getCenter(find.text('root'));
      final part = tester.getCenter(find.text('part'));
      // The part node sits one unit along +X.
      expect(part.dx, greaterThan(root.dx + 10));
      expect(part.dy, closeTo(root.dy, 0.5));
      expect(tester.getCenter(find.text('fallback')), root);

      // Moving the node moves its hotspot on the next frame drawn.
      final node = controller.model!.getChildByName('part')!;
      node.localTransform = node.localTransform.clone()
        ..setTranslationRaw(-1.0, 0.0, 0.0);
      await tester.pump(const Duration(milliseconds: 16));
      await pumpUntilIdle(tester);
      expect(tester.getCenter(find.text('part')).dx, lessThan(root.dx - 10));
    });

    testWidgets('a tap flies to the hotspot view and calls onTap', (
      tester,
    ) async {
      final controller = ModelViewerController();
      var taps = 0;
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(
              position: Vector3(0, 0, 1),
              view: const ModelView(azimuth: 0.8, polar: 0.3),
              onTap: () => taps++,
              child: const SizedBox(width: 30, height: 30, child: Text('go')),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);

      await tester.tap(find.text('go'));
      expect(taps, 1);
      await pumpUntilIdle(tester);
      expect(controller.view.azimuth, closeTo(0.8, 1e-3));
      expect(controller.view.polar, closeTo(0.3, 1e-3));
    });

    testWidgets('a drag that starts on a hotspot still orbits', (tester) async {
      final controller = ModelViewerController();
      var taps = 0;
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(
              position: Vector3(0, 0, 1),
              onTap: () => taps++,
              child: const SizedBox(width: 30, height: 30, child: Text('go')),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);

      await tester.drag(find.text('go'), const Offset(100, 0));
      await pumpUntilIdle(tester);
      expect(taps, 0);
      expect(controller.view.azimuth, lessThan(-0.3));
    });

    testWidgets('a hidden hotspot leaves the focus order', (tester) async {
      final controller = ModelViewerController();
      final focus = FocusNode();
      addTearDown(focus.dispose);
      await pumpViewer(
        tester,
        ModelViewer(
          source: FakeModelSource(),
          controller: controller,
          initialView: front,
          hotspots: [
            ModelHotspot(
              position: Vector3(0, 0, 1),
              normal: Vector3(0, 0, 1),
              child: Focus(focusNode: focus, child: const Text('focusable')),
            ),
          ],
        ),
      );
      await settleLoad(tester);
      await pumpUntilIdle(tester);
      expect(focus.canRequestFocus, isTrue);

      controller.jumpTo(const ModelView(azimuth: math.pi, polar: 0.0));
      await pumpUntilIdle(tester);
      await tester.pump();
      expect(focus.canRequestFocus, isFalse);
    });

    testWidgets('changing the hotspots draws them', (tester) async {
      final controller = ModelViewerController();
      final source = FakeModelSource();
      Widget build(List<ModelHotspot> hotspots) => ModelViewer(
        key: const ValueKey('viewer'),
        source: source,
        controller: controller,
        initialView: front,
        hotspots: hotspots,
      );
      await pumpViewer(tester, build(const []));
      await settleLoad(tester);
      await pumpUntilIdle(tester);
      expect(find.text('late'), findsNothing);

      await pumpViewer(
        tester,
        build([
          ModelHotspot(position: Vector3(0, 0, 1), child: const Text('late')),
        ]),
      );
      await pumpUntilIdle(tester);
      expect(find.text('late').hitTestable(), findsOneWidget);
      expect(tester.getCenter(find.text('late')).dx, closeTo(200, 0.5));
      expect(tester.binding.hasScheduledFrame, isFalse);
    });
  });
}
