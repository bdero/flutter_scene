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
import 'package:scene_core/src/base/foundation.dart' show debugPrint, internal;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/component.dart';
import 'package:scene_3d/src/generated_assets/material_features.dart';
import 'package:scene_3d/src/material/parallax_shaders.dart'
    show materialFeatureCompiledOut;
import 'package:scene_3d/src/mesh.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/physics/collider.dart';
import 'package:scene_3d/src/physics/physics_world.dart' show findAncestorWorld;
import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_foliage.dart';
import 'package:scene_3d/src/terrain/terrain_geometry.dart';
import 'package:scene_3d/src/terrain/terrain_gpu.dart';
import 'package:scene_3d/src/terrain/terrain_lod.dart';
import 'package:scene_3d/src/terrain/terrain_material.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart';

class _RegionRuntime {
  _RegionRuntime(this.region, this.node, this.geometry, this.gpu);

  final TerrainRegion region;
  final Node node;
  final TerrainRegionGeometry geometry;
  final TerrainRegionGpu gpu;
  Collider? collider;

  /// Whether the ground changed since [collider] was made.
  bool colliderStale = false;

  // Made when the ground first needs each, since few regions have holes.
  TerrainMaterial? solid;
  TerrainMaterial? cutout;

  MeshPrimitive? get primitive => node.mesh?.primitives.single;
}

