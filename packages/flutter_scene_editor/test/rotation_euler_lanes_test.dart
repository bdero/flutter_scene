// Covers the euler unwrapping the curve editor uses to present quaternion
// rotation tracks as three editable lanes. Without unwrapping, adjacent keys
// either side of the +/-180 seam draw as a 360-degree cliff.

import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// ignore: implementation_imports
import 'package:flutter_scene_editor/src/inspector/euler.dart';

void main() {
  test('euler degrees round-trip through a quaternion', () {
    for (final euler in [
      Vector3(0, 0, 0),
      Vector3(30, 0, 0),
      Vector3(0, 45, 0),
      Vector3(0, 0, 90),
      Vector3(15, 25, 35),
    ]) {
      final back = quaternionToEulerXyzDegrees(
        eulerXyzDegreesToQuaternion(euler),
      );
      expect(back.x, closeTo(euler.x, 1e-4), reason: '$euler');
      expect(back.y, closeTo(euler.y, 1e-4), reason: '$euler');
      expect(back.z, closeTo(euler.z, 1e-4), reason: '$euler');
    }
  });

  test('a full turn decomposes to an equivalent rotation', () {
    // 370 degrees is the same orientation as 10; the raw decomposition wraps,
    // which is exactly why the lane builder unwraps against the previous key.
    final q = eulerXyzDegreesToQuaternion(Vector3(0, 0, 370));
    final back = quaternionToEulerXyzDegrees(q);
    expect(back.z, closeTo(10, 1e-4));
  });
}
