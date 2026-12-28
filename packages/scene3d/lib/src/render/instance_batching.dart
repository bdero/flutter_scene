import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/render/mesh_draw_selection.dart';
import 'package:scene3d/src/render/draw_recorder.dart';
import 'package:scene3d/src/render/instance_packing.dart';
import 'package:scene3d/src/render/render_scene.dart';

abstract interface class OpaqueBatchRecord {
  Geometry get geometry;
  Material get material;
  Object get pipeline;
  double get fade;
  int get lightListOffset;
  int get lightListCount;
  int get lightChannelMask;
  bool get receivesShadows;
  Object? get jointsTexture;
  Object? get morphWeights;

  /// Whether the item picks its instances or index range per draw.
  bool get hasDrawSelector;

  /// An indirect command owns its instance stream and cannot merge.
  bool get hasIndirectDraw;
}

/// The end of the batch starting at [start]. Under [froxelLighting] each
/// fragment reads its lights from the view's froxel grid, so the items' own
/// light lists do not split batches.
int opaqueBatchEnd(
  List<OpaqueBatchRecord> records,
  int start, {
  bool froxelLighting = false,
}) {
  final first = records[start];
  // Skinned and morphed items carry per-item state (skeleton, weights)
  // bound outside the instance buffer, so they draw unbatched. Batching also
  // synthesizes one instance per node, and a node carries no per-instance
  // attribute values, so a material declaring them draws its items separately
  // (each from its own instanced mesh's data).
  // TODO(instance-attributes-batching): give a node a per-node attribute
  // source so these can batch too.
  if (first.geometry.instancedVertexLayout == null ||
      !first.geometry.bindsModelTransformInstance ||
      first.jointsTexture != null ||
      first.morphWeights != null ||
      first.material.instanceAttributes != null ||
      first.hasIndirectDraw ||
      first.hasDrawSelector) {
    return start + 1;
  }
  var end = start + 1;
  while (end < records.length &&
      _canBatchOpaque(first, records[end], froxelLighting)) {
    end++;
  }
  return end;
}

bool _canBatchOpaque(
  OpaqueBatchRecord first,
  OpaqueBatchRecord next,
  bool froxelLighting,
) {
  return identical(first.pipeline, next.pipeline) &&
      identical(first.geometry, next.geometry) &&
      identical(first.material, next.material) &&
      first.fade == next.fade &&
      (froxelLighting ||
          (first.lightListOffset == next.lightListOffset &&
              first.lightListCount == next.lightListCount)) &&
      first.lightChannelMask == next.lightChannelMask &&
      first.receivesShadows == next.receivesShadows &&
      next.jointsTexture == null &&
      next.morphWeights == null &&
      !next.hasIndirectDraw &&
      !next.hasDrawSelector;
}

/// Why [first] does not merge with [next], mirroring [opaqueBatchEnd]'s
/// rules in the order they are checked. Capture-only; the hot path never
/// asks.
BatchBreakReason opaqueBatchBreakReason(
  OpaqueBatchRecord first,
  OpaqueBatchRecord? next, {
  bool froxelLighting = false,
}) {
  if (first.geometry.instancedVertexLayout == null ||
      !first.geometry.bindsModelTransformInstance) {
    return BatchBreakReason.unbatchableGeometry;
  }
  if (first.jointsTexture != null) return BatchBreakReason.skinned;
  if (first.morphWeights != null) return BatchBreakReason.morphed;
  if (first.material.instanceAttributes != null) {
    return BatchBreakReason.instanceAttributes;
  }
  if (first.hasIndirectDraw || (next?.hasIndirectDraw ?? false)) {
    return BatchBreakReason.indirectDraw;
  }
  if (first.hasDrawSelector) return BatchBreakReason.drawSelector;
  if (next == null) return BatchBreakReason.none;
  if (!identical(first.pipeline, next.pipeline)) {
    return BatchBreakReason.differentPipeline;
  }
  if (!identical(first.geometry, next.geometry)) {
    return BatchBreakReason.differentGeometry;
  }
  if (!identical(first.material, next.material)) {
    return BatchBreakReason.differentMaterial;
  }
  if (first.fade != next.fade) return BatchBreakReason.differentLodFade;
  if (!froxelLighting &&
      (first.lightListOffset != next.lightListOffset ||
          first.lightListCount != next.lightListCount)) {
    return BatchBreakReason.differentLights;
  }
  if (first.lightChannelMask != next.lightChannelMask) {
    return BatchBreakReason.differentLightChannels;
  }
  if (first.receivesShadows != next.receivesShadows) {
    return BatchBreakReason.differentShadowReceiving;
  }
  if (next.jointsTexture != null || next.morphWeights != null) {
    return BatchBreakReason.nextSkinnedOrMorphed;
  }
  if (next.hasDrawSelector) return BatchBreakReason.drawSelector;
  return BatchBreakReason.none;
}

