import 'dart:collection';
import 'dart:typed_data';

import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/geometry/mesh_data.dart';
import 'package:scene3d/src/geometry/mesh_geometry.dart';
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/render/render_scene.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

/// Many still meshes drawn as one: their vertices placed in world space on
/// shared vertex and index buffers, each mesh a range of the indices.
final class StaticBatch {
  StaticBatch._(
    this.owner,
    this.item,
    this.members,
    this.firstIndex,
    this.vertexCount,
  );

  /// The batcher that built this batch and takes it apart.
  final StaticBatcher owner;

  /// The item the passes draw in place of [members].
  final RenderItem item;

  /// The items this batch stands in for, in index order. They stay out of
  /// the render scene while batched.
  final List<RenderItem> members;

  /// Where each member's indices start in the shared index buffer, with one
  /// more entry for the end.
  final List<int> firstIndex;

  /// Vertices the batch holds.
  final int vertexCount;

  /// The members largest first, with the radius of each one's bounds, so a
  /// search for the big ones stops at the first that is too small.
  late final List<RenderItem> largestFirst = List.of(members)
    ..sort((a, b) => _radiusOf(b).compareTo(_radiusOf(a)));
  late final Float32List radii = Float32List.fromList([
    for (final member in largestFirst) _radiusOf(member),
  ]);

  static double _radiusOf(RenderItem item) {
    final bounds = item.worldBounds!;
    return bounds.max.distanceTo(bounds.min) * 0.5;
  }
}

/// What a group of meshes must share to draw as one.
typedef _Key = ({
  Material material,
  int layers,
  double renderOrder,
  int lightChannelMask,
  bool receivesShadows,
  ShadowCastingMode shadowCastingMode,
  bool shadowStatic,
  bool castsShadow,
});

/// Finds meshes that hold still and draws those sharing a material as one
/// [StaticBatch], so a scene of many small static meshes costs a draw a
/// material, not one a mesh, and nothing a frame for each.
///
/// It is automatic. A mesh joins after its node has been settled for a
/// while, and the batch is taken apart the moment any of its meshes moves,
/// hides, changes or leaves, which puts them all back to drawing on their
/// own.
// TODO(static-batch-instances): meshes that repeat one geometry are baked as
// separate copies. Keep one copy and a retained instance buffer for those.
// TODO(static-batch-ranges): cull a batch's meshes one by one and draw the
// visible ones as merged index ranges. A batch is culled whole today, and
// kept small and local in space so that stays cheap.
// TODO(multi-draw): draw a batch's ranges with their own transforms through
// multi-draw indirect once Flutter GPU has it, which needs no baked copies.
final class StaticBatcher {
  StaticBatcher(this._scene);

  final RenderScene _scene;

  /// Turns batching off everywhere, for comparing against drawing each mesh
  /// on its own.
  static bool enabled = true;

  /// Frames a mesh holds still before it joins a batch.
  static int settleFrames = 30;

  /// Builds the geometry a batch draws from its merged mesh data. Tests
  /// without a GPU replace it.
  static Geometry Function(MeshData data, Aabb3 bounds) geometryBuilder =
      _buildGeometry;

  static Geometry _buildGeometry(MeshData data, Aabb3 bounds) {
    // The parts were checked when their own geometries were made.
    final check = MeshGeometry.debugCheckWinding;
    MeshGeometry.debugCheckWinding = false;
    try {
      return MeshGeometry.fromArrays(
        positions: data.positions,
        normals: data.normals,
        texCoords: data.texCoords,
        texCoords1: data.texCoords1,
        colors: data.colors,
        tangents: data.tangents,
        indices: data.indices,
        bounds: bounds,
        retainCpuData: false,
      );
    } finally {
      MeshGeometry.debugCheckWinding = check;
    }
  }

  // A mesh past this draws on its own: its cost is in its vertices, not in
  // its draw call.
  static const int _maxMemberVertices = 2048;
  // Keeps a batch local in space and its build within a frame.
  static const int _maxBatchVertices = 24576;
  static const int _minBatchMembers = 4;
  // Baked vertices across all of a scene's batches.
  static const int _vertexBudget = 1 << 20;

  /// The batches being drawn.
  final List<StaticBatch> batches = [];

  // Settled items waiting out [settleFrames], oldest first.
  final Queue<RenderItem> _settling = Queue();
  // Ripe items by what they must share, waiting for enough company.
  final Map<_Key, List<RenderItem>> _ripe = {};
  // Whether a ripe group may have changed since it was last looked at, so a
  // scene full of meshes that never find company is not scanned every frame.
  bool _ripeChanged = false;
  int _frame = 0;
  int _bakedVertices = 0;

