// Covers ModelViewerController.capture, what it returns, at what size, and
// when it refuses.

import 'dart:ui' as ui;

import 'package:flutter/widgets.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_hotspot.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_viewer.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:vector_math/vector_math.dart' show Vector3;

import 'support.dart';

const _hotspotKey = ValueKey('hotspot');

void main() {
  useHeadlessViewer();

  testWidgets('returns the viewer at the asked pixel ratio', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        backgroundColor: const Color(0xFF2040C0),
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);

    final pending = controller.capture(pixelRatio: 2.0);
    await tester.pump();
    final image = (await tester.runAsync(() => pending))!;
    addTearDown(image.dispose);
    expect(image.width, 800);
    expect(image.height, 600);

    // Nothing is drawn with no GPU, so the still is the background alone.
    final bytes = (await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    final center = (300 * 800 + 400) * 4;
    expect(bytes.getUint8(center), 0x20);
    expect(bytes.getUint8(center + 1), 0x40);
    expect(bytes.getUint8(center + 2), 0xC0);
    expect(bytes.getUint8(center + 3), 0xFF);
    await pumpUntilIdle(tester);
  });

  testWidgets('defaults to the display pixel ratio', (tester) async {
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.resetDevicePixelRatio);
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
      size: const Size(200, 100),
    );
    await settleLoad(tester);

    final pending = controller.capture();
    await tester.pump();
    final image = (await tester.runAsync(() => pending))!;
    addTearDown(image.dispose);
    expect(image.width, 300);
    expect(image.height, 150);
    await pumpUntilIdle(tester);
  });

  testWidgets('leaves the hotspots out', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        backgroundColor: const Color(0xFF000000),
        hotspots: [
          ModelHotspot(
            position: Vector3(0, 0, 1),
            child: const ColoredBox(
              key: _hotspotKey,
              color: Color(0xFFFFFFFF),
              child: SizedBox(width: 40, height: 40),
            ),
          ),
        ],
      ),
    );
    await settleLoad(tester);
    await pumpUntilIdle(tester);
    expect(find.byKey(_hotspotKey).hitTestable(), findsOneWidget);

    final pending = controller.capture(pixelRatio: 1.0);
    await tester.pump();
    final image = (await tester.runAsync(() => pending))!;
    addTearDown(image.dispose);
    final bytes = (await tester.runAsync(
      () => image.toByteData(format: ui.ImageByteFormat.rawRgba),
    ))!;
    for (var i = 0; i < bytes.lengthInBytes; i += 4) {
      if (bytes.getUint8(i) != 0) fail('a hotspot pixel at ${i ~/ 4}');
    }
    await pumpUntilIdle(tester);
  });

  testWidgets('refuses before the model has loaded', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(failures: 1),
        controller: controller,
        errorBuilder: (context, error, retry) => const SizedBox(),
      ),
    );
    await settleLoad(tester);
    await expectLater(controller.capture(), throwsStateError);
  });

  testWidgets('refuses while the viewer is not painted', (tester) async {
    final controller = ModelViewerController();
    final source = FakeModelSource();
    Widget build({required bool offstage}) => Directionality(
      textDirection: TextDirection.ltr,
      child: Offstage(
        offstage: offstage,
        child: ModelViewer(
          key: const ValueKey('viewer'),
          source: source,
          controller: controller,
        ),
      ),
    );
    await tester.pumpWidget(build(offstage: false));
    await settleLoad(tester);
    await tester.pumpWidget(build(offstage: true));
    await pumpUntilIdle(tester);

    Object? error;
    controller.capture().then<void>((image) => image.dispose()).catchError((
      Object caught,
    ) {
      error = caught;
    });
    await tester.pump();
    await tester.pump();
    expect(error, isStateError);
  });
}