/// The end of the depth batch starting at [start].
///
/// With [shadow], casters whose [RenderItem.shadowMergeKey] says the shadow
/// does not depend on the material merge across materials.
int depthBatchEnd(List<RenderItem> records, int start, {bool shadow = false}) {
  final first = records[start];
  if (first.geometry.instancedVertexLayout == null ||
      !first.geometry.bindsModelTransformInstance ||
      first.jointsTexture != null ||
      first.morphWeights != null ||
      hasMeshDrawSelector(first)) {
    return start + 1;
  }
  final anyMaterial = shadow && first.shadowMergeKey < 0;
  var end = start + 1;
  while (end < records.length) {
    final next = records[end];
    if (!identical(first.geometry, next.geometry) ||
        (shadow && first.shadowMergeKey != next.shadowMergeKey) ||
        (!anyMaterial && !identical(first.material, next.material)) ||
        next.jointsTexture != null ||
        next.morphWeights != null ||
        hasMeshDrawSelector(next)) {
      break;
    }
    end++;
  }
  return end;
}

/// Recycles [InstanceDataBatch] objects across frames.
///
/// A batch describes where one group's instance data lives and is read, never
/// retained, by the pack call it is handed to. Because that lifetime ends
/// inside the same flush that created it, the encoders refill a fixed set of
/// batch objects rather than allocating one per batched group per frame, which
/// on a scene with many batched runs was one of the larger per-frame
/// allocation sources left in the encoders.
///
/// Call [reset] before filling, then [addFor] once per group; [batches] is the
/// live list, valid until the next [reset].
final class InstanceDataBatchPool {
  final List<InstanceDataBatch> _live = [];
  final List<InstanceDataBatch> _spare = [];

  /// The batches filled since the last [reset], in fill order.
  List<InstanceDataBatch> get batches => _live;

  /// Returns every live batch to the free list. The batches themselves are
  /// kept, so a steady-state frame allocates none.
  void reset() {
    for (final batch in _live) {
      // Dropped on the way to the free list, or a spare batch keeps its last
      // group's instance data reachable until something reuses that slot,
      // which may never happen. Unloading a large instanced mesh would leave
      // its packed transforms alive in the pool.
      batch.clearPayload();
    }
    _spare.addAll(_live);
    _live.clear();
  }

  /// Fills the next batch from [item], the pooled spelling of
  /// [instanceDataBatchFor].
  void addFor(
    RenderItem item, {
    required List<int>? indices,
    bool? windingFlipped,
  }) {
    final batch = _spare.isEmpty
        ? InstanceDataBatch.pooled()
        : _spare.removeLast();
    _live.add(batch);
    fillInstanceDataBatch(
      batch,
      item,
      indices: indices,
      windingFlipped: windingFlipped,
    );
  }
}

/// Describes [item]'s instance data in a freshly allocated batch.
///
/// The encoders use [InstanceDataBatchPool.addFor] instead, which fills a
/// recycled batch; this spelling remains for one-off callers.
InstanceDataBatch instanceDataBatchFor(
  RenderItem item, {
  required List<int>? indices,
  bool? windingFlipped,
}) {
  final batch = InstanceDataBatch.pooled();
  fillInstanceDataBatch(
    batch,
    item,
    indices: indices,
    windingFlipped: windingFlipped,
  );
  return batch;
}

/// Points [batch] at [item]'s instance data, overwriting every field so a
/// recycled batch carries nothing from its previous group.
void fillInstanceDataBatch(
  InstanceDataBatch batch,
  RenderItem item, {
  required List<int>? indices,
  bool? windingFlipped,
}) {
  final resolvedWinding = windingFlipped ?? item.windingFlipped;
  final instances = item.instanceTransforms;
  if (instances == null) {
    batch.setSingle(
      nodeTransform: item.worldTransform,
      nodeWindingFlipped: resolvedWinding,
    );
    return;
  }
  final packedWorldData = item.instanceWorldData;
  final packedWinding = item.instanceWorldWindingFlipped;
  final attributeData = item.instanceAttributeData;
  final attributeFloats = attributeData == null
      ? 0
      : item.instanceAttributeFloats;
  if (resolvedWinding == item.windingFlipped &&
      packedWorldData != null &&
      packedWinding != null) {
    batch.setCached(
      packedWorldData: packedWorldData,
      packedWindingFlipped: packedWinding,
      indices: indices,
      attributeFloats: attributeFloats,
    );
    return;
  }
  batch.setInstances(
    nodeTransform: item.worldTransform,
    instances: instances,
    colors: item.instanceColors!,
    nodeWindingFlipped: resolvedWinding,
    instanceWindingFlipped: item.instanceWindingFlipped,
    indices: indices,
    attributeData: attributeData,
    attributeFloats: attributeFloats,
  );
}
