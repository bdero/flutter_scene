import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/resource_realizer.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

final _definition = FmatMaterial.define(
  PhysicallyBasedMaterial.source,
  features: const {
    PhysicallyBasedFeature.normalMap,
    PhysicallyBasedFeature.parallaxOcclusion,
    PhysicallyBasedFeature.lightmap,
  },
);

void main() {
  test('a material resource realizes with the features it lists and the '
      'ones its values use', () {
    final document = SceneDocument();
    final resource = document.addResource(
      MaterialResource(
        document.newId(),
        type: 'physicallyBased',
        properties: {
          'features': const StringValue('lightmap'),
          'parallaxScale': const DoubleValue(0.05),
        },
      ),
    );
    final material =
        ResourceRealizer(document).material(resource.id)
            as PhysicallyBasedMaterial;
    expect(material.definition, same(_definition));
    expect(material.parallaxScale, 0.05);

    final plain = document.addResource(
      MaterialResource(document.newId(), type: 'physicallyBased'),
    );
    expect(
      (ResourceRealizer(document).material(plain.id) as PhysicallyBasedMaterial)
          .definition,
      same(PhysicallyBasedMaterial.standard),
    );
  });

  test('a material writes the features none of its values imply', () async {
    await Scene.initializeStaticResources();
    MaterialResource serialize(PhysicallyBasedMaterial material) {
      final root = Node()
        ..addComponent(
          MeshComponent(Mesh(CuboidGeometry(Vector3.all(1)), material)),
        );
      return serializeScene(
        root,
      ).resources.values.whereType<MaterialResource>().single;
    }

    // The parallax scale implies its own feature, so only the lightmap is
    // written.
    final resource = serialize(
      PhysicallyBasedMaterial(definition: _definition)..parallaxScale = 0.05,
    );
    expect((resource.properties['features'] as StringValue).value, 'lightmap');
    expect(
      serialize(PhysicallyBasedMaterial()).properties.containsKey('features'),
      isFalse,
    );
  }, skip: gpuAvailable() ? null : 'Requires a GPU device.');
}
