/// Automatic terrain foliage, the ship-the-function tier.
///
/// Carpet vegetation is a pure function of the terrain data, never stored.
/// Each recipe declares what grows where (a palette layer, density, slope
/// limits); scatter cells around the camera generate instances
/// deterministically from a per-cell hash and materialize as instanced
/// draws, with a guard band so boundary cells never thrash as the camera
/// oscillates, and a per-frame build cap so cell churn cannot hitch a frame.
/// Painting the ground re-grows it, terrain edits invalidate exactly the
/// overlapping cells, and nothing about any of it is serialized.
library;

import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/instanced_mesh_component.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/instanced_mesh.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/terrain/terrain_control.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';
import 'package:scene3d/src/terrain/terrain_palette.dart';

/// What one foliage species grows on and how densely.
/// {@category Terrain}
class TerrainFoliageRecipe {
  /// Creates a recipe instancing [geometry] shaded by [material].
  TerrainFoliageRecipe({
    required this.geometry,
    required this.material,
    this.layer = 0,
    this.density = 0.3,
    this.maxSlopeDegrees = 35.0,
    this.minScale = 0.8,
    this.maxScale = 1.2,
    this.cullDistance = 64.0,
    this.seed = 0,
  });

  /// The geometry drawn once per instance.
  final Geometry geometry;

  /// The material the instances draw with.
  final Material material;

  /// The palette layer this species grows on; its painted weight scales
  /// the local density, so painting the ground re-grows it.
  int layer;

  /// Instances per square world unit at full layer weight.
  double density;

  /// Ground steeper than this grows nothing.
  double maxSlopeDegrees;

  /// The smallest random uniform scale.
  double minScale;

  /// The largest random uniform scale.
  double maxScale;

  /// How far from the camera cells materialize.
  double cullDistance;

  /// Varies placement between recipes sharing a layer.
  int seed;
}

class _CellKey {
  const _CellKey(this.recipe, this.x, this.z);
  final int recipe;
  final int x;
  final int z;

  @override
  bool operator ==(Object other) =>
      other is _CellKey &&
      other.recipe == recipe &&
      other.x == x &&
      other.z == z;

  @override
  int get hashCode => Object.hash(recipe, x, z);
}

class _FoliageCell {
  _FoliageCell(this.node);
  final Node node;
}

/// A tiny 32-bit-safe deterministic generator, so a cell scatters the same
/// way on every platform (dart2js has no int64).
class _CellRandom {
  _CellRandom(int seed) : _state = (seed ^ 0x9e3779b9) & 0xffffffff {
    if (_state == 0) _state = 1;
    next();
    next();
  }

  int _state;

  int next() {
    var x = _state;
    x = (x ^ (x << 13)) & 0xffffffff;
    x = (x ^ (x >> 17)) & 0xffffffff;
    x = (x ^ (x << 5)) & 0xffffffff;
    return _state = x;
  }

  double nextDouble() => next() / 0xffffffff;
}

int _hashCell(int x, int z, int seed) {
  var h = seed & 0xffffffff;
  h = (h ^ (x * 0x27d4eb2d)) & 0xffffffff;
  h = (h ^ (z * 0x165667b1)) & 0xffffffff;
  h = (h ^ (h >> 15)) & 0xffffffff;
  return h;
}

/// Manages the scatter cells for one terrain's recipes.
///
/// Owned by the terrain component; not public API.
class TerrainFoliageManager {
  /// Creates a manager scattering over [data] under [parent].
  TerrainFoliageManager(this.data, this.parent, this.palette);

  /// The terrain samples foliage grows from.
  final TerrainData data;

  /// The node foliage cell nodes hang under.
  final Node parent;

  /// The palette, for the autoshader rule painted ground defers to.
  final TerrainPalette palette;

  /// World size of one scatter cell.
  double cellSize = 32.0;

  /// Cells built per update, so a fast camera cannot hitch a frame.
  int maxBuildsPerUpdate = 2;

  /// The hard per-cell instance cap, a safety valve against extreme
  /// densities.
  int maxInstancesPerCell = 1024;

  final Map<_CellKey, _FoliageCell> _cells = {};

