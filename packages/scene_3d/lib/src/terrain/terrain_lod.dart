/// Which quadtree nodes of a terrain region draw, and how their vertices morph
/// between levels. Pure arithmetic, apart from the GPU geometry that uses it.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/base/foundation.dart' show visibleForTesting;
import 'package:scene_3d/src/terrain/terrain_data.dart';

/// Tuning for the level walk, shared by every region of a terrain.
class TerrainLodSettings {
  /// Creates settings.
  TerrainLodSettings({required this.baseRange, this.morphStartFraction = 0.7});

  /// The terrain-local range of level 0. Each level covers twice the one
  /// below.
  double baseRange;

  /// Where within a level's range morphing toward the parent grid begins,
  /// as a fraction of the range.
  double morphStartFraction;

  /// The most recent terrain-local camera position any region drew with,
  /// which the foliage manager centers its cells on.
  final Vector3 lastCamera = Vector3.zero();

  /// Whether [lastCamera] has been written yet.
  bool hasCamera = false;
}

/// The nodes one region draws, four floats each, the origin on X and Z and
/// the size in samples, then the level.
class TerrainLodSelection {
  /// Creates a selection over [region] of [data].
  TerrainLodSelection(this.data, this.region, this.lod)
    : maxLevel = terrainLevelCount(data.resolution) - 1 {
    // The worst case is every finest node.
    final nodes = 1 << (2 * maxLevel);
    selected = Float32List(nodes * 4);
    visible = Float32List(nodes * 4);
  }

  /// The store [region] belongs to.
  final TerrainData data;

  /// The region being drawn.
  final TerrainRegion region;

  /// The terrain's shared tuning.
  final TerrainLodSettings lod;

  /// The coarsest level, one node for the whole region.
  final int maxLevel;

  /// The nodes the camera distance picks, and how many are filled in.
  late final Float32List selected;
  int selectedCount = 0;

  /// The nodes of [selected] the last culled view can see.
  late final Float32List visible;
  int visibleCount = 0;

  final Vector3 _camera = Vector3.zero();
  int _revision = -1;
  double _baseRange = double.nan;

  /// Picks the nodes for a terrain-local [camera].
  void select(Vector3 camera) {
    if (_revision == data.revision &&
        _baseRange == lod.baseRange &&
        camera.distanceToSquared(_camera) < 0.0001) {
      return;
    }
    _revision = data.revision;
    _baseRange = lod.baseRange;
    _camera.setFrom(camera);
    selectedCount = 0;
    _selectNode(0, 0, maxLevel);
  }

  double _rangeOf(int level) => lod.baseRange * (1 << level);

  // Selects the node of [level] in column [x] and row [z], or its children
  // where the camera is near enough to need them.
  void _selectNode(int x, int z, int level) {
    if (level == 0 || _nodeDistance(x, z, level) > _rangeOf(level - 1)) {
      final size = (data.resolution - 1) >> (maxLevel - level);
      final base = selectedCount * 4;
      selected[base] = (x * size).toDouble();
      selected[base + 1] = (z * size).toDouble();
      selected[base + 2] = size.toDouble();
      selected[base + 3] = level.toDouble();
      selectedCount++;
      return;
    }
    for (var i = 0; i < 4; i++) {
      _selectNode(x * 2 + (i & 1), z * 2 + (i >> 1), level - 1);
    }
  }

  // Distance from the camera to the node's terrain-local box.
  double _nodeDistance(int x, int z, int level) {
    final size = data.regionSize / (1 << (maxLevel - level));
    final minX = region.coord.x * data.regionSize + x * size;
    final minZ = region.coord.z * data.regionSize + z * size;
    final (low, high) = region.nodeHeights(level, x, z);
    double outside(double at, double min, double max) =>
        math.max(math.max(min - at, at - max), 0.0);
    final dx = outside(_camera.x, minX, minX + size);
    final dy = outside(_camera.y, low, high);
    final dz = outside(_camera.z, minZ, minZ + size);
    return math.sqrt(dx * dx + dy * dy + dz * dz);
  }

  /// Keeps the selected nodes inside the sides of the view [localToClip]
  /// projects to. Not its near and far planes, since a shadow map clamps
  /// casters in front of it.
  void cull(Matrix4 localToClip) {
    final m = localToClip.storage;
    final spacing = data.sampleSpacing;
    final originX = region.coord.x * data.regionSize;
    final originZ = region.coord.z * data.regionSize;
    visibleCount = 0;
    for (var i = 0; i < selectedCount; i++) {
      final base = i * 4;
      final size = selected[base + 2];
      final (low, high) = region.nodeHeights(
        selected[base + 3].toInt(),
        selected[base] ~/ size,
        selected[base + 1] ~/ size,
      );
      final minX = originX + selected[base] * spacing;
      final minZ = originZ + selected[base + 1] * spacing;
      final extent = size * spacing;
      // A side plane is the clip w row plus or minus the x or y row. The box
      // is outside when its farthest corner along the plane is.
      var outside = false;
      for (var plane = 0; plane < 4 && !outside; plane++) {
        final row = plane >> 1;
        final sign = plane.isEven ? 1.0 : -1.0;
        final a = m[3] + sign * m[row];
        final b = m[7] + sign * m[4 + row];
        final c = m[11] + sign * m[8 + row];
        final d = m[15] + sign * m[12 + row];
        final reach =
            a * (a > 0 ? minX + extent : minX) +
            b * (b > 0 ? high : low) +
            c * (c > 0 ? minZ + extent : minZ) +
            d;
        outside = reach < 0;
      }
      if (outside) continue;
      visible.setRange(visibleCount * 4, visibleCount * 4 + 4, selected, base);
      visibleCount++;
    }
  }

  /// Where the terrain vertex shader puts the vertex at region sample
  /// ([x], [z]) of a node of [level], in terrain-local space.
  @visibleForTesting
  Vector3 morphedVertex(double x, double z, int level) {
    var step =
        ((data.resolution - 1) >> (maxLevel - level)) / kTerrainPatchQuads;
    final last = data.resolution - 1;
    double sample(int c, int r) =>
        region.heights[math.min(r, last) * data.resolution + math.min(c, last)];
    Vector3 at(double x, double z) {
      final c = x.floor(), r = z.floor();
      final fx = x - c, fz = z - r;
      final near = sample(c, r) * (1 - fx) + sample(c + 1, r) * fx;
      final far = sample(c, r + 1) * (1 - fx) + sample(c + 1, r + 1) * fx;
      return Vector3(
        region.coord.x * data.regionSize + x * data.sampleSpacing,
        near * (1 - fz) + far * fz,
        region.coord.z * data.regionSize + z * data.sampleSpacing,
      );
    }

    var morph = 1.0;
    for (var i = 0; i < 4 && morph >= 1.0 && level < maxLevel; i++) {
      final end = _rangeOf(level) * 0.95;
      final start = end * lod.morphStartFraction;
      final distance = at(x, z).distanceTo(_camera);
      morph = ((distance - start) / (end - start)).clamp(0.0, 1.0);
      if (x / (2 * step) % 1.0 >= 0.25) x -= morph * step;
      if (z / (2 * step) % 1.0 >= 0.25) z -= morph * step;
      level++;
      step *= 2;
    }
    return at(x, z);
  }
}
