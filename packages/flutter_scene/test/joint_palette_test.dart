// CPU tests for the joint palettes the Vulkan skinned shaders read in place
// of a joints texture: partitioning, palette packing, the fmat capacity, and
// the completion gates that keep the GPU from reading in-flight uploads.

import 'dart:typed_data';

import 'package:scene_world_3d/src/fmat/fmat.dart';
import 'package:scene_world_3d/src/fmat/fmat_emitter.dart';
import 'package:scene_world_3d/src/geometry/joint_palette.dart';
import 'package:scene_world_3d/src/importer/constants.dart';
import 'package:scene_world_3d/src/render/compute_skinning.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:flutter_test/flutter_test.dart';

// Skinned vertices whose joints and weights come from [skin], one entry per
// vertex of up to four (joint, weight) pairs.
ByteData _vertices(List<List<(int, double)>> skin) {
  final floats = Float32List(skin.length * kSkinnedPerVertexSize ~/ 4);
  for (var v = 0; v < skin.length; v++) {
    final base = v * kSkinnedPerVertexSize ~/ 4 + 18;
    for (var k = 0; k < skin[v].length; k++) {
      floats[base + k] = skin[v][k].$1.toDouble();
      floats[base + 4 + k] = skin[v][k].$2;
    }
  }
  return ByteData.sublistView(floats);
}

// [triangles] triangles over 3 vertices each, every triangle weighting
// [jointsPerTriangle] joints no other triangle uses.
({ByteData vertices, int vertexCount}) _disjointTriangles(
  int triangles,
  int jointsPerTriangle,
) {
  final skin = <List<(int, double)>>[];
  for (var t = 0; t < triangles; t++) {
    final first = t * jointsPerTriangle;
    for (var corner = 0; corner < 3; corner++) {
      final joints = [
        for (var k = 0; k < 4; k++)
          if (corner * 4 + k < jointsPerTriangle) (first + corner * 4 + k, 1.0),
      ];
      skin.add(joints.isEmpty ? [(first, 1.0)] : joints);
    }
  }
  return (vertices: _vertices(skin), vertexCount: skin.length);
}

ByteData _indices16(List<int> indices) =>
    ByteData.sublistView(Uint16List.fromList(indices));

// The triangle at [t] of [plan]'s reordered indices.
List<int> _triangle(JointPartitionPlan plan, int t) {
  final indices = plan.indices! as List<int>;
  return indices.sublist(t * 3, t * 3 + 3);
}

