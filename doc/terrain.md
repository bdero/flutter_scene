# Terrain

A `TerrainComponent` turns a node into sculptable, paintable ground. Heights and painted layers live in a `TerrainData`, a sparse grid of square regions, and a `TerrainPalette` says what the layers look like.

```dart
import 'package:flutter_scene/scene.dart';

final terrain = TerrainComponent(
  data: TerrainData(regionSize: 128, resolution: 257),
  palette: TerrainPalette(
    layers: [
      TerrainLayer(name: 'Grass', albedoTexture: grass),
      TerrainLayer(name: 'Rock', albedoTexture: rock, wallProjection: true),
    ],
  ),
);
terrain.addRegion(0, 0);
scene.add(Node()..addComponent(terrain));
```

Every query and edit is in the terrain node's local space. The node can move, turn, and scale evenly on all axes.

## Ground

`regionSize` is how far each region reaches on X and Z, and `resolution` is its samples per side, a power of two plus one. Add regions where there is ground, including at negative coordinates. Neighbors share their border samples, so edits cross a seam without a crack.

```dart
// Fill from any height source, one global sample grid across all regions.
final span = terrain.data.resolution - 1;
for (var z = 0; z <= span; z++) {
  for (var x = 0; x <= span; x++) {
    terrain.data.setHeightSample(x, z, heightAt(x, z));
  }
}
```

`setHeightsRect` and `getHeightsRect` move whole blocks. `sculptTerrain` applies one dab of a `TerrainBrush` (raise, smooth, flatten), which also takes slope and altitude limits. Edits show on the next frame, at any time.

Distant ground draws with fewer triangles and blends between levels without seams. `lodBaseRange` sets how far full detail reaches.

## Layers

Ground nobody has painted follows `TerrainPalette.autoshader`, a slope rule that puts one layer on flat ground and another on steep. `paintTerrainLayer` overrides it, and `paintTerrainAutoshader` hands ground back. A palette holds up to 32 layers and each spot blends the strongest few.

- `albedoTexture`, `normalTexture` and `occlusionRoughnessTexture` are ordinary textures, packed the way glTF packs them. A layer without any shows its `color`.
- `heightInAlbedoAlpha` reads the albedo's alpha as a height, so stones stand out of the dirt around them instead of cross-fading. `TerrainPalette.heightBlend` sets how strongly.
- `wallProjection` textures steep ground from the side, so cliffs do not stretch.
- `tiling` is texture repeats per unit.

Textures are packed at `TerrainPalette.tileSize` (512 by default). Lower it for a palette of many layers on a phone.

## Holes, physics and queries

`paintTerrainHole` cuts an opening for a cave mouth or a cellar. It is gone from shadows and depth effects, from collision, and from `heightAt`.

Each region carries a static heightfield collider unless `generateColliders` is false, so a `PhysicsWorld` on the scene is all the setup bodies need.

- `heightAt(x, z)` and `normalAt(x, z)` place things on the ground, and are null in a hole and off the terrain.
- `layerAt(x, z)` is the layer that shows, for footstep sounds.
- `raycast(origin, direction)` finds where a ray meets the ground, without physics.

## Foliage

A `TerrainFoliageRecipe` scatters instances of a mesh over one layer around the camera. Placement comes from the ground itself, so painting or sculpting regrows it, and nothing is stored.

```dart
terrain.foliage.add(
  TerrainFoliageRecipe(
    geometry: tuft,
    material: tuftMaterial,
    layer: 0,
    density: 0.5,
    cullDistance: 60,
  ),
);
```

Recipes are not saved in scene files yet, so add them in code.

## Loading and size

The terrain shaders load when the first terrain appears, and the scene holds its last frame meanwhile. `await Scene.preload(terrain: true)` loads them ahead. An app that never shows terrain can leave them out of its build.

```yaml
hooks:
  user_defines:
    flutter_scene:
      material_features:
        terrain: false
```

In the editor, create a terrain and arm the terrain tool in the viewport to sculpt, paint, and cut holes. Each stroke is one undo step, and agents reach the same edits through the `terrainBrushStroke` command.
