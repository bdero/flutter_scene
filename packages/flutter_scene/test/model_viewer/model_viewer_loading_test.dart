// Covers a ModelViewer's load, the states its controller reports, the
// placeholder and error builders, retry, and what the loaded model offers.

import 'dart:async';
import 'dart:typed_data';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

import 'support.dart';

void main() {
  useHeadlessViewer();

  testWidgets('reports loading, progress, then ready', (tester) async {
    final gate = Completer<void>();
    final source = FakeModelSource(gate: gate);
    final controller = ModelViewerController();
    final statuses = <ModelViewerStatus>[];
    controller.addListener(() {
      if (statuses.isEmpty || statuses.last != controller.status) {
        statuses.add(controller.status);
      }
    });
    Node? loaded;
    var loads = 0;

    await pumpViewer(
      tester,
      ModelViewer(
        source: source,
        controller: controller,
        placeholderBuilder: (context, progress) =>
            Text('loading ${progress ?? 'unknown'}'),
        onLoaded: (model) {
          loaded = model;
          loads++;
        },
      ),
    );
    expect(controller.isAttached, isTrue);
    expect(controller.status, ModelViewerStatus.loading);
    expect(controller.progress, isNull);
    expect(controller.model, isNull);
    expect(controller.variants, isEmpty);
    expect(controller.animations, isEmpty);
    expect(find.text('loading unknown'), findsOneWidget);

    source.progress.value = 0.25;
    await tester.pump();
    expect(controller.progress, 0.25);
    expect(find.text('loading 0.25'), findsOneWidget);

    source.progress.value = 0.75;
    await tester.pump();
    expect(find.text('loading 0.75'), findsOneWidget);
    expect(loads, 0);

    gate.complete();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(controller.error, isNull);
    expect(statuses, [ModelViewerStatus.loading, ModelViewerStatus.ready]);
    expect(loads, 1);
    expect(loaded, same(controller.model));
    expect(controller.model!.name, 'root');
    expect(controller.variants, ['red', 'blue']);
    expect(controller.animations, ['Spin', 'Wave']);
    // The placeholder is gone once the model has been drawn.
    expect(find.textContaining('loading'), findsNothing);
    expect(find.byType(SceneView), findsOneWidget);
  });

  testWidgets('the placeholder outlasts the load by the first frame only', (
    tester,
  ) async {
    final gate = Completer<void>();
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(gate: gate),
        controller: controller,
        placeholderBuilder: (context, progress) => const Text('placeholder'),
      ),
    );
    await tester.pump();
    expect(find.byType(SceneView), findsNothing);

    gate.complete();
    await tester.pump();
    expect(controller.status, ModelViewerStatus.ready);
    // The model's first frame is built behind the placeholder.
    await tester.pump();
    expect(find.byType(SceneView), findsOneWidget);
    expect(find.text('placeholder'), findsOneWidget);
    await tester.pump();
    expect(find.text('placeholder'), findsNothing);
  });

  testWidgets('a source with no progress reports null', (tester) async {
    final gate = Completer<void>();
    final controller = ModelViewerController();
    double? seen = -1;
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(gate: gate, withProgress: false),
        controller: controller,
        placeholderBuilder: (context, progress) {
          seen = progress;
          return const SizedBox();
        },
      ),
    );
    await tester.pump();
    expect(seen, isNull);
    gate.complete();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
  });

  testWidgets('a failed load shows the error builder, and retry reloads', (
    tester,
  ) async {
    final source = FakeModelSource(failures: 1);
    final controller = ModelViewerController();
    VoidCallback? retry;
    await pumpViewer(
      tester,
      ModelViewer(
        source: source,
        controller: controller,
        placeholderBuilder: (context, progress) => const Text('placeholder'),
        errorBuilder: (context, error, onRetry) {
          retry = onRetry;
          return Text('failed: $error');
        },
      ),
    );
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.failed);
    expect(controller.error, isStateError);
    expect(controller.model, isNull);
    expect(find.textContaining('failed: Bad state'), findsOneWidget);
    expect(find.text('placeholder'), findsNothing);
    expect(source.imports, 1);

    retry!();
    expect(controller.status, ModelViewerStatus.loading);
    expect(controller.error, isNull);
    await tester.pump();
    expect(find.text('placeholder'), findsOneWidget);
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(source.imports, 2);
    expect(find.textContaining('failed'), findsNothing);
    expect(find.text('placeholder'), findsNothing);
  });

  testWidgets('the controller retries too, and only after a failure', (
    tester,
  ) async {
    final source = FakeModelSource(failures: 2);
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: source,
        controller: controller,
        errorBuilder: (context, error, retry) => const Text('failed'),
      ),
    );
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.failed);

    controller.retry();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.failed);
    expect(source.imports, 2);

    controller.retry();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(source.imports, 3);

    controller.retry();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(source.imports, 3);
  });

  group('while the engine starts', () {
    // Made inside the test, so it completes on the test's own clock.
    Completer<void> holdEngine() {
      final engine = Completer<void>();
      ModelViewer.debugEngineWait = () => engine.future;
      addTearDown(() => ModelViewer.debugEngineWait = () async {});
      return engine;
    }

    testWidgets('the model loads once the engine is ready', (tester) async {
      final engine = holdEngine();
      final source = FakeModelSource();
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: source,
          controller: controller,
          placeholderBuilder: (context, progress) => const Text('placeholder'),
        ),
      );
      await settleLoad(tester);
      // Nothing is imported before the shaders a model needs are in.
      expect(source.imports, 0);
      expect(controller.status, ModelViewerStatus.loading);
      expect(find.text('placeholder'), findsOneWidget);

      engine.complete();
      await settleLoad(tester);
      expect(source.imports, 1);
      expect(controller.status, ModelViewerStatus.ready);
      expect(find.text('placeholder'), findsNothing);

      // Progress is followed for a load that starts this late too.
      final gate = Completer<void>();
      final late = FakeModelSource(gate: gate);
      await pumpViewer(
        tester,
        ModelViewer(source: late, controller: controller),
      );
      await tester.pump();
      late.progress.value = 0.5;
      await tester.pump();
      expect(controller.progress, 0.5);
      gate.complete();
      await settleLoad(tester);
    });

    testWidgets('an engine that fails to start fails the load, and retry '
        'starts it again', (tester) async {
      final engine = holdEngine();
      final source = FakeModelSource();
      final controller = ModelViewerController();
      await pumpViewer(
        tester,
        ModelViewer(
          source: source,
          controller: controller,
          errorBuilder: (context, error, retry) => Text('failed: $error'),
        ),
      );
      engine.completeError(StateError('no shaders'));
      await settleLoad(tester);
      expect(controller.status, ModelViewerStatus.failed);
      expect(controller.error, isStateError);
      expect(find.textContaining('no shaders'), findsOneWidget);
      expect(source.imports, 0);

      ModelViewer.debugEngineWait = () async {};
      controller.retry();
      await settleLoad(tester);
      expect(controller.status, ModelViewerStatus.ready);
      expect(source.imports, 1);
    });
  });

  testWidgets('with no error builder the failure is reported', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(failures: 1),
        controller: controller,
        placeholderBuilder: (context, progress) => const Text('placeholder'),
      ),
    );
    await settleLoad(tester);
    expect(tester.takeException(), isStateError);
    expect(controller.status, ModelViewerStatus.failed);
    expect(find.text('placeholder'), findsOneWidget);
  });

  testWidgets('a new source loads and frames a new model', (tester) async {
    final controller = ModelViewerController();
    var loads = 0;
    Widget build(SceneModelSource source) => ModelViewer(
      key: const ValueKey('viewer'),
      source: source,
      controller: controller,
      onLoaded: (_) => loads++,
    );
    await pumpViewer(tester, build(FakeModelSource(size: Vector3.all(2.0))));
    await settleLoad(tester);
    final small = controller.view.distance!;
    final first = controller.model;

    // The same key keeps the model.
    await pumpViewer(tester, build(FakeModelSource(key: 'kept')));
    await settleLoad(tester);
    final kept = controller.model;
    await pumpViewer(tester, build(FakeModelSource(key: 'kept')));
    await settleLoad(tester);
    expect(controller.model, same(kept));
    expect(kept, isNot(same(first)));
    expect(loads, 2);

    final gate = Completer<void>();
    await pumpViewer(
      tester,
      build(FakeModelSource(size: Vector3.all(20.0), gate: gate)),
    );
    expect(controller.status, ModelViewerStatus.loading);
    expect(controller.model, isNull);
    gate.complete();
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(controller.view.distance!, closeTo(small * 10, small * 1e-6));
    expect(loads, 3);
  });

  testWidgets('selects variants from the widget and the controller', (
    tester,
  ) async {
    final controller = ModelViewerController();
    final source = FakeModelSource();
    Widget build(String? variant) => ModelViewer(
      key: const ValueKey('viewer'),
      source: source,
      controller: controller,
      variant: variant,
    );
    String? selected() =>
        MaterialsVariantsComponent.of(controller.model!)!.selected;

    await pumpViewer(tester, build('blue'));
    await settleLoad(tester);
    expect(controller.variant, 'blue');
    expect(selected(), 'blue');

    controller.selectVariant('red');
    await tester.pump();
    expect(controller.variant, 'red');
    expect(selected(), 'red');

    controller.selectVariant(null);
    await tester.pump();
    expect(selected(), isNull);

    await pumpViewer(tester, build(null));
    controller.selectVariant('blue');
    await tester.pump();
    await pumpViewer(tester, build('red'));
    expect(controller.variant, 'red');
    expect(selected(), 'red');
    await pumpUntilIdle(tester);
  });

  testWidgets('autoplay plays the named animation, or the first', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        animation: 'Wave',
        autoplay: true,
      ),
    );
    await settleLoad(tester);
    expect(controller.animation, 'Wave');

    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        autoplay: true,
      ),
    );
    await settleLoad(tester);
    expect(controller.animation, 'Spin');

    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        animation: 'Wave',
      ),
    );
    await settleLoad(tester);
    expect(controller.animation, isNull);
  });

  testWidgets('frames a model that has no bounds as a unit cube', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: _EmptyModelSource(), controller: controller),
    );
    await settleLoad(tester);
    expect(controller.status, ModelViewerStatus.ready);
    expect(controller.view.target, Vector3.zero());
    expect(controller.view.distance!, inExclusiveRange(1.0, 10.0));
  });

  testWidgets('the initial view sets the first camera', (tester) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        controller: controller,
        initialView: ModelView(
          azimuth: 1.2,
          polar: 0.4,
          distance: 9.0,
          target: Vector3(0.5, 0.25, 0.0),
          fovRadiansY: 0.7,
        ),
      ),
    );
    await settleLoad(tester);
    final view = controller.view;
    expect(view.azimuth, 1.2);
    expect(view.polar, 0.4);
    expect(view.distance, 9.0);
    expect(view.target, Vector3(0.5, 0.25, 0.0));
    expect(view.fovRadiansY, 0.7);
  });

  testWidgets('the default view is a three-quarter view of the frame', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(center: Vector3(3.0, 1.0, -2.0)),
        controller: controller,
      ),
    );
    await settleLoad(tester);
    final view = controller.view;
    expect(view.azimuth, const ModelView().azimuth);
    expect(view.polar, const ModelView().polar);
    expect(view.target, Vector3(3.0, 1.0, -2.0));
    expect(view.fovRadiansY, ModelViewer.defaultFovRadiansY);
  });

  testWidgets('reframe returns to the framed distance and center', (
    tester,
  ) async {
    final controller = ModelViewerController();
    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), controller: controller),
    );
    await settleLoad(tester);
    final framed = controller.view;

    controller.jumpTo(
      ModelView(
        azimuth: 2.0,
        polar: -0.3,
        distance: framed.distance! * 1.7,
        target: Vector3(0.4, 0.0, 0.0),
      ),
    );
    await pumpUntilIdle(tester);
    controller.reframe();
    await pumpUntilIdle(tester);
    final view = controller.view;
    expect(view.distance, closeTo(framed.distance!, 1e-3));
    expect(view.target!.length, lessThan(1e-3));
    // The orbit the user chose is kept.
    expect(view.azimuth, 2.0);
    expect(view.polar, -0.3);
  });

  testWidgets('disposing an attached controller is safe', (tester) async {
    final controller = ModelViewerController();
    final source = FakeModelSource();
    Widget build(ModelViewerController? controller) => ModelViewer(
      key: const ValueKey('viewer'),
      source: source,
      controller: controller,
      autoRotate: true,
      autoRotateDelay: Duration.zero,
    );
    await pumpViewer(tester, build(controller));
    await settleLoad(tester);
    controller.dispose();
    expect(controller.isAttached, isFalse);
    expect(controller.status, ModelViewerStatus.loading);
    controller.retry();
    controller.reframe();

    // The viewer keeps drawing and taking input with its controller gone.
    await tester.dragFrom(const Offset(200, 150), const Offset(80, 0));
    for (var i = 0; i < 30; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(tester.takeException(), isNull);

    final replacement = ModelViewerController();
    addTearDown(replacement.dispose);
    await pumpViewer(tester, build(replacement));
    expect(replacement.status, ModelViewerStatus.ready);
    await pumpViewer(tester, build(null));
    expect(replacement.isAttached, isFalse);
    await tester.pump(const Duration(milliseconds: 16));
    expect(tester.takeException(), isNull);
  });

  testWidgets('an unattached controller is inert', (tester) async {
    final controller = ModelViewerController();
    addTearDown(controller.dispose);
    expect(controller.isAttached, isFalse);
    expect(controller.status, ModelViewerStatus.loading);
    expect(controller.view, const ModelView());
    expect(controller.model, isNull);
    controller
      ..selectVariant('red')
      ..play('Spin')
      ..stopAnimation()
      ..animateTo(const ModelView())
      ..jumpTo(const ModelView())
      ..reframe()
      ..retry();
    await expectLater(controller.capture(), throwsStateError);
  });

  testWidgets('labels the viewer, as an image when it takes no input', (
    tester,
  ) async {
    final handle = tester.ensureSemantics();
    await pumpViewer(
      tester,
      ModelViewer(
        source: FakeModelSource(),
        semanticLabel: 'A red chair',
        interaction: ModelViewerInteraction.none,
      ),
    );
    await settleLoad(tester);
    final still = tester.getSemantics(find.bySemanticsLabel('A red chair'));
    expect(still.flagsCollection.isImage, isTrue);

    await pumpViewer(
      tester,
      ModelViewer(source: FakeModelSource(), semanticLabel: 'A blue chair'),
    );
    await settleLoad(tester);
    final live = tester.getSemantics(find.bySemanticsLabel('A blue chair'));
    expect(live.flagsCollection.isImage, isFalse);
    handle.dispose();
  });

  test('the named constructors pick their sources', () {
    final asset = ModelViewer.asset('models/chair.glb');
    expect(asset.source, isA<AssetModelSource>());
    expect(asset.source.cacheKey, 'asset:models/chair.glb');

    final network = ModelViewer.network(
      'https://example.com/chair.glb',
      headers: const {'authorization': 'token'},
    );
    final source = network.source as NetworkModelSource;
    expect(source.cacheKey, 'network:https://example.com/chair.glb');
    expect(source.headers, {'authorization': 'token'});
    expect(source.loadProgress, isNull);

    final memory = ModelViewer.memory(Uint8List(4), cacheKey: 'chair');
    expect(memory.source, isA<MemoryModelSource>());
    expect(memory.source.cacheKey, 'memory:chair');
  });

  test('the defaults are the documented look', () {
    final viewer = ModelViewer(source: FakeModelSource());
    expect(viewer.environment, isNull);
    expect(viewer.exposure, 1.0);
    expect(viewer.toneMapping, ToneMappingMode.pbrNeutral);
    expect(viewer.backgroundColor, const Color(0x00000000));
    expect(viewer.groundShadow, isFalse);
    expect(viewer.autoRotate, isFalse);
    expect(viewer.autoRotateDelay, const Duration(seconds: 3));
    expect(viewer.autoRotateSpeed, closeTo(0.5236, 1e-4));
    expect(viewer.autoplay, isFalse);
    expect(ModelViewer.defaultFovRadiansY, closeTo(0.5236, 1e-4));
    const interaction = ModelViewerInteraction();
    expect(viewer.interaction, interaction);
    expect(interaction.orbit, isTrue);
    expect(interaction.zoom, isTrue);
    expect(interaction.pan, isFalse);
    expect(interaction.wheelZoom.name, 'withModifier');
    expect(interaction.yieldToScrollable, isTrue);
    expect(interaction.minAzimuth, isNull);
    expect(interaction.maxAzimuth, isNull);
    expect(const ModelView().azimuth, closeTo(0.7854, 1e-4));
    expect(const ModelView().polar, closeTo(0.3491, 1e-4));
  });
}

/// A model of nodes that draw nothing.
class _EmptyModelSource extends SceneModelSource {
  @override
  String get cacheKey => 'empty';

  @override
  Future<Uint8List> load() async => Uint8List(0);

  @override
  Future<Node> createNode() async => Node(name: 'root')..add(Node());
}
