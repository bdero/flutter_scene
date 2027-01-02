import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart' hide Animation, Matrix4;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene3d/src/components/materials_variants_component.dart'
    show MaterialsVariantBinding;
// ignore: implementation_imports
import 'package:scene_core/src/base/foundation.dart' show debugPrintSink;
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// A GPU backend whose resources never load, so a [Scene] constructs and a
/// `SceneView` ticks with no GPU. Nothing is ever drawn.
final class IdleGpuBackend extends gpu.GpuBackend {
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

/// Sets a test file up to drive a [ModelViewer] with no GPU.
void useHeadlessViewer() {
  setUpAll(() {
    gpu.installGpuBackend(IdleGpuBackend());
    ModelViewer.debugEngineWait = () async {};
    // The idle backend never becomes ready, and each skipped frame says so.
    debugPrintSink = (_) {};
  });
  setUp(SceneModel.debugClearModelTemplateCache);
}

/// A material that is never bound, since nothing is drawn.
class FakeMaterial extends Material {
  FakeMaterial(this.label);
  final String label;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// A geometry with bounds and no buffers.
class FakeGeometry extends Geometry {
  FakeGeometry(Aabb3 bounds) {
    setLocalBounds(bounds, null);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Builds a model the way the importer would, with [size] bounds about
/// [center], two variants, the animations 'Spin' and 'Wave', and a child node
/// named 'part' offset along X.
Node buildFakeModel({Vector3? size, Vector3? center}) {
  final half = (size ?? Vector3.all(2.0)) * 0.5;
  final middle = center ?? Vector3.zero();
  final defaultMaterial = FakeMaterial('default');
  final body = Node(name: 'body')
    ..mesh = Mesh.primitives(
      primitives: [
        MeshPrimitive(
          FakeGeometry(Aabb3.minMax(middle - half, middle + half)),
          defaultMaterial,
        ),
      ],
    );
  final part = Node(name: 'part')
    ..localTransform = Matrix4.translation(Vector3(half.x, 0.0, 0.0));
  final root = Node(name: 'root')
    ..add(body)
    ..add(part);
  root.addComponent(
    MaterialsVariantsComponent.internal(
      ['red', 'blue'],
      [
        MaterialsVariantBinding(
          node: body,
          primitiveIndex: 0,
          defaultMaterial: defaultMaterial,
          materialsByVariant: {1: FakeMaterial('blue')},
        ),
      ],
    ),
  );
  root.addParsedAnimation(Animation(name: 'Spin'));
  root.addParsedAnimation(Animation(name: 'Wave'));
  return root;
}

int _nextSourceId = 0;

/// A source that imports a hand-built model, optionally held back by [gate],
/// failing while [failures] is above zero, and reporting [loadProgress].
class FakeModelSource extends SceneModelSource implements ModelLoadProgress {
  FakeModelSource({
    String? key,
    this.size,
    this.center,
    this.gate,
    this.failures = 0,
    this.withProgress = true,
  }) : key = key ?? 'fake-${_nextSourceId++}';

  final String key;
  final Vector3? size;
  final Vector3? center;
  final Completer<void>? gate;
  int failures;
  final bool withProgress;
  int imports = 0;
  final SceneValueNotifier<double?> progress = SceneValueNotifier<double?>(
    null,
  );

  @override
  SceneValueListenable<double?>? get loadProgress =>
      withProgress ? progress : null;

  @override
  String get cacheKey => 'fake:$key';

  @override
  Future<Uint8List> load() async => Uint8List(0);

  @override
  Future<Node> createNode() async {
    imports++;
    await gate?.future;
    if (failures > 0) {
      failures--;
      throw StateError('no model for $key');
    }
    return buildFakeModel(size: size, center: center);
  }
}

/// Pumps [viewer] in a box of [size] at the top left of the test view.
Future<void> pumpViewer(
  WidgetTester tester,
  Widget viewer, {
  Size size = const Size(400, 300),
}) => tester.pumpWidget(
  Directionality(
    textDirection: TextDirection.ltr,
    child: Align(
      alignment: Alignment.topLeft,
      child: SizedBox.fromSize(size: size, child: viewer),
    ),
  ),
);

/// Pumps frames until the viewer has loaded and shown its model.
Future<void> settleLoad(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 16));
  }
}

/// Pumps 16 ms frames while one is scheduled, up to [limit]. Returns how many
/// ran.
Future<int> pumpUntilIdle(WidgetTester tester, {int limit = 600}) async {
  var frames = 0;
  while (frames < limit && tester.binding.hasScheduledFrame) {
    await tester.pump(const Duration(milliseconds: 16));
    frames++;
  }
  return frames;
}
