import 'dart:typed_data';

import 'package:scene_core/gpu.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart';
import 'package:scene_core/src/gpu/indirect_buffer.dart';
import 'package:test/test.dart';

final class _Buffer extends DeviceBuffer {
  @override
  int get sizeInBytes => 64;
  @override
  bool isValid = true;
  @override
  StorageMode get storageMode => .hostVisible;
  @override
  bool overwrite(ByteData sourceBytes, {int destinationOffsetInBytes = 0}) =>
      throw UnimplementedError();
  @override
  void flush({int offsetInBytes = 0, int lengthInBytes = -1}) {}
}

void main() {
  test('local indices, subviews, stable IDs and disjoint LOD segments', () {
    final b = IndexedGeometryBuilder(vertexStride: 4);
    final data = Uint32List.fromList([7, 8, 9, 10]);
    expect(b.add(Uint32List.sublistView(data, 1), [2, 1, 0]), 0);
    data[1] = 15;
    expect(b.add(data, [0, 1, 2, 2, 3, 0]), 1);
    final mesh = b.build();
    expect(Uint32List.sublistView(mesh.vertices), [8, 9, 10, 7, 15, 9, 10]);
    expect(mesh.indices, [2, 1, 0, 3, 4, 5, 5, 6, 3]);
    expect(mesh.drawTemplates(12), [3, 0, 0, 12, 6, 3, 12, 12]);
    expect(() => mesh.drawTemplates(0x80000000), throwsRangeError);
  });

  test('bad input does not partially append geometry', () {
    final b = IndexedGeometryBuilder(vertexStride: 8);
    final vertices = Float32List(6);
    expect(() => b.add(vertices, [0, 1, 3]), throwsRangeError);
    expect(() => b.add(vertices, [0, 1]), throwsArgumentError);
    expect(() => b.add(Float32List(5), [0, 1, 2]), throwsArgumentError);
    expect(() => b.build(), throwsStateError);
    expect(b.add(vertices, [0, 1, 2]), 0);
  });

  test('material records contain complete vec4 rows', () {
    expect(MaterialTable(Float32List(16), vectorsPerMaterial: 2).length, 2);
    expect(
      () => MaterialTable(Float32List(12), vectorsPerMaterial: 2),
      throwsArgumentError,
    );
    expect(() => MaterialTable(Float32List(0)), throwsArgumentError);
  });

  test('draw capacity and count respect view offsets, stride and lifetime', () {
    final buffer = _Buffer();
    BufferView view(int offset, int length) =>
        BufferView(buffer, offsetInBytes: offset, lengthInBytes: length);
    IndexedDrawList list(BufferView args, [BufferView? count]) =>
        IndexedDrawList(indices: view(0, 12), arguments: args, count: count);
    expect(IndexedDrawList.stride, DrawIndexedIndirectArgs.byteSize);
    expect(list(view(16, 40), view(60, 4)).capacity, 2);
    expect(list(view(0, 20)).count, isNull);
    for (final invalid in [
      view(2, 20),
      view(0, 0),
      view(-4, 20),
      view(0, 24),
      view(8, 60),
    ]) {
      expect(() => list(invalid), throwsArgumentError);
    }
    expect(() => list(view(0, 20), view(62, 4)), throwsArgumentError);
    buffer.isValid = false;
    expect(() => list(view(0, 20)), throwsStateError);
  });
}
