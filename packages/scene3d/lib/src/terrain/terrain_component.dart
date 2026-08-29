/// The terrain component, the runtime face of the terrain system.
///
/// Owns a [TerrainData] store and a [TerrainPalette], and maintains one
/// child node per region (each a BVH-culled render item with its own light
/// slice, so a big terrain never degenerates into one item collecting every
/// light in the world). Edits go through the store; derived GPU data syncs
/// once per frame from the accumulated dirty rects, so an edit burst pays
/// one upload.
library;

import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/terrain/terrain_data.dart';
import 'package:scene3d/src/terrain/terrain_geometry.dart';
import 'package:scene3d/src/terrain/terrain_gpu.dart';
import 'package:scene3d/src/terrain/terrain_material.dart';
import 'package:scene3d/src/terrain/terrain_palette.dart';

class _RegionRuntime {
  _RegionRuntime(this.node, this.geometry, this.gpu);

  final Node node;
  final TerrainRegionGeometry geometry;
  final TerrainRegionGpu gpu;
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
    for (final runtime in _runtimes.values) {
      node.remove(runtime.node);
    }
    _runtimes.clear();
  }

  @override
  void update(double deltaSeconds) {
    syncRegions();
    _drainDirty();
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
      _runtimes[coord] = _RegionRuntime(child, geometry, gpu);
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
    }
  }
}