  /// Vertices baked into batches.
  int get bakedVertices => _bakedVertices;

  /// Notes that [item]'s node went a walk of the scene with nothing changed.
  void noteSettled(RenderItem item) {
    if (item.settledFrame >= 0 || item.staticBatch != null) return;
    item.settledFrame = _frame;
    _settling.add(item);
  }

  /// Notes that [item] moved, hid, left the scene or changed what it draws.
  /// Its batch, if it is in one, is taken apart.
  void noteChanged(RenderItem item) {
    final batch = item.staticBatch;
    if (batch != null) {
      // A mesh that keeps breaking its batch waits longer each time.
      if (item.settleWait < 3600) item.settleWait *= 4;
      dissolve(batch);
    }
    // It may be waiting in a ripe group, which the next scan then drops.
    if (item.settledFrame >= 0) _ripeChanged = true;
    item.settledFrame = -1;
  }

  /// Takes [batch] apart, putting its members back in the render scene.
  void dissolve(StaticBatch batch) {
    if (!batches.remove(batch)) return;
    _bakedVertices -= batch.vertexCount;
    _scene.remove(batch.item);
    for (final member in batch.members) {
      member.staticBatch = null;
      _scene.restoreBatched(member);
      // Still settled as far as the walk knows, so it is not told again.
      member.settledFrame = _frame;
      _settling.add(member);
    }
  }

  /// Takes every batch apart.
  void dissolveAll() {
    while (batches.isNotEmpty) {
      dissolve(batches.last);
    }
  }

  /// Once a frame, before the render scene's culling structure is brought
  /// up to date: moves items that have held still into batches, one batch a
  /// frame.
  void update({required bool paused}) {
    _frame++;
    if (!enabled || paused) {
      dissolveAll();
      return;
    }
    for (var i = batches.length - 1; i >= 0; i--) {
      final batch = batches[i];
      if (!_materialBatches(batch.item.material)) dissolve(batch);
    }
    while (_settling.isNotEmpty) {
      final item = _settling.first;
      // Unsettled or batched since, or noted again later in the queue.
      if (item.settledFrame < 0 || item.staticBatch != null) {
        _settling.removeFirst();
        continue;
      }
      if (_frame - item.settledFrame < item.settleWait) break;
      _settling.removeFirst();
      if (!_eligible(item)) continue;
      (_ripe[_keyOf(item)] ??= []).add(item);
      _ripeChanged = true;
    }
    if (!_ripeChanged) return;
    _ripeChanged = false;
    for (final entry in _ripe.entries) {
      final group = entry.value;
      group.removeWhere(
        (item) =>
            item.settledFrame < 0 ||
            item.staticBatch != null ||
            item.sceneSlot < 0,
      );
      if (group.length < _minBatchMembers) continue;
      if (_bakedVertices >= _vertexBudget) break;
      _build(entry.key, group);
      // One batch a frame keeps the bake off any one frame's back, so look
      // again on the next.
      _ripeChanged = true;
      break;
    }
    _ripe.removeWhere((key, group) => group.isEmpty);
  }

  static bool _materialBatches(Material material) =>
      material.bakesIntoStaticBatch &&
      material.drawsOpaque &&
      !material.displayReferred &&
      !material.drawsNothing &&
      material.instanceAttributes == null;

  bool _eligible(RenderItem item) {
    final geometry = item.geometry;
    return item.sceneSlot >= 0 &&
        item.batchMembers == null &&
        item.visible &&
        item.primitiveVisible &&
        item.frustumCulled &&
        item.worldBounds != null &&
        item.lod == null &&
        item.instanceTransforms == null &&
        item.jointsTexture == null &&
        item.skin == null &&
        item.morphWeights == null &&
        item.debugView == null &&
        item.highlightColor == null &&
        item.drawSource?.drawSelector == null &&
        geometry.bakesIntoStaticBatch &&
        !geometry.sourceWindingFlipped &&
        geometry.cpuMeshData.vertexCount > 0 &&
        geometry.cpuMeshData.vertexCount <= _maxMemberVertices &&
        _materialBatches(item.material);
  }

