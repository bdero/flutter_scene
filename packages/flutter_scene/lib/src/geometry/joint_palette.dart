import 'dart:typed_data';

import 'package:flutter_scene/src/base/foundation.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/importer/constants.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:flutter_scene/src/shaders.dart';

// Joint palettes for skinned shaders that read their joints from uniform
// blocks (flutter_scene_joint_palette.glsl) instead of a joints texture.
//
// TODO(vulkan-vertex-barrier): Impeller's Vulkan backend never makes a texture
// upload visible to the vertex stage (flutter/flutter#193371, fixed by
// flutter/flutter#197569), so the Vulkan shaders read joints from uniform
// blocks. Delete this file and its callers with the shader path once the
// minimum Flutter carries the fix.

/// The skin joints a `JointRemap` block can map, one byte each.
const int kJointRemapCapacity = 512;

/// Bytes of one joint in a palette: three affine rows of four floats.
const int kJointPaletteStride = 48;

/// The fewest joints a palette may hold, so one triangle (three vertices of
/// four joints each) always fits a partition.
const int kMinJointPaletteCapacity = 12;

final Expando<int> _capacityByShader = Expando('joint palette capacity');

/// The joints [shader]'s `JointPalette` block holds, or 0 when the shader
/// reads a joints texture instead.
int jointPaletteCapacity(gpu.Shader shader) => _capacityByShader[shader] ??=
    (shader.cachedUniformSlot('JointPalette').sizeInBytes ?? 0) ~/
    kJointPaletteStride;

/// Whether the engine's skinned shaders read joints from palettes on this
/// device, so the joints texture is uploaded only for a draw that binds it.
bool get engineSkinsFromJointPalettes =>
    jointPaletteCapacity(baseShaderLibrary['SkinnedVertex']!) > 0;

/// One draw's worth of a skinned mesh whose joints fit a palette.
@immutable
class JointPartition {
  const JointPartition({
    required this.joints,
    required this.remap,
    required this.firstIndex,
    required this.indexCount,
  });

  /// The skin joint in each palette slot, in slot order.
  final Int32List joints;

  /// The palette slot of each skin joint (zero for joints this partition
  /// does not use), [kJointRemapCapacity] bytes.
  final Uint8List remap;

  /// This partition's range in [JointPartitionPlan.indices].
  final int firstIndex;
  final int indexCount;
}

/// A skinned mesh split into [partitions] whose joints each fit a palette.
@immutable
class JointPartitionPlan {
  const JointPartitionPlan(this.partitions, this.indices);

  final List<JointPartition> partitions;

  /// The drawn triangles reordered so each partition's are contiguous, or
  /// null when one partition covers them in their original order.
  final TypedData? indices;
}