/// Attaches a terrain to a node.
///
/// The node's transform places the terrain; queries and edits are in the
/// terrain's local space. The node may move, turn and scale uniformly. Changes
/// to [data] and [palette] show on the next frame.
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

  /// The detail settings and camera shared by every region.
  @internal
  late final TerrainLodSettings lod;

  /// How far from the camera the ground keeps its full detail, terrain-local.
  /// Each doubling of the distance past it halves the detail. Raise it for
  /// crisper distant ground at the cost of more triangles.
  double get lodBaseRange => lod.baseRange;
  set lodBaseRange(double value) => lod.baseRange = value;

  /// The automatic foliage recipes, scattered from the terrain data around
  /// the camera. Never serialized; a pure function of the ground.
  /// TODO(terrain-foliage-serialization): recipes need geometry/material
  /// resource references to ride the document.
  final List<TerrainFoliageRecipe> foliage = [];

  TerrainFoliageManager? _foliageManager;

  /// Whether each region carries a static heightfield collider while a
  /// `PhysicsWorld` is above this node, rebuilt as the ground is edited. Painted holes punch through collision too (a
  /// not-a-number cell is a hole to the physics backend), so render, physics,
  /// and queries all derive from the same bit.
  bool generateColliders = true;

  final Map<TerrainRegionCoord, _RegionRuntime> _runtimes = {};

  /// Adds a region at [coord] (a no-op when present) and returns it.
  TerrainRegion addRegion(int x, int z) {
    final region = data.addRegion(TerrainRegionCoord(x, z));
    if (isMounted) syncRegions();
    return region;
  }

  /// Removes the region at [coord].
  void removeRegion(int x, int z) {
    data.removeRegion(TerrainRegionCoord(x, z));
    if (isMounted) syncRegions();
  }

  /// The ground height under local ([x], [z]), or null off the terrain or
  /// in a hole. See [TerrainData.heightAt].
  double? heightAt(double x, double z) => data.heightAt(x, z);

  /// The surface normal at local ([x], [z]). See [TerrainData.normalAt].
  Vector3? normalAt(double x, double z) => data.normalAt(x, z);

  /// The index in [TerrainPalette.layers] of the layer that shows most at
  /// local ([x], [z]), painted or by slope, or null off the terrain. For
  /// footstep sounds and the like.
  int? layerAt(double x, double z) {
    final painted = data.layerAt(x, z);
    if (painted != null) return painted;
    final normal = data.normalAt(x, z);
    if (normal == null) return null;
    final rule = palette.autoshader;
    return rule.steepness(normal.y) > 0.5 ? rule.steepLayer : rule.flatLayer;
  }

  /// Casts a local-space ray against the terrain. See [TerrainData.raycast].
  TerrainRaycastHit? raycast(
    Vector3 origin,
    Vector3 direction, {
    double maxDistance = 4096.0,
  }) => data.raycast(origin, direction, maxDistance: maxDistance);

  /// A terrain with its own copy of the ground, sharing the palette.
  @override
  Component? cloneFor(Node node) =>
      TerrainComponent(
          data: data.copy(),
          palette: palette,
          lodBaseRange: lodBaseRange,
        )
        ..generateColliders = generateColliders
        ..foliage.addAll(foliage);

  // On mounting rather than attaching, so a terrain can be loaded and edited
  // where there is no GPU.
  @override
  void onMount() {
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
    final editing = data.hasDirtyRects;
    _drainDirty();
    _refreshColliders(deltaSeconds, editing: editing);
    palette.sync();
    for (final runtime in _runtimes.values) {
      runtime.solid?.syncTextures();
      runtime.cutout?.syncTextures();
    }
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
  @internal
  void syncRegions() {
    final gone = <TerrainRegionCoord>[
      for (final MapEntry(key: coord, value: runtime) in _runtimes.entries)
        if (!identical(data.region(coord), runtime.region)) coord,
    ];
    for (final coord in gone) {
      node.remove(_runtimes.remove(coord)!.node);
      _foliageManager?.invalidate(
        coord,
        TerrainRect(0, 0, data.resolution - 1, data.resolution - 1),
      );
    }
    for (final region in data.regions) {
      final coord = region.coord;
      if (_runtimes.containsKey(coord)) continue;
      if (_runtimes.isEmpty) palette.sync();
      final gpu = TerrainRegionGpu(data.resolution);
      final geometry = TerrainRegionGeometry(data, region, gpu, lod);
      final child = Node(name: 'terrain_region_${coord.x}_${coord.z}')
        ..isGenerated = true;
      final runtime = _RegionRuntime(region, child, geometry, gpu);
      if (_shadersBuilt) child.mesh = Mesh(geometry, _materialFor(runtime));
      node.add(child);
      // Upload now rather than waiting for the first update tick, so a
      // region never renders from empty textures on its first frame.
      final last = data.resolution - 1;
      gpu.update(data, region, TerrainRect(0, 0, last, last));
      geometry.refreshBounds();
      _syncCollider(runtime, region);
      _runtimes[coord] = runtime;
    }
  }

  static bool _warnedNotBuilt = false;

  // Whether this build has the terrain shaders. Without them the ground still
  // collides.
  static bool get _shadersBuilt {
    if (!materialFeatureCompiledOut(MaterialFeature.terrain)) return true;
    if (!_warnedNotBuilt) {
      _warnedNotBuilt = true;
      debugPrint(
        'flutter_scene: this build left terrain out (material_features: '
        'terrain: false), so it draws no ground.',
      );
    }
    return false;
  }

  // The material [runtime]'s ground needs, which cuts holes only where there
  // are any.
  TerrainMaterial _materialFor(_RegionRuntime runtime) {
    TerrainMaterial make(bool holes) => TerrainMaterial(
      palette: palette,
      maps: runtime.gpu,
      region: runtime.region,
      regionSize: data.regionSize,
      holes: holes,
    );
    return runtime.region.hasHoles
        ? runtime.cutout ??= make(true)
        : runtime.solid ??= make(false);
  }

  void _drainDirty() {
    if (!data.hasDirtyRects) return;
    final last = data.resolution - 1;
    data.consumeDirtyRects().forEach((coord, rect) {
      final runtime = _runtimes[coord];
      if (runtime == null) return;
      runtime
        ..gpu.update(data, runtime.region, rect)
        ..geometry.refreshBounds()
        ..primitive?.material = _materialFor(runtime)
        ..colliderStale = true;
      _foliageManager?.invalidate(coord, rect);
      // A neighbor's edge normals difference the samples next to its edge,
      // which are this region's.
      void shadeEdge(int dx, int dz, TerrainRect edge) {
        final beside =
            _runtimes[TerrainRegionCoord(coord.x + dx, coord.z + dz)];
        beside?.gpu.updateNormals(data, beside.region, edge);
      }

      if (rect.minX <= 1) {
        shadeEdge(-1, 0, TerrainRect(last, rect.minZ, last, rect.maxZ));
      }
      if (rect.maxX >= last - 1) {
        shadeEdge(1, 0, TerrainRect(0, rect.minZ, 0, rect.maxZ));
      }
      if (rect.minZ <= 1) {
        shadeEdge(0, -1, TerrainRect(rect.minX, last, rect.maxX, last));
      }
      if (rect.maxZ >= last - 1) {
        shadeEdge(0, 1, TerrainRect(rect.minX, 0, rect.maxX, 0));
      }
    });
  }

  // How long a continuous stroke goes before its colliders catch up. A lone
  // edit's collider follows on the next frame.
  static const double _colliderCatchUpSeconds = 0.25;
  double _sinceColliders = 0.0;

  void _refreshColliders(double deltaSeconds, {required bool editing}) {
    _sinceColliders += deltaSeconds;
    final wait = editing && _sinceColliders < _colliderCatchUpSeconds;
    final collides = _collides;
    for (final runtime in _runtimes.values) {
      final switched = (runtime.collider != null) != collides;
      if (!switched && (!runtime.colliderStale || wait)) continue;
      runtime.colliderStale = false;
      _sinceColliders = 0.0;
      _syncCollider(runtime, runtime.region);
    }
  }

  // Colliders wait for a physics world, so a scene without one never builds
  // their copies of the ground.
  bool get _collides => generateColliders && findAncestorWorld(node) != null;

  void _syncCollider(_RegionRuntime runtime, TerrainRegion region) {
    if (!_collides) {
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
