// The palette's packing arithmetic and the values it hands the shader. Drawing
// the atlas needs a GPU and is covered by the terrain smoke scene.
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/terrain/terrain_atlas.dart';
import 'package:scene_3d/src/terrain/terrain_brush.dart';
import 'package:scene_3d/src/terrain/terrain_component.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  group('the atlas layout', () {
    test('stacks its levels beside level 0 without overlap', () {
      final layout = TerrainAtlasLayout.fit(5, 512, 8192);
      expect((layout.columns, layout.rows), (3, 2));
      expect(layout.gutter, 32);
      expect(layout.levels, 6);
      expect(layout.levelOrigin(0), (0, 0));
      var y = 0;
      for (var level = 1; level < layout.levels; level++) {
        expect(layout.levelOrigin(level), (layout.levelWidth, y));
        expect(
          layout.levelWidth >> level,
          lessThanOrEqualTo(layout.width - layout.levelWidth),
        );
        // Every level halves exactly, so its cells stay whole texels.
        expect((layout.height >> level) << level, layout.height);
        y += layout.height >> level;
      }
      expect(y, lessThan(layout.height));
      expect(layout.gutter >> (layout.levels - 1), 1);
    });

    test('rounds the tile size and shrinks to fit the device', () {
      expect(TerrainAtlasLayout.fit(1, 300, 8192).tile, 512);
      expect(TerrainAtlasLayout.fit(1, 4096, 8192).tile, 1024);
      final small = TerrainAtlasLayout.fit(32, 1024, 4096);
      expect(small.width, lessThanOrEqualTo(4096));
      expect(small.height, lessThanOrEqualTo(4096));
      expect(small.tile, greaterThanOrEqualTo(64));
    });
  });

  test('layer edits reach the shader on the next sync', () {
    final palette = TerrainPalette(
      layers: [TerrainLayer(color: Vector4(0.1, 0.2, 0.3, 1))],
    )..sync();
    const colors = kMaxTerrainLayers * 4;
    expect(palette.info[colors], closeTo(0.1, 1e-6));
    // A layer the palette lacks shows the first one.
    expect(palette.info[colors + 7 * 4 + 1], closeTo(0.2, 1e-6));

    palette.layers.single.color = Vector4(0.9, 0, 0, 1);
    palette.layers.add(TerrainLayer(tiling: 2));
    palette.sync();
    expect(palette.info[colors], closeTo(0.9, 1e-6));
    expect(palette.info[4 + 2], 2);
    // Nothing is textured, so no layer samples the atlas.
    expect(palette.info[3], 0);
  });

  test('the slope rule blends smoothly and tolerates a hard edge', () {
    final rule = TerrainAutoshader(slopeStartDegrees: 0, slopeEndDegrees: 90);
    expect(rule.steepness(1), closeTo(0, 1e-9));
    expect(rule.steepness(0), closeTo(1, 1e-9));
    expect(rule.steepness(0.5), closeTo(0.5, 1e-6));

    final hard = TerrainAutoshader(slopeStartDegrees: 40, slopeEndDegrees: 40);
    expect(hard.steepness(1), 0);
    expect(hard.steepness(0.1), 1);
  });

  test('layerAt follows the slope rule until ground is painted', () {
    final terrain = TerrainComponent(
      data: TerrainData(regionSize: 16, resolution: 17),
    );
    final data = terrain.data..addRegion(const TerrainRegionCoord(0, 0));
    // A 60 degree ramp over the far half.
    for (var z = 9; z <= 16; z++) {
      for (var x = 0; x <= 16; x++) {
        data.setHeightSample(x, z, (z - 8) * 1.75);
      }
    }
    expect(terrain.layerAt(4, 4), 0);
    expect(terrain.layerAt(4, 13), 1);
    paintTerrainLayer(
      data,
      brush: const TerrainBrush(radius: 2, strength: 1),
      layer: 5,
      x: 4,
      z: 4,
    );
    expect(terrain.layerAt(4, 4), 5);
    expect(terrain.layerAt(-4, 4), isNull);
  });
}