  /// Rebuilds residency around terrain-local [camera] for [recipes].
  void update(List<TerrainFoliageRecipe> recipes, Vector3 camera) {
    // Discard cells for removed recipes or beyond the discard band.
    final discard = <_CellKey>[];
    for (final entry in _cells.entries) {
      final key = entry.key;
      if (key.recipe >= recipes.length) {
        discard.add(key);
        continue;
      }
      final recipe = recipes[key.recipe];
      final centerX = (key.x + 0.5) * cellSize;
      final centerZ = (key.z + 0.5) * cellSize;
      final dx = centerX - camera.x;
      final dz = centerZ - camera.z;
      // Build out to 1.3x the cull distance, discard beyond 1.4x, so a cell
      // on the boundary never thrashes between the two as the camera sways.
      final discardRadius = recipe.cullDistance * 1.4 + cellSize * 0.7071;
      if (dx * dx + dz * dz > discardRadius * discardRadius) {
        discard.add(key);
      }
    }
    for (final key in discard) {
      _dropCell(key);
    }

    // Materialize missing cells inside the guard band, nearest first.
    var builds = 0;
    for (var index = 0; index < recipes.length; index++) {
      final recipe = recipes[index];
      final buildRadius = recipe.cullDistance * 1.3;
      final minX = ((camera.x - buildRadius) / cellSize).floor();
      final maxX = ((camera.x + buildRadius) / cellSize).floor();
      final minZ = ((camera.z - buildRadius) / cellSize).floor();
      final maxZ = ((camera.z + buildRadius) / cellSize).floor();
      for (var cz = minZ; cz <= maxZ && builds < maxBuildsPerUpdate; cz++) {
        for (var cx = minX; cx <= maxX && builds < maxBuildsPerUpdate; cx++) {
          final key = _CellKey(index, cx, cz);
          if (_cells.containsKey(key)) continue;
          final centerX = (cx + 0.5) * cellSize;
          final centerZ = (cz + 0.5) * cellSize;
          final dx = centerX - camera.x;
          final dz = centerZ - camera.z;
          if (dx * dx + dz * dz > buildRadius * buildRadius) continue;
          _buildCell(key, recipe);
          builds++;
        }
      }
    }
  }

  /// Drops every cell overlapping [coord]'s region, so edited ground
  /// re-grows on the next update.
  void invalidateRegion(TerrainRegionCoord coord) {
    final minX = coord.x * data.regionSize;
    final maxX = minX + data.regionSize;
    final minZ = coord.z * data.regionSize;
    final maxZ = minZ + data.regionSize;
    final overlapping = <_CellKey>[
      for (final key in _cells.keys)
        if (key.x * cellSize < maxX &&
            (key.x + 1) * cellSize > minX &&
            key.z * cellSize < maxZ &&
            (key.z + 1) * cellSize > minZ)
          key,
    ];
    for (final key in overlapping) {
      _dropCell(key);
    }
  }

  /// Drops every cell.
  void clear() {
    for (final key in List.of(_cells.keys)) {
      _dropCell(key);
    }
  }

  void _dropCell(_CellKey key) {
    final cell = _cells.remove(key);
    if (cell != null) parent.remove(cell.node);
  }

  void _buildCell(_CellKey key, TerrainFoliageRecipe recipe) {
    final random = _CellRandom(_hashCell(key.x, key.z, recipe.seed));
    final attempts = (recipe.density * cellSize * cellSize).round().clamp(
      0,
      maxInstancesPerCell,
    );
    final mesh = InstancedMesh(
      geometry: recipe.geometry,
      material: recipe.material,
    );
    final slopeLimit = math.cos(recipe.maxSlopeDegrees * math.pi / 180.0);
    final spacing = data.sampleSpacing;
    var placed = 0;
    for (var i = 0; i < attempts; i++) {
      final x = (key.x + random.nextDouble()) * cellSize;
      final z = (key.z + random.nextDouble()) * cellSize;
      final keep = random.nextDouble();
      final yaw = random.nextDouble() * 2 * math.pi;
      final scale =
          recipe.minScale +
          random.nextDouble() * (recipe.maxScale - recipe.minScale);
      final gx = (x / spacing).round();
      final gz = (z / spacing).round();
      final control = data.controlAtSample(gx, gz);
      if (control == null || controlHole(control)) continue;
      final normal = data.normalAt(x, z);
      if (normal == null || normal.y < slopeLimit) continue;
      final weight = _effectiveLayerWeight(control, normal.y, recipe.layer);
      if (weight <= 0 || keep > weight / 255.0) continue;
      final height = data.heightAt(x, z);
      if (height == null) continue;
      mesh.addInstance(
        Matrix4.compose(
          Vector3(x, height, z),
          Quaternion.axisAngle(Vector3(0, 1, 0), yaw),
          Vector3.all(scale),
        ),
      );
      placed++;
    }
    final node = Node(name: 'foliage_${key.recipe}_${key.x}_${key.z}');
    if (placed > 0) node.addComponent(InstancedMeshComponent(mesh));
    parent.add(node);
    _cells[key] = _FoliageCell(node);
  }

  /// The weight of [layer] at a control texel, honoring the autoshader the
  /// same way the surface shader does, so grass follows what actually
  /// renders.
  int _effectiveLayerWeight(int control, double slopeCos, int layer) {
    if (!controlAutoshader(control)) {
      return controlLayerWeight(control, layer);
    }
    final rule = palette.autoshader;
    final start = math.cos(rule.slopeStartDegrees * math.pi / 180.0);
    final end = math.cos(rule.slopeEndDegrees * math.pi / 180.0);
    final t = start == end
        ? (slopeCos < start ? 1.0 : 0.0)
        : (1.0 - ((slopeCos - end) / (start - end)).clamp(0.0, 1.0));
    final steepWeight = (t * 255).round();
    if (layer == rule.steepLayer) return steepWeight;
    if (layer == rule.flatLayer) return 255 - steepWeight;
    return 0;
  }
}
