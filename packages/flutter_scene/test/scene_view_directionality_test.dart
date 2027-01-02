// A scene fills its box in either reading direction, so the engine's views
// need no Directionality above them. Without one, a directional alignment
// asserts in debug and throws from layout in release.

import 'dart:async';

import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart' show debugPrintSink;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

/// A GPU backend whose resources never load, so a [Scene] constructs and a
/// `SceneView` ticks with no GPU. Nothing is ever drawn.
final class _IdleGpuBackend extends gpu.GpuBackend {
  @override
  final gpu.GpuContext context = _IdleGpuContext();

  @override
  Future<void> initialize() => Completer<void>().future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _IdleGpuContext extends gpu.GpuContext {
  @override
  bool get doesSupportOffscreenMSAA => false;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  setUpAll(() {
    gpu.installGpuBackend(_IdleGpuBackend());
    // The idle backend never becomes ready, and each skipped frame says so.
    debugPrintSink = (_) {};
  });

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
}
