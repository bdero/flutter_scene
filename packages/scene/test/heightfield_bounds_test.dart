// Covers a heightfield's bounds, which span its footprint centered on the
// origin and its scaled height range.

import 'dart:typed_data';

import 'package:scene/physics.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  test('heightfield bounds span the footprint and scaled heights', () {
    final shape = HeightFieldShape(
      width: 3,
      depth: 2,
      heights: Float32List.fromList([0, 1, 2, 0, 1, 2]),
      size: Vector2(4, 2),
      heightScale: 0.5,
    );
    final aabb = shapeWorldAabb(shape, Matrix4.identity());
    expect(aabb.min.storage, [-2.0, 0.0, -1.0]);
    expect(aabb.max.storage, [2.0, 1.0, 1.0]);
  });
}
