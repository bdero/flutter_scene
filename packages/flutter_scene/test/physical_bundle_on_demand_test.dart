/// The physical material bundle loads on first use instead of gating every
/// scene's first frame. A material that starts needing it asks for it, a
/// failure is reported once and not retried every frame, and an explicit
/// preload retries.
library;

import 'package:flutter/foundation.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_3d/src/material/physical_material_variant.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support/gpu_available.dart';

class _StubGeometry extends Geometry {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    throw UnsupportedError('Stub geometry is not renderable');
  }
}

/// The web fetches generated assets over HTTP, bypassing the test asset bundle, and a widget test never completes the request.
const String _webFetch =
    'The web fetches generated assets over HTTP, bypassing the test asset bundle, and a widget test never completes the request.';

final _clearcoat = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {PhysicallyBasedFeature.clearcoat},
);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  // These tests watch a load fail, which it only does without a GPU.
  final loadCannotFail = kIsWeb
      ? _webFetch
      : gpuAvailable()
      ? 'The bundle loads where there is a GPU.'
      : null;

  late List<FlutterErrorDetails> reported;
  late FlutterExceptionHandler? previousOnError;

  setUp(() {
    resetPhysicalMaterialResourcesForTesting();
    reported = [];
    previousOnError = FlutterError.onError;
    FlutterError.onError = reported.add;
  });

  tearDown(() {
    FlutterError.onError = previousOnError;
    resetPhysicalMaterialResourcesForTesting();
  });

  test('a plain material does not ask for the bundle', () {
    final material = PhysicallyBasedMaterial()
      ..metallicFactor = 0.5
      ..roughnessFactor = 0.3;
    expect(physicalMaterialResourcesPending, isFalse);
    // ignore: invalid_use_of_internal_member
    expect(material.awaitsDeferredResources, isFalse);
  });

  test('a definition with an extension asks for the bundle, whether made '
      'with it or given it', () async {
    final plain = PhysicallyBasedMaterial();
    expect(physicalMaterialResourcesPending, isFalse);
    plain.definition = _clearcoat;
    expect(physicalMaterialResourcesPending, isTrue);
    // ignore: invalid_use_of_internal_member
    expect(plain.awaitsDeferredResources, isTrue);

    final material = PhysicallyBasedMaterial(definition: _clearcoat);
    expect(physicalMaterialResourcesPending, isTrue);
    // ignore: invalid_use_of_internal_member
    expect(material.awaitsDeferredResources, isTrue);
    expect(physicalMaterialResourcesLoad, isNotNull);

    // The test bundle has no generated assets, so the load fails.
    await physicalMaterialResourcesLoad;
    expect(physicalMaterialResourcesPending, isFalse);
    expect(physicalMaterialResourcesReady, isFalse);
    expect(physicalMaterialResourcesLoad, isNull);
  }, skip: loadCannotFail);

  test('a shadow catcher asks for the bundle and draws nothing without '
      'it', () async {
    final catcher = ShadowCatcherMaterial();
    expect(physicalMaterialResourcesPending, isTrue);
    // ignore: invalid_use_of_internal_member
    expect(catcher.drawsNothing, isTrue);
    await physicalMaterialResourcesLoad;
    // ignore: invalid_use_of_internal_member
    expect(catcher.drawsNothing, isTrue);
  }, skip: loadCannotFail);

  test('swapping in a shadow catcher hides its item before the next '
      'tick', () {
    final renderScene = RenderScene();
    final root = Node()..debugMountInto(renderScene);
    final geometry = _StubGeometry();
    final node = Node(mesh: Mesh(geometry, PhysicallyBasedMaterial()));
    root.add(node);
    root.scenePrePass(0);
    expect(renderScene.items.single.visible, isTrue);

    // A capture right after the swap must not reach the catcher's unprepared
    // shader.
    node.mesh = Mesh(geometry, ShadowCatcherMaterial());
    expect(renderScene.items.single.visible, isFalse);
  });

  test('a failed request is reported once and not retried', () async {
    requestPhysicalMaterialResources();
    await physicalMaterialResourcesLoad;
    await pumpEventQueue();
    expect(reported, hasLength(1));

    // Materials keep asking every frame; none of that reloads or re-reports.
    requestPhysicalMaterialResources();
    expect(physicalMaterialResourcesPending, isFalse);
    PhysicallyBasedMaterial(definition: _clearcoat).clearcoat = 1.0;
    expect(physicalMaterialResourcesPending, isFalse);
    await pumpEventQueue();
    expect(reported, hasLength(1));
  }, skip: loadCannotFail);

  test('an explicit load retries after a failure and throws it', () async {
    requestPhysicalMaterialResources();
    await physicalMaterialResourcesLoad;
    await expectLater(initializePhysicalMaterialResources(), throwsA(anything));
    expect(physicalMaterialResourcesPending, isFalse);
  }, skip: loadCannotFail);
}
