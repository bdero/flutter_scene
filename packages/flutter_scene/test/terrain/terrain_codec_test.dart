// The terrain component's document round trip. Region samples ride payload
// blobs; everything here is GPU-free because the component only touches the
// GPU once attached to a live scene.
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/realize.dart';
import 'package:scene_3d/src/fscene/realize/terrain_codec.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/terrain/terrain_brush.dart';
import 'package:scene_3d/src/terrain/terrain_component.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
import 'package:vector_math/vector_math.dart';

TerrainComponent sculptedTerrain() {
  final terrain = TerrainComponent(
    data: TerrainData(regionSize: 16, resolution: 17),
    palette: TerrainPalette(
      layers: [
        TerrainLayer(name: 'Moss', color: Vector4(0.2, 0.5, 0.2, 1)),
        TerrainLayer(
          name: 'Cliff',
          color: Vector4(0.4, 0.4, 0.4, 1),
          tiling: 0.5,
          wallProjection: true,
          heightInAlbedoAlpha: true,
          normalScale: 0.5,
        ),
      ],
      heightBlend: 3,
      tileSize: 256,
      autoshader: TerrainAutoshader(slopeStartDegrees: 25),
    ),
    lodBaseRange: 40,
  );
  terrain.data.addRegion(const TerrainRegionCoord(0, 0));
  terrain.data.addRegion(const TerrainRegionCoord(-1, 0));
  sculptTerrain(
    terrain.data,
    brush: const TerrainBrush(radius: 5, strength: 3),
    x: 2,
    z: 8,
  );
  paintTerrainLayer(
    terrain.data,
    brush: const TerrainBrush(radius: 3, strength: 1),
    layer: 1,
    x: -4,
    z: 4,
  );
  paintTerrainHole(
    terrain.data,
    brush: const TerrainBrush(radius: 1.5, falloff: 1),
    hole: true,
    x: 8,
    z: 8,
  );
  return terrain;
}

void main() {
  test('a sculpted terrain survives the document round trip exactly', () {
    final original = sculptedTerrain();
    final doc = SceneDocument();
    final spec = TerrainCodec().serialize(original, SerializeContext(doc))!;

    final restored =
        TerrainCodec().realize(spec, RealizeContext(doc)) as TerrainComponent;

    expect(restored.data.regionSize, 16);
    expect(restored.data.resolution, 17);
    expect(restored.lodBaseRange, 40);
    expect(restored.data.regionCoords.length, 2);
    for (final coord in original.data.regionCoords) {
      final a = original.data.region(coord)!;
      final b = restored.data.region(coord)!;
      expect(b.heights, a.heights, reason: '$coord heights');
      expect(b.control, a.control, reason: '$coord control');
    }
    expect(restored.palette.layers, hasLength(2));
    expect(restored.palette.layers[1].name, 'Cliff');
    expect(restored.palette.layers[0].color, Vector4(0.2, 0.5, 0.2, 1));
    expect(restored.palette.layers[1].tiling, 0.5);
    expect(restored.palette.layers[1].wallProjection, isTrue);
    expect(restored.palette.layers[1].heightInAlbedoAlpha, isTrue);
    expect(restored.palette.layers[1].normalScale, 0.5);
    expect(restored.palette.heightBlend, 3);
    expect(restored.palette.tileSize, 256);
    expect(restored.palette.autoshader.slopeStartDegrees, 25);
    expect(restored.heightAt(2, 8), closeTo(original.heightAt(2, 8)!, 1e-6));
    expect(restored.data.holeAt(8, 8), isTrue);
  });

  test('the payload pool carries one blob pair per region', () {
    final doc = SceneDocument();
    TerrainCodec().serialize(sculptedTerrain(), SerializeContext(doc));
    expect(doc.payloads, hasLength(4));
  });

  test('a region referencing a missing payload is skipped, not a cliff', () {
    final doc = SceneDocument();
    final spec = TerrainCodec().serialize(
      sculptedTerrain(),
      SerializeContext(doc),
    )!;
    // Simulate a truncated document by clearing the payload pool.
    final emptyDoc = SceneDocument();
    final restored =
        TerrainCodec().realize(spec, RealizeContext(emptyDoc))
            as TerrainComponent;
    expect(restored.data.regions, isEmpty);
  });

  test('an empty terrain realizes with defaults', () {
    final doc = SceneDocument();
    final restored =
        TerrainCodec().realize(
              ComponentSpec('terrain', properties: {}),
              RealizeContext(doc),
            )
            as TerrainComponent;
    expect(restored.data.regionSize, 256);
    expect(restored.data.resolution, 513);
    expect(restored.palette.layers, hasLength(2), reason: 'default palette');
  });

  test('saved scenes and clones leave generated nodes out', () {
    final root = Node();
    final terrain = Node(name: 'terrain')..addComponent(sculptedTerrain());
    terrain
      ..add(Node(name: 'region')..isGenerated = true)
      ..add(Node(name: 'mine'));
    root.add(terrain);

    final doc = serializeScene(root);
    expect(doc.nodes.values.map((node) => node.name), {'terrain', 'mine'});

    expect(terrain.clone().children.map((node) => node.name), ['mine']);
  });

  test('a clone gets its own ground and shares the palette', () {
    final node = Node()..addComponent(sculptedTerrain());
    final original = node.getComponent<TerrainComponent>()!;
    final copy = node.clone().getComponent<TerrainComponent>()!;
    expect(copy.heightAt(2, 8), original.heightAt(2, 8));
    expect(copy.palette, same(original.palette));
    copy.data.setHeightSample(2, 8, 99);
    expect(original.heightAt(2, 8), isNot(99));
  });
}
