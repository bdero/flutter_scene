import 'dart:collection';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene3d/src/geometry/geometry.dart';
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

/// The merged vertex data of a batch: every member's attributes placed in
/// world space, end to end, with the indices rebased. An attribute no member
/// carries is null.
final class BakedMesh {
  BakedMesh._(this.vertexCount, this.indexCount, this.bounds)
    : positions = Float32List(vertexCount * 3),
      normals = Float32List(vertexCount * 3),
      indices = Uint32List(indexCount);

  final int vertexCount;
  final int indexCount;
  final Aabb3 bounds;
  final Float32List positions;
  final Float32List normals;
  Float32List? texCoords;
  Float32List? texCoords1;
  Float32List? colors;
  Float32List? tangents;
  final Uint32List indices;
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

  /// Stands in for the geometry upload in tests without a GPU. Left null
  /// everywhere else, so the compiler sees the one geometry type a batch
  /// really draws.
  static Geometry Function(BakedMesh baked)? debugGeometryBuilder;

  static Geometry _buildGeometry(BakedMesh baked) {
    final narrow = baked.vertexCount <= 0x10000;
    return UnskinnedGeometry()
      ..uploadUnskinnedAttributes(
        positions: baked.positions,
        vertexCount: baked.vertexCount,
        normals: baked.normals,
        texCoords: baked.texCoords,
        texCoords1: baked.texCoords1,
        colors: baked.colors,
        tangents: baked.tangents,
        indices: narrow ? Uint16List.fromList(baked.indices) : baked.indices,
        indexType: narrow ? gpu.IndexType.int16 : gpu.IndexType.int32,
        // The members keep the readable copies.
        retainCpuData: false,
        shareAbsentStreams: true,
      )
      ..setLocalBounds(baked.bounds, null);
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
        _vertexCountOf(geometry) > 0 &&
        _vertexCountOf(geometry) <= _maxMemberVertices &&
        _materialBatches(item.material);
  }

  static int _vertexCountOf(Geometry geometry) =>
      geometry.staticBatchSource?.vertexCount ?? 0;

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
    final sources = <StaticBatchSource>[];
    final firstIndex = <int>[0];
    final batchBounds = Aabb3();
    var vertices = 0;
    var indices = 0;
    var taken = 0;
    for (final item in group) {
      final source = item.geometry.staticBatchSource;
      final count = source?.vertexCount ?? 0;
      if (vertices + count > _maxBatchVertices) break;
      taken++;
      // A mesh with no normals of its own is shaded from derivatives, which
      // a merge cannot carry for it alone.
      if (source == null || source.normals == null) continue;
      if (members.isEmpty) {
        batchBounds.copyFrom(item.worldBounds!);
      } else {
        batchBounds.hull(item.worldBounds!);
      }
      members.add(item);
      sources.add(source);
      vertices += count;
      indices += source.indices == null ? count : source.indexCount;
      firstIndex.add(indices);
    }
    // What was looked at leaves the group, batched or not.
    group.removeRange(0, taken);
    if (members.length < _minBatchMembers) return;

    final baked = BakedMesh._(vertices, indices, batchBounds);
    var vertexBase = 0;
    for (var m = 0; m < members.length; m++) {
      _place(
        baked,
        sources[m],
        members[m].worldTransform,
        vertexBase,
        firstIndex[m],
      );
      vertexBase += sources[m].vertexCount;
    }
    final geometry = debugGeometryBuilder?.call(baked) ?? _buildGeometry(baked);
    // Read from a member, not the key, so the item's material keeps the
    // type the members' have.
    final item =
        RenderItem(geometry: geometry, material: members.first.material)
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

  static final Float64List _cofactors = Float64List(9);