/// Splits the triangles in `[first, first + count)` of [indices] (or of the
/// vertices themselves when [indices] is null) into partitions whose weighted
/// joints each fit [capacity] palette slots, greedily first fit in triangle
/// order.
///
/// [vertices] is the 104-byte skinned layout and [indices] holds 32-bit
/// indices when [indices32], 16-bit otherwise. Returns null when a weighted
/// joint lies past [kJointRemapCapacity], which no remap can address.
JointPartitionPlan? planJointPartitions({
  required ByteData vertices,
  required int vertexCount,
  required ByteData? indices,
  required bool indices32,
  required int first,
  required int count,
  required int capacity,
}) {
  assert(capacity >= kMinJointPaletteCapacity);
  int indexAt(int i) => indices == null
      ? i
      : indices32
      ? indices.getUint32(i * 4, Endian.host)
      : indices.getUint16(i * 2, Endian.host);
  final triangleCount = count ~/ 3;

  // Per partition, the slot of each skin joint (-1 when absent).
  final slotsOf = <Int16List>[];
  final jointsOf = <List<int>>[];
  final trianglesOf = <List<int>>[];
  final triangleJoints = List<int>.filled(12, 0);

  for (var t = 0; t < triangleCount; t++) {
    var jointCount = 0;
    for (var corner = 0; corner < 3; corner++) {
      final vertex = indexAt(first + t * 3 + corner);
      if (vertex >= vertexCount) continue;
      final base = vertex * kSkinnedPerVertexSize + 18 * 4;
      var weightSum = 0.0;
      for (var k = 0; k < 4; k++) {
        weightSum += vertices.getFloat32(base + 16 + k * 4, Endian.host);
      }
      for (var k = 0; k < 4; k++) {
        final weight = vertices.getFloat32(base + 16 + k * 4, Endian.host);
        // The shader falls back to the first joint when the weights sum to
        // zero, so that joint is weighted then.
        final weighted = weightSum > 0.0 ? weight > 0.0 : k == 0;
        if (!weighted) continue;
        final joint = vertices.getFloat32(base + k * 4, Endian.host).toInt();
        if (joint < 0) continue;
        if (joint >= kJointRemapCapacity) return null;
        var seen = false;
        for (var i = 0; i < jointCount; i++) {
          if (triangleJoints[i] == joint) {
            seen = true;
            break;
          }
        }
        if (!seen) triangleJoints[jointCount++] = joint;
      }
    }

    var target = -1;
    for (var p = 0; p < slotsOf.length && target < 0; p++) {
      final slots = slotsOf[p];
      var added = 0;
      for (var i = 0; i < jointCount; i++) {
        if (slots[triangleJoints[i]] < 0) added++;
      }
      if (jointsOf[p].length + added <= capacity) target = p;
    }
    if (target < 0) {
      target = slotsOf.length;
      slotsOf.add(
        Int16List(kJointRemapCapacity)..fillRange(0, kJointRemapCapacity, -1),
      );
      jointsOf.add(<int>[]);
      trianglesOf.add(<int>[]);
    }
    final slots = slotsOf[target];
    final joints = jointsOf[target];
    for (var i = 0; i < jointCount; i++) {
      final joint = triangleJoints[i];
      if (slots[joint] >= 0) continue;
      slots[joint] = joints.length;
      joints.add(joint);
    }
    trianglesOf[target].add(t);
  }

  if (slotsOf.isEmpty) {
    return JointPartitionPlan([
      JointPartition(
        joints: Int32List(0),
        remap: Uint8List(kJointRemapCapacity),
        firstIndex: first,
        indexCount: count,
      ),
    ], null);
  }

  final single = slotsOf.length == 1;
  final wide = indices32 || vertexCount > 0xFFFF;
  final reordered = single
      ? null
      : (wide ? Uint32List(triangleCount * 3) : Uint16List(triangleCount * 3));
  final partitions = <JointPartition>[];
  var cursor = 0;
  for (var p = 0; p < slotsOf.length; p++) {
    final remap = Uint8List(kJointRemapCapacity);
    final joints = jointsOf[p];
    for (var slot = 0; slot < joints.length; slot++) {
      remap[joints[slot]] = slot;
    }
    final triangles = trianglesOf[p];
    final start = cursor;
    if (reordered != null) {
      for (final t in triangles) {
        for (var corner = 0; corner < 3; corner++) {
          (reordered as List<int>)[cursor++] = indexAt(first + t * 3 + corner);
        }
      }
    }
    partitions.add(
      JointPartition(
        joints: Int32List.fromList(joints),
        remap: remap,
        firstIndex: single ? first : start,
        indexCount: single ? count : triangles.length * 3,
      ),
    );
  }
  return JointPartitionPlan(partitions, reordered);
}

/// Packs [matrices] (16 floats per joint, column major) into [out] as a
/// palette of three affine rows per joint, slot `s` holding joint
/// `joints[s]`, or joint `s` when [joints] is null. Slots past the joints
/// hold identity.
void packJointPalette(
  Float32List matrices,
  Int32List? joints,
  int jointCount,
  Float32List out,
) {
  final capacity = out.length ~/ 12;
  final used =
      joints?.length ?? (jointCount < capacity ? jointCount : capacity);
  for (var slot = 0; slot < capacity; slot++) {
    final o = slot * 12;
    if (slot >= used) {
      out
        ..[o] = 1
        ..[o + 1] = 0
        ..[o + 2] = 0
        ..[o + 3] = 0
        ..[o + 4] = 0
        ..[o + 5] = 1
        ..[o + 6] = 0
        ..[o + 7] = 0
        ..[o + 8] = 0
        ..[o + 9] = 0
        ..[o + 10] = 1
        ..[o + 11] = 0;
      continue;
    }
    final joint = joints == null ? slot : joints[slot];
    final m = joint * 16;
    if (joint >= jointCount || m + 16 > matrices.length) {
      out.fillRange(o, o + 12, 0);
      out[o] = out[o + 5] = out[o + 10] = 1;
      continue;
    }
    for (var row = 0; row < 3; row++) {
      final r = o + row * 4;
      out[r] = matrices[m + row];
      out[r + 1] = matrices[m + 4 + row];
      out[r + 2] = matrices[m + 8 + row];
      out[r + 3] = matrices[m + 12 + row];
    }
  }
}
