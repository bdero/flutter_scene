import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:scene_groom/scene_groom.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

GroomRoot root(int id, int group, Vector3 position, {Vector2? uv}) => GroomRoot(
  id: id,
  group: group,
  position: position,
  normal: Vector3(0, 0, 1),
  tangent: Vector3(1, 0, 0),
  uv: uv,
);

void main() {
  test('painted UV masks filter bilinearly and retain stable IDs', () {
    final mask = GroomMaskMap(2, 2, [0, 1, 0, 1]);
    expect(mask.sample(Vector2(.25, .6)), .25);
    expect(mask.keepsRoot(Vector2(0, 1), 32), isFalse);
    expect(mask.keepsRoot(Vector2(1, 1), 32), isTrue);
    final one = [
      for (var i = 0; i < 50; i++) mask.keepsRoot(Vector2(.25, .5), i),
    ];
    expect(one, [
      for (var i = 0; i < 50; i++) mask.keepsRoot(Vector2(.25, .1), i),
    ]);
    expect(one, containsAll([false, true]));
  });

  test('painted clearance can exclude only points inside a volume', () {
    final exclusion = GroomClearance.fromUvMap(
      GroomMaskMap(1, 1, [0]),
      (point) => point.z > .4 && point.z < .6 ? Vector2.zero() : null,
    );
    expect(exclusion.sample(Vector3.zero()), 1);
    expect(exclusion.sampleSegment(Vector3.zero(), Vector3(0, 0, 1)), 0);
  });

  test('guides interpolate within a layer and clamp against exclusions', () {
    final a = root(9, 0, Vector3(-1, 0, 0));
    final b = root(3, 0, Vector3(1, 0, 0));
    final guard = root(11, 1, Vector3.zero());
    final field = GroomGuideField([
      GroomGuide(a, [a.position, a.position + Vector3(0, 0, 1)]),
      GroomGuide(b, [b.position, b.position + Vector3(0, 0, 3)]),
      GroomGuide(guard, [guard.position, guard.position + Vector3(0, 0, 10)]),
    ]);
    final follower = root(42, 0, Vector3.zero(), uv: Vector2(.5, .5));
    final straight = GroomGuideLayer(clump: 0, lengthVariation: 0);
    final clumped = GroomGuideLayer(clump: .9, lengthVariation: 0);
    expect(
      field.follower(follower, straight, points: 2)!.last.z,
      closeTo(2, 1e-5),
    );
    expect(
      field.follower(follower, clumped, points: 2)!.last.x,
      greaterThan(0),
    );
    final mask = GroomClearance(
      (p) => p.z > .84 && p.z < 1.16 ? 0 : 1,
      maximumStep: .025,
    );
    expect(mask.sampleSegment(Vector3.zero(), Vector3(0, 0, 2)), 0);
    final asset = field.build(
      [follower],
      {0: GroomGuideLayer(clump: 0, lengthVariation: 0, clearance: mask)},
      points: 5,
    );
    expect(asset.pointCount, 2);
    expect(asset.metadata!.guideIds, [3]);
    expect(asset.metadata!.rootUvs, [.5, .5]);
  });

  test('reduced grooms preserve all groups and have nested stable subsets', () {
    final offsets = Uint32List.fromList(List.generate(9, (i) => i * 2));
    final asset = GroomAsset(
      offsets: offsets,
      positions: Float32List.fromList(
        List.generate(48, (i) => (i % 3 == 2 ? i / 3 : 0).toDouble()),
      ),
      radii: Float32List.fromList(List.filled(16, .01)),
      metadata: GroomMetadata(
        strandIds: [9, 3, 4, 17, 22, 21, 14, 8],
        groupIds: [0, 0, 0, 0, 1, 1, 1, 2],
      ),
    );
    final medium = asset.reducedDetail(fraction: .5);
    final low = asset.reducedDetail(fraction: .25);
    expect(low.metadata!.groupIds!.toSet(), {0, 1, 2});
    expect(medium.metadata!.strandIds, containsAll(low.metadata!.strandIds));
    expect(low.pointCount, 6);
    expect(
      low.metadata!.strandIds,
      asset.reducedDetail(fraction: .25).metadata!.strandIds,
    );
  });

  test('STR2 gzip decodes to an asset and rejects malformed topology', () {
    final data = ByteData(64)
      ..setUint32(0, 0x32525453, Endian.little)
      ..setUint32(4, 1, Endian.little)
      ..setUint32(8, 2, Endian.little)
      ..setUint32(16, 2, Endian.little)
      ..setFloat32(32, .25, Endian.little)
      ..setFloat32(40, 1, Endian.little)
      ..setUint16(52, 4096, Endian.little);
    final bytes = data.buffer.asUint8List();
    final cache = GroomArchive.fromGZip(GZipEncoder().encode(bytes));
    final point = Vector3.zero();
    cache.readPosition(1, point);
    expect(point.y, 1);
    expect(cache.radius(0), .25);
    expect(cache.opticalDepth(0, 0), .5);
    expect(cache.toAsset().strandCount, 1);
    data.setUint32(16, 1, Endian.little);
    expect(() => GroomArchive.fromBytes(data), throwsFormatException);
  });
}
