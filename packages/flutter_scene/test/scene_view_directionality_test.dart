// A scene fills its box in either reading direction, so the engine's views
// need no Directionality above them. Without one, a directional alignment
// asserts in debug and throws from layout in release.

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';

import 'model_viewer/support.dart';

void main() {
  useHeadlessViewer();

  testWidgets('a SceneView lays out with no Directionality', (tester) async {
    final scene = Scene();
    await tester.pumpWidget(SceneView(scene, autoTick: false));
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(SceneView)), const Size(800, 600));
    await tester.pumpWidget(const SizedBox());
    scene.dispose();
  });

  testWidgets('the widget input overlay needs no Directionality', (
    tester,
  ) async {
    final scene = Scene();
    await tester.pumpWidget(
      SceneView(scene, autoTick: false, debugWidgetInput: true),
    );
    expect(tester.takeException(), isNull);
    expect(find.text('no hit'), findsOneWidget);
    await tester.pumpWidget(const SizedBox());
    scene.dispose();
  });

  testWidgets('a ModelViewer lays out with no Directionality', (tester) async {
    await tester.pumpWidget(ModelViewer(source: FakeModelSource()));
    await settleLoad(tester);
    expect(tester.takeException(), isNull);
    expect(tester.getSize(find.byType(ModelViewer)), const Size(800, 600));
    await tester.pumpWidget(const SizedBox());
  });
}
