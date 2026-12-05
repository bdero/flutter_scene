import 'dart:typed_data';

import 'package:scene_world_3d/scene.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  test('invalid visibility inputs fail before allocating buffers', () {
    final positions = Float32List.fromList([0, 0, 0, 0, 1, 0]);
    final radii = Float32List.fromList([.01, 0]);
    final pigment = Float32List.fromList([.4, .4, .4, .5, .5, .5]);
    expect(
      () => StrandVisibilityGroom(
        anchor: Node(),
        offsets: Uint32List.fromList([0, 1, 2]),
        positions: positions,
        radii: radii,
        pigment: pigment,
      ),
      throwsArgumentError,
    );
    expect(
      () => StrandVisibilityGroom(
        anchor: Node(),
        offsets: Uint32List.fromList([0, 2]),
        positions: positions,
        radii: radii,
        pigment: Float32List(0),
      ),
      throwsArgumentError,
    );
  });

  test('atlas refits preserve layer layout and validate the new bounds', () {
    final bounds = Aabb3.minMax(Vector3.zero(), Vector3.all(1));
    expect(
      () => CoatOpacityMap(bounds: bounds, depthLayers: 65),
      throwsArgumentError,
    );
    final atlas = CoatOpacityMap(
      bounds: bounds,
      resolution: 16,
      depthLayers: 64,
    );
    atlas.setBounds(Aabb3.minMax(Vector3.all(-1), Vector3.all(2)));
    expect(atlas.depthLayers, 64);
    expect(() => atlas.sampling, throwsStateError);
    expect(
      () => atlas.setBounds(Aabb3.minMax(Vector3.zero(), Vector3(1, 0, 1))),
      throwsArgumentError,
    );
  });
}
