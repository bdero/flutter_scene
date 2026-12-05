import 'dart:typed_data';

import 'package:scene_groom/scene_groom.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

GroomAsset _groom({List<int>? guideIds}) => GroomAsset(
  offsets: Uint32List.fromList([0, 3, 5]),
  positions: Float32List.fromList([
    0,
    0,
    0,
    0,
    1,
    0,
    0,
    2,
    0,
    1,
    0,
    0,
    1,
    1,
    0,
  ]),
  radii: Float32List.fromList([.1, .05, 0, .1, 0]),
  metadata: GroomMetadata(
    strandIds: [9, 21],
    groupIds: [2, 3],
    guideIds: guideIds,
    rootUvs: [.2, .3, .4, .5],
  ),
);

void main() {
  test('point and strand decimation preserve roots, tips and metadata', () {
    final groom = _groom().decimate(strandStride: 2, pointStride: 8);
    expect(groom.strandCount, 1);
    expect(groom.pointCount, 2);
    expect(groom.metadata!.strandIds, [9]);
    expect(groom.metadata!.groupIds, [2]);
    expect(groom.metadata!.rootUvs, [.2, .3]);
  });

  test('groom roots interpolate normalized skin weights from a triangle', () {
    final skin = _groom().bindRoots(
      triangles: [0, 0],
      barycentrics: [Vector3(.25, .75, 0), Vector3(1, 0, 0)],
      surfaceTriangles: Uint32List.fromList([0, 1, 2]),
      surfaceJointIndices: Uint16List.fromList([
        1,
        0,
        0,
        0,
        2,
        0,
        0,
        0,
        3,
        0,
        0,
        0,
      ]),
      surfaceJointWeights: Float32List.fromList([
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
      ]),
    );
    expect(skin.indices.sublist(0, 2), [2, 1]);
    expect(skin.weights.sublist(0, 2), [.75, .25]);
    expect(skin.indices.sublist(8, 10), [2, 1]);
    expect(skin.indices[12], 1);
    expect(skin.weights[12], 1);
  });

  test('prepared bindings cache weights and detect changed topology', () {
    final asset = _groom();
    final surface = Uint32List.fromList([0, 1, 2]);
    final binding = GroomBinding.prepare(
      asset: asset,
      triangles: [0, 0],
      barycentrics: [Vector3(.25, .75, 0), Vector3(1, 0, 0)],
      surfaceTriangles: surface,
      surfaceJointIndices: Uint16List.fromList([
        0,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        2,
        0,
        0,
        0,
      ]),
      surfaceJointWeights: Float32List.fromList([
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
        1,
        0,
        0,
        0,
      ]),
    );
    expect(binding.asset, same(asset));
    expect(binding.skinWeights.weights.sublist(0, 2), [.75, .25]);
    expect(() => binding.skinWeights.weights[0] = 0, throwsUnsupportedError);
    expect(binding.matchesSurface(surface, vertexCount: 3), isTrue);
    expect(binding.matchesSurface(surface, vertexCount: 4), isFalse);
    surface[1] = 2;
    expect(binding.matchesSurface(surface, vertexCount: 3), isFalse);
    expect(
      binding.matchesSurface(Uint32List.fromList([0, 1, 2]), vertexCount: 3),
      isTrue,
    );
    expect(() => _groom().buildGeometry(binding: binding), throwsArgumentError);
    expect(
      () => asset.buildGeometry(binding: binding, skin: binding.skinWeights),
      throwsArgumentError,
    );
  });

  test(
    'guide deformation interpolates motion and leaves unbound curves alone',
    () {
      final follower = _groom(guideIds: [21, -1]);
      final result = follower.deformFromGuides(
        _groom(),
        Float32List.fromList([0, 0, 0, 0, 1, 0, 0, 2, 0, 1, 0, 0, 3, 1, 0]),
      );
      expect(result, [0, 0, 0, 1, 1, 0, 2, 2, 0, 1, 0, 0, 1, 1, 0]);
    },
  );

  test('groom cache interpolates and optionally wraps', () {
    final cache = GroomPoseCache(
      framesPerSecond: 2,
      loop: true,
      frames: [
        Float32List.fromList([0, 1, 0]),
        Float32List.fromList([2, 1, 0]),
      ],
    );
    expect(cache.sample(.125), [.5, 1, 0]);
    expect(cache.sample(.875), [.5, 1, 0]);
    expect(cache.sample(-.125), [.5, 1, 0]);
  });

  test('guide constraints pin roots and keep tips outside colliders', () {
    final simulation = GroomGuideSimulation(
      offsets: Uint32List.fromList([0, 2]),
      restPoints: Float32List.fromList([0, 0, 0, 0, 1, 0]),
    );
    simulation.step(
      1 / 60,
      acceleration: Vector3(1, -3, 0),
      roots: Float32List.fromList([.25, 0, 0]),
      colliders: [GroomCollider(Vector3(0, 1, 0), .35)],
    );
    final points = simulation.copyPoints();
    expect(points.sublist(0, 3), [.25, 0, 0]);
    expect(
      (Vector3(points[3], points[4], points[5]) - Vector3(0, 1, 0)).length,
      greaterThanOrEqualTo(.34999),
    );
  });
}
