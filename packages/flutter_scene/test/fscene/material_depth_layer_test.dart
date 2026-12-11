import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/resource_realizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

void main() {
  // Loading the engine's assets needs a binding.
  TestWidgetsFlutterBinding.ensureInitialized();
  if (!gpuAvailable()) {
    test(
      'material depth layer round trip',
      () {},
      skip: 'Requires a GPU device.',
    );
    return;
  }

  test('material depth layer realizes, clamps, and serializes', () async {
    await Scene.initializeStaticResources();
    final source = SceneDocument();
    final resource = source.addResource(
      MaterialResource(
        source.newId(),
        type: 'physicallyBased',
        properties: {'depthLayer': const IntValue(2)},
      ),
    );
    final realized = ResourceRealizer(source).material(resource.id);
    expect(realized.depthLayer, 2);

    final material = UnlitMaterial()..depthLayer = 40;
    expect(material.depthLayer, 8);
    material.depthLayer = 3;
    // serializeScene writes the root's children, not the root itself.
    final root = Node()
      ..add(
        Node()..addComponent(
          MeshComponent(Mesh(CuboidGeometry(Vector3.all(1)), material)),
        ),
      );
    final serialized = serializeScene(root);
    final restored = serialized.resources.values
        .whereType<MaterialResource>()
        .single;
    expect((restored.properties['depthLayer'] as IntValue).value, 3);
  });
}
