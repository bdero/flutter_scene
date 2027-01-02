// Covers the hotspot widgets laid over a viewer.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart' show Aabb3, Vector3;

import 'support.dart';

/// A 2 unit square facing +Z that a ray can hit.
class _Wall extends FakeGeometry {
  _Wall() : super(Aabb3.minMax(Vector3(-1, -1, 0), Vector3(1, 1, 0)));

  @override
  get cpuMeshData => (
    vertices: null,
    positions: Float32List.fromList([
      -1, -1, 0, 1, -1, 0, 1, 1, 0, //
      -1, -1, 0, 1, 1, 0, -1, 1, 0, //
    ]),
    texCoords: null,
    indices: null,
    indexType: gpu.IndexType.int16,
    vertexCount: 6,
    indexCount: 0,
  );
}

void main() {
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

    testWidgets('occlude hides one behind the model', (tester) async {
      Future<void> show({required bool occlude}) async {
        // Apart in the view, so no label covers another.
        ModelHotspot at(String name, double x, double z) => ModelHotspot(
          position: Vector3(x, 0, z),
          occlude: occlude,
          child: SizedBox(width: 20, height: 10, child: Text(name)),
        );
        final controller = ModelViewerController();
        await pumpViewer(
          tester,
          ModelViewer(
            key: ValueKey(occlude),
            source: FakeModelSource(),
            controller: controller,
            initialView: front,
            hotspots: [at('front', -0.6, 1), at('back', 0.6, -1)],
          ),
        );
        await settleLoad(tester);
        // The fake model has no triangles for a ray to hit, so a real wall
        // stands across the middle of it.
        controller.model!.add(Node(mesh: Mesh(_Wall(), FakeMaterial('wall'))));
        await pumpUntilIdle(tester);
        await tester.pump(const Duration(milliseconds: 200));
      }

      await show(occlude: false);
      expect(find.text('back').hitTestable(), findsOneWidget);
      await show(occlude: true);
      expect(find.text('front').hitTestable(), findsOneWidget);
      expect(find.text('back').hitTestable(), findsNothing);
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