  // Writes [source] under [transform] into [baked] from vertex [vertexBase]
  // and index [indexBase] on. Positions move as points, normals by the
  // inverse transpose, tangents by the transform, and a mirroring transform
  // turns the triangles over so they still face out.
  static void _place(
    BakedMesh baked,
    StaticBatchSource source,
    Matrix4 transform,
    int vertexBase,
    int indexBase,
  ) {
    final m = transform.storage;
    final count = source.vertexCount;
    // The cofactors of the upper three by three are its inverse transpose
    // times its determinant, which carries normals up to a scale and, under
    // a mirror, a sign.
    final c0 = m[5] * m[10] - m[6] * m[9];
    final c1 = m[6] * m[8] - m[4] * m[10];
    final c2 = m[4] * m[9] - m[5] * m[8];
    final determinant = m[0] * c0 + m[1] * c1 + m[2] * c2;
    final mirrored = determinant < 0;
    final sign = mirrored ? -1.0 : 1.0;
    final n = _cofactors
      ..[0] = c0 * sign
      ..[1] = c1 * sign
      ..[2] = c2 * sign
      ..[3] = (m[2] * m[9] - m[1] * m[10]) * sign
      ..[4] = (m[0] * m[10] - m[2] * m[8]) * sign
      ..[5] = (m[1] * m[8] - m[0] * m[9]) * sign
      ..[6] = (m[1] * m[6] - m[2] * m[5]) * sign
      ..[7] = (m[2] * m[4] - m[0] * m[6]) * sign
      ..[8] = (m[0] * m[5] - m[1] * m[4]) * sign;
    final inPositions = source.positions;
    final inNormals = source.normals!;
    final outPositions = baked.positions;
    final outNormals = baked.normals;
    for (var v = 0; v < count; v++) {
      final i = v * 3, o = (vertexBase + v) * 3;
      final x = inPositions[i], y = inPositions[i + 1], z = inPositions[i + 2];
      outPositions[o] = m[0] * x + m[4] * y + m[8] * z + m[12];
      outPositions[o + 1] = m[1] * x + m[5] * y + m[9] * z + m[13];
      outPositions[o + 2] = m[2] * x + m[6] * y + m[10] * z + m[14];
      final nx = inNormals[i], ny = inNormals[i + 1], nz = inNormals[i + 2];
      final wx = n[0] * nx + n[3] * ny + n[6] * nz;
      final wy = n[1] * nx + n[4] * ny + n[7] * nz;
      final wz = n[2] * nx + n[5] * ny + n[8] * nz;
      final length = math.sqrt(wx * wx + wy * wy + wz * wz);
      final scale = length > 0 ? 1.0 / length : 0.0;
      outNormals[o] = wx * scale;
      outNormals[o + 1] = wy * scale;
      outNormals[o + 2] = wz * scale;
    }
    final tangents = source.tangents;
    if (tangents != null) {
      final out = baked.tangents ??= Float32List(baked.vertexCount * 4);
      final flip = mirrored ? -1.0 : 1.0;
      for (var v = 0; v < count; v++) {
        final i = v * 4, o = (vertexBase + v) * 4;
        final x = tangents[i], y = tangents[i + 1], z = tangents[i + 2];
        final wx = m[0] * x + m[4] * y + m[8] * z;
        final wy = m[1] * x + m[5] * y + m[9] * z;
        final wz = m[2] * x + m[6] * y + m[10] * z;
        final length = math.sqrt(wx * wx + wy * wy + wz * wz);
        // A zero tangent means the shader derives one, and stays zero.
        final scale = length > 0 ? 1.0 / length : 0.0;
        out[o] = wx * scale;
        out[o + 1] = wy * scale;
        out[o + 2] = wz * scale;
        out[o + 3] = tangents[i + 3] * flip;
      }
    }
    final texCoords = source.texCoords;
    if (texCoords != null) {
      (baked.texCoords ??= Float32List(
        baked.vertexCount * 2,
      )).setRange(vertexBase * 2, (vertexBase + count) * 2, texCoords);
    }
    final texCoords1 = source.texCoords1;
    if (texCoords1 != null) {
      (baked.texCoords1 ??= Float32List(
        baked.vertexCount * 2,
      )).setRange(vertexBase * 2, (vertexBase + count) * 2, texCoords1);
    }
    final colors = source.colors;
    if (colors != null) {
      // Members without colors stay white.
      (baked.colors ??= Float32List(baked.vertexCount * 4)
            ..fillRange(0, baked.vertexCount * 4, 1.0))
          .setRange(vertexBase * 4, (vertexBase + count) * 4, colors);
    }
    final indices = source.indices;
    final corners = indices == null ? count : source.indexCount;
    final out = baked.indices;
    for (var c = 0; c < corners; c++) {
      // Swapping two corners of each triangle turns it over.
      final from = mirrored && c % 3 != 0 ? c + (c % 3 == 1 ? 1 : -1) : c;
      final vertex = indices == null
          ? from
          : source.wideIndices
          ? indices.getUint32(from * 4, Endian.little)
          : indices.getUint16(from * 2, Endian.little);
      out[indexBase + c] = vertexBase + vertex;
    }
  }
}
