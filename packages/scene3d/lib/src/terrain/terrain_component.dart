/// The terrain component, the runtime face of the terrain system.
///
/// Owns a [TerrainData] store and a [TerrainPalette], and maintains one
/// child node per region (each a BVH-culled render item with its own light
/// slice, so a big terrain never degenerates into one item collecting every
/// light in the world). Edits go through the store; derived GPU data syncs
/// once per frame from the accumulated dirty rects, so an edit burst pays
/// one upload.
library;

import 'dart:typed_data';

import 'package:scene/physics.dart' as sim;
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/physics/collider.dart';
import 'package:scene3d/src/terrain/terrain_control.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';
import 'package:scene3d/src/terrain/terrain_foliage.dart';
import 'package:scene3d/src/terrain/terrain_geometry.dart';
import 'package:scene3d/src/terrain/terrain_gpu.dart';
import 'package:scene3d/src/terrain/terrain_material.dart';
import 'package:scene3d/src/terrain/terrain_palette.dart';

class _RegionRuntime {
  _RegionRuntime(this.node, this.geometry, this.gpu);

  final Node node;
  final TerrainRegionGeometry geometry;
  final TerrainRegionGpu gpu;
  Collider? collider;
}

/// Attaches a terrain to a node.
///
/// The node's transform places the terrain; queries and edits are in the
/// terrain's local space. Regions added to (or removed from) [data] appear
/// as child render nodes on the next frame, or immediately after an
/// explicit [syncRegions].
/// {@category Terrain}
class TerrainComponent extends Component {
  /// Creates a terrain over [data] (a fresh empty store by default),
  /// shaded by [palette].
  TerrainComponent({
    TerrainData? data,
    TerrainPalette? palette,
    double? lodBaseRange,
  }) : data = data ?? TerrainData(),
       palette = palette ?? TerrainPalette() {
    lod = TerrainLodSettings(
      baseRange: lodBaseRange ?? this.data.sampleSpacing * 96.0,
    );
  }

  /// The region store, the terrain's source of truth.
  final TerrainData data;

  /// The layer palette shading every region.
  final TerrainPalette palette;

  /// LOD tuning shared by every region.
  late final TerrainLodSettings lod;

  /// The automatic foliage recipes, scattered from the terrain data around
  /// the camera. Never serialized; a pure function of the ground.
  /// TODO(terrain-foliage-serialization): recipes need geometry/material
  /// resource references to ride the document.
  final List<TerrainFoliageRecipe> foliage = [];

  TerrainFoliageManager? _foliageManager;

  /// Whether each region carries a static heightfield collider, rebuilt as
  /// the ground is edited. Painted holes punch through collision too (a
  /// not-a-number cell is a hole to the physics backend), so render, physics,
  /// and queries all derive from the same bit.
  bool generateColliders = true;

  final Map<TerrainRegionCoord, _RegionRuntime> _runtimes = {};

  /// Adds a region at [coord] (a no-op when present) and returns it.
  TerrainRegion addRegion(int x, int z) {
    final region = data.addRegion(TerrainRegionCoord(x, z));
    if (isAttached) syncRegions();
    return region;
  }

  /// Removes the region at [coord].
  void removeRegion(int x, int z) {
    data.removeRegion(TerrainRegionCoord(x, z));
    if (isAttached) syncRegions();
  }

  /// The ground height under local ([x], [z]), or null off the terrain or
  /// in a hole. See [TerrainData.heightAt].
  double? heightAt(double x, double z) => data.heightAt(x, z);

  /// The surface normal at local ([x], [z]). See [TerrainData.normalAt].
  Vector3? normalAt(double x, double z) => data.normalAt(x, z);

  /// Casts a local-space ray against the terrain. See [TerrainData.raycast].
  TerrainRaycastHit? raycast(
    Vector3 origin,
    Vector3 direction, {
    double maxDistance = 4096.0,
  }) => data.raycast(origin, direction, maxDistance: maxDistance);

  @override
  void onAttach() {
    syncRegions();
  }

  @override
  void onDetach() {
    _foliageManager?.clear();
    _foliageManager = null;
    for (final runtime in _runtimes.values) {
      node.remove(runtime.node);
    }
    _runtimes.clear();
  }

  @override
  void update(double deltaSeconds) {
    syncRegions();
    _drainDirty();
    if (foliage.isNotEmpty && lod.hasCamera) {
      final manager = _foliageManager ??= TerrainFoliageManager(
        data,
        node,
        palette,
      );
      manager.update(foliage, lod.lastCamera);
    }
  }

  /// Creates or removes region render nodes to match the store.
  void syncRegions() {
    for (final coord in data.regionCoords) {
      if (_runtimes.containsKey(coord)) continue;
      final region = data.region(coord)!;
      final gpu = TerrainRegionGpu(data.resolution);
      final geometry = TerrainRegionGeometry(data, region, gpu, lod);
      final material = TerrainMaterial(palette, gpu, data.resolution);
      final child = Node(
        name: 'terrain_region_${coord.x}_${coord.z}',
        mesh: Mesh(geometry, material),
      );
      node.add(child);
      // Upload now rather than waiting for the first update tick, so a
      // region never renders from empty textures on its first frame.
      gpu.update(data, region);
      geometry.refreshBounds();
      final runtime = _RegionRuntime(child, geometry, gpu);
      _syncCollider(runtime, region);
      _runtimes[coord] = runtime;
    }
    final gone = <TerrainRegionCoord>[
      for (final coord in _runtimes.keys)
        if (data.region(coord) == null) coord,
    ];
    for (final coord in gone) {
      final runtime = _runtimes.remove(coord)!;
      node.remove(runtime.node);
    }
  }

  void _drainDirty() {
    if (!data.hasDirtyRects) return;
    final dirty = data.consumeDirtyRects();
    for (final coord in dirty.keys) {
      final runtime = _runtimes[coord];
      final region = data.region(coord);
      if (runtime == null || region == null) continue;
      runtime.gpu.update(data, region);
      runtime.geometry.refreshBounds();
      _syncCollider(runtime, region);
      _foliageManager?.invalidateRegion(coord);
    }
  }

  void _syncCollider(_RegionRuntime runtime, TerrainRegion region) {
    if (!generateColliders) {
      final collider = runtime.collider;
      if (collider != null) {
        runtime.node.removeComponent(collider);
        runtime.collider = null;
      }
      return;
    }
    final shape = _regionShape(region);
    final existing = runtime.collider;
    if (existing != null) {
      existing.shape = shape;
      return;
    }
    final half = data.regionSize * 0.5;
    final collider = Collider(
      shape: shape,
      localPose: Matrix4.translation(
        Vector3(
          region.coord.x * data.regionSize + half,
          0,
          region.coord.z * data.regionSize + half,
        ),
      ),
    );
    runtime.node.addComponent(collider);
    runtime.collider = collider;
  }

  sim.HeightFieldShape _regionShape(TerrainRegion region) {
    // A copy, so later edits to the live samples cannot alias into a shape
    // the simulation already cooked. Hole samples become not-a-number, the
    // backend's hole marker.
    final heights = Float32List.fromList(region.heights);
    for (var i = 0; i < region.control.length; i++) {
      if (controlHole(region.control[i])) heights[i] = double.nan;
    }
    return sim.HeightFieldShape(
      width: data.resolution,
      depth: data.resolution,
      heights: heights,
      size: Vector2.all(data.regionSize),
    );
  }
}
