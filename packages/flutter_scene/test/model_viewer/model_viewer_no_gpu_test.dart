// Covers a ModelViewer where the engine cannot start. The failure reaches
// the error builder like a failed load does.

import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/widgets.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_viewer.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/gpu_available.dart';
import 'support.dart';

void main() {
  final hasGpu = gpuAvailable();

  testWidgets('reports a missing GPU context as a failed load', (tester) async {
    // A browser has a context whose shaders this run does not serve, which
    // loads forever in place of failing.
    if (kIsWeb || hasGpu) {
      markTestSkipped('Needs a run with no GPU context');
      return;
    }
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        placeholderBuilder: (context, progress) => const Text('placeholder'),
        errorBuilder: (context, error, retry) => const Text('no engine'),
      ),
    );
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.failed);
    expect(controller.error, isNotNull);
    expect(find.text('no engine'), findsOneWidget);
    expect(find.text('placeholder'), findsNothing);

    controller.retry();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.failed);
    expect(find.text('no engine'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