  static _Key _keyOf(RenderItem item) => (
    material: item.material,
    layers: item.layers,
    renderOrder: item.renderOrder,
    lightChannelMask: item.lightChannelMask,
    receivesShadows: item.receivesShadows,
    shadowCastingMode: item.shadowCastingMode,
    shadowStatic: item.shadowStatic,
    castsShadow: item.primitiveCastsShadow,
  );

  // Bakes a batch from the front of [group], nearest neighbors first, and
  // takes its members out of the render scene.
  void _build(_Key key, List<RenderItem> group) {
    // Order along one axis so a batch is a slab of space, not a scatter.
    final bounds = Aabb3.copy(group.first.worldBounds!);
    for (final item in group) {
      bounds.hull(item.worldBounds!);
    }
    final span = bounds.max - bounds.min;
    final axis = span.x >= span.y && span.x >= span.z
        ? 0
        : (span.y >= span.z ? 1 : 2);
    final other = axis == 0 ? (span.z >= span.y ? 2 : 1) : (axis == 1 ? 2 : 0);
    // Cells about as wide as a batch is deep, walked in rows.
    final cells = 1 + (group.length ~/ 64);
    final cell = span[other] > 0 ? span[other] / cells : 1.0;
    int rowOf(RenderItem item) =>
        ((item.worldBounds!.min[other] - bounds.min[other]) / cell).floor();
    group.sort((a, b) {
      final byRow = rowOf(a).compareTo(rowOf(b));
      if (byRow != 0) return byRow;
      return a.worldBounds!.min[axis].compareTo(b.worldBounds!.min[axis]);
    });

    final members = <RenderItem>[];
    final parts = <MeshData>[];
    final firstIndex = <int>[0];
    final batchBounds = Aabb3();
    var vertices = 0;
    var indices = 0;
    var taken = 0;
    final source = <Geometry, MeshData>{};
    for (final item in group) {
      final geometry = item.geometry;
      if (vertices + geometry.cpuMeshData.vertexCount > _maxBatchVertices) {
        break;
      }
      taken++;
      final data = source[geometry] ??= geometry.extractMeshData();
      // A mesh with no normals of its own is shaded from derivatives, which
      // a merge cannot carry for it alone.
      if (data.normals == null) continue;
      final placed = _complete(data.transformed(item.worldTransform));
      if (members.isEmpty) {
        batchBounds.copyFrom(item.worldBounds!);
      } else {
        batchBounds.hull(item.worldBounds!);
      }
      members.add(item);
      parts.add(placed);
      vertices += placed.vertexCount;
      indices += placed.indices!.length;
      firstIndex.add(indices);
    }
    // What was looked at leaves the group, batched or not.
    group.removeRange(0, taken);
    if (members.length < _minBatchMembers) return;

    final merged = MeshData.merge(parts);
    final geometry = geometryBuilder(merged, batchBounds);
    final item = RenderItem(geometry: geometry, material: key.material)
      ..batchMembers = members
      ..visible = true
      ..primitiveVisible = true
      ..frustumCulled = true
      ..layers = key.layers
      ..renderOrder = key.renderOrder
      ..lightChannelMask = key.lightChannelMask
      ..receivesShadows = key.receivesShadows
      ..shadowCastingMode = key.shadowCastingMode
      ..shadowStatic = key.shadowStatic
      ..primitiveCastsShadow = key.castsShadow
      ..worldBounds = Aabb3.copy(batchBounds);
    final batch = StaticBatch._(this, item, members, firstIndex, vertices);
    item.batchOf = batch;
    for (final member in members) {
      member.staticBatch = batch;
      _scene.removeBatched(member);
    }
    _scene.add(item);
    batches.add(batch);
    _bakedVertices += vertices;
  }

  // Fills in the attributes every part of a merge must have.
  static MeshData _complete(MeshData data) {
    if (data.indices != null &&
        data.texCoords1 != null &&
        data.colors != null &&
        data.tangents != null &&
        data.texCoords != null) {
      return data;
    }
    final count = data.vertexCount;
    return MeshData(
      positions: data.positions,
      vertexCount: count,
      normals: data.normals,
      texCoords: data.texCoords ?? Float32List(count * 2),
      texCoords1: data.texCoords1 ?? Float32List(count * 2),
      colors:
          data.colors ?? (Float32List(count * 4)..fillRange(0, count * 4, 1.0)),
      tangents: data.tangents ?? Float32List(count * 4),
      indices: data.indices ?? List<int>.generate(count, (i) => i),
      primitiveType: gpu.PrimitiveType.triangle,
    );
  }
}