void main() {
  group('planJointPartitions', () {
    test('a skin within capacity is one partition in its own order', () {
      final mesh = _disjointTriangles(2, 3);
      final plan = planJointPartitions(
        vertices: mesh.vertices,
        vertexCount: mesh.vertexCount,
        indices: _indices16([0, 1, 2, 3, 4, 5]),
        indices32: false,
        first: 0,
        count: 6,
        capacity: 12,
      )!;
      expect(plan.partitions, hasLength(1));
      expect(plan.indices, isNull);
      final partition = plan.partitions.single;
      expect(partition.firstIndex, 0);
      expect(partition.indexCount, 6);
      expect(partition.joints, [0, 1, 2, 3, 4, 5]);
      for (var slot = 0; slot < 6; slot++) {
        expect(partition.remap[partition.joints[slot]], slot);
      }
    });

    test('splits past capacity and keeps every weighted joint mapped', () {
      // 10 triangles of 5 joints each is 50 joints, 12 per palette.
      final mesh = _disjointTriangles(10, 5);
      final indices = [for (var i = 0; i < 30; i++) i];
      final plan = planJointPartitions(
        vertices: mesh.vertices,
        vertexCount: mesh.vertexCount,
        indices: _indices16(indices),
        indices32: false,
        first: 0,
        count: 30,
        capacity: 12,
      )!;
      expect(plan.partitions.length, greaterThan(1));
      expect(plan.indices, isA<Uint16List>());
      var covered = 0;
      final seen = <String>{};
      for (final partition in plan.partitions) {
        expect(partition.joints.length, lessThanOrEqualTo(12));
        expect(partition.firstIndex, covered);
        covered += partition.indexCount;
        for (
          var t = partition.firstIndex ~/ 3;
          t < (partition.firstIndex + partition.indexCount) ~/ 3;
          t++
        ) {
          final triangle = _triangle(plan, t);
          seen.add(triangle.join(','));
          for (final vertex in triangle) {
            final base = vertex * kSkinnedPerVertexSize + 18 * 4;
            for (var k = 0; k < 4; k++) {
              final weight = mesh.vertices.getFloat32(
                base + 16 + k * 4,
                Endian.host,
              );
              if (weight <= 0) continue;
              final joint = mesh.vertices
                  .getFloat32(base + k * 4, Endian.host)
                  .toInt();
              final slot = partition.remap[joint];
              expect(partition.joints[slot], joint);
            }
          }
        }
      }
      expect(covered, 30);
      // Every source triangle appears exactly once.
      expect(seen, hasLength(10));
    });

    test('honors the draw window', () {
      final mesh = _disjointTriangles(4, 6);
      final plan = planJointPartitions(
        vertices: mesh.vertices,
        vertexCount: mesh.vertexCount,
        indices: _indices16([for (var i = 0; i < 12; i++) i]),
        indices32: false,
        first: 6,
        count: 6,
        capacity: 12,
      )!;
      // Triangles 2 and 3 use joints 12..23, which fill one palette.
      expect(plan.partitions, hasLength(1));
      expect(plan.partitions.single.firstIndex, 6);
      expect(plan.partitions.single.joints, [for (var j = 12; j < 24; j++) j]);
    });

    test('a vertex whose weights sum to zero uses its first joint', () {
      final vertices = _vertices([
        [(7, 0.0), (8, 0.0)],
        [(7, 0.0)],
        [(7, 0.0)],
      ]);
      final plan = planJointPartitions(
        vertices: vertices,
        vertexCount: 3,
        indices: null,
        indices32: false,
        first: 0,
        count: 3,
        capacity: 12,
      )!;
      expect(plan.partitions.single.joints, [7]);
    });

    test('reads 32-bit indices', () {
      final mesh = _disjointTriangles(3, 12);
      final plan = planJointPartitions(
        vertices: mesh.vertices,
        vertexCount: mesh.vertexCount,
        indices: ByteData.sublistView(
          Uint32List.fromList([for (var i = 0; i < 9; i++) i]),
        ),
        indices32: true,
        first: 0,
        count: 9,
        capacity: 12,
      )!;
      expect(plan.partitions, hasLength(3));
      expect(plan.indices, isA<Uint32List>());
    });

    test('gives up on a joint no remap can address', () {
      final vertices = _vertices([
        [(kJointRemapCapacity, 1.0)],
        [(0, 1.0)],
        [(0, 1.0)],
      ]);
      expect(
        planJointPartitions(
          vertices: vertices,
          vertexCount: 3,
          indices: null,
          indices32: false,
          first: 0,
          count: 3,
          capacity: 12,
        ),
        isNull,
      );
    });
  });

  group('packJointPalette', () {
    // Joint j's matrix is the identity with translation (j, 2j, 3j) and a
    // scale of j + 1 on x.
    Float32List matrices(int count) {
      final floats = Float32List(count * 16);
      for (var j = 0; j < count; j++) {
        final m = j * 16;
        floats[m] = j + 1.0;
        floats[m + 5] = 1;
        floats[m + 10] = 1;
        floats[m + 15] = 1;
        floats[m + 12] = j.toDouble();
        floats[m + 13] = 2.0 * j;
        floats[m + 14] = 3.0 * j;
      }
      return floats;
    }

    test('stores three rows per joint in slot order', () {
      final out = Float32List(4 * 12);
      packJointPalette(matrices(3), Int32List.fromList([2, 0]), 3, out);
      // Slot 0 holds joint 2.
      expect(out.sublist(0, 12), [3, 0, 0, 2, 0, 1, 0, 4, 0, 0, 1, 6]);
      // Slot 1 holds joint 0.
      expect(out.sublist(12, 24), [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0]);
      // Unused slots are identity.
      for (final o in [24, 36]) {
        expect(out.sublist(o, o + 12), [1, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1, 0]);
      }
    });

    test('maps slot to joint without a joint list', () {
      final out = Float32List(2 * 12);
      packJointPalette(matrices(5), null, 5, out);
      expect(out.sublist(12, 24), [2, 0, 0, 1, 0, 1, 0, 2, 0, 0, 1, 3]);
    });
  });

  group('fmat palette capacity', () {
    String material(String parameters) =>
        '''
material {
  name: "Wide",
  parameters: [$parameters],
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.y += material_params.p0[0].x;
  }
}
fragment {
  void Surface(inout MaterialInputs material) { PrepareMaterial(material); }
}
''';

    test('a small material keeps the default palette', () {
      final m = parseFmat(material('{ type: mat4, name: p0 }'));
      expect(skinnedVariantJointPaletteCapacity(m), 96);
      final skinned = emitVertexGlsl(m)['WideSkinnedVertex']!;
      expect(skinned, isNot(contains('FLUTTER_SCENE_JOINT_PALETTE_CAPACITY')));
    });

    test('large parameters shrink the palette to fit the stage', () {
      final params = [
        for (var i = 0; i < 20; i++) '{ type: mat4, name: p$i }',
        '{ type: float, name: f }',
        '{ type: vec3, name: v }',
      ].join(', ');
      final m = parseFmat(material(params));
      // 20 mat4s, a float, then a vec3 aligned to 16 bytes.
      expect(materialParamsDeclaredSize(m), 1280 + 4 + 12 + 12);
      final capacity = skinnedVariantJointPaletteCapacity(m);
      expect(capacity, (6208 - 704 - 1308) ~/ 48);
      expect(
        emitVertexGlsl(m)['WideSkinnedVertex'],
        startsWith(
          '// Generated from a .fmat material by flutter_scene. Do not edit.\n'
          '#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY $capacity\n',
        ),
      );
      expect(
        emitVertexGlsl(m)['WideUnskinnedVertex'],
        isNot(contains('FLUTTER_SCENE_JOINT_PALETTE_CAPACITY')),
      );
    });
  });

  group('CompletionGatedPool', () {
    test('reuses an item only once its last reader completes', () {
      final tracker = GpuSubmissionTracker();
      final pool = CompletionGatedPool<Object>(tracker);
      var made = 0;
      Object create() => made++;

      final a = pool.acquire(create);
      final frame1 = tracker.record();
      final b = pool.acquire(create);
      expect(b, isNot(a));
      final frame2 = tracker.record();
      // Neither frame completed, so a third item is made.
      final c = pool.acquire(create);
      expect(c, isNot(a));
      expect(c, isNot(b));
      tracker.record();

      tracker.complete(frame1);
      tracker.complete(frame2);
      // a's readers (through frame 1) completed; b's (through frame 2) too,
      // but a is first.
      expect(pool.acquire(create), a);
      expect(made, 3);
    });

    test('a deep queue grows the pool instead of wrapping', () {
      final tracker = GpuSubmissionTracker();
      final pool = CompletionGatedPool<Object>(tracker);
      final seen = <Object>{};
      var made = 0;
      for (var frame = 0; frame < 6; frame++) {
        expect(seen.add(pool.acquire(() => made++)), isTrue);
        tracker.record();
      }
      expect(pool.length, 6);
    });
  });

  group('upload gate', () {
    test('an upload lands with the next submission', () {
      final marker = markUpload();
      expect(uploadHasLanded(marker), isFalse);
      final landing = takeUploadLanding();
      expect(landing, isNotNull);
      var landed = false;
      landing!.then((_) => landed = true);

      final id = rendererSubmissions.record();
      expect(id, marker);
      expect(uploadHasLanded(marker), isFalse);
      rendererSubmissions.complete(id);
      expect(uploadHasLanded(marker), isTrue);
      expect(takeUploadLanding(), isNull);
      return Future<void>.delayed(Duration.zero, () => expect(landed, isTrue));
    });
  });
}
