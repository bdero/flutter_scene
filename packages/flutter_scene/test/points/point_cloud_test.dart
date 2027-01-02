import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/points/point_cloud.dart';

({Float32List positions, Uint8List colors}) _randomPoints(int count, int seed) {
  final random = math.Random(seed);
  final positions = Float32List(count * 3);
  final colors = Uint8List(count * 3);
  for (var i = 0; i < count * 3; i++) {
    positions[i] = random.nextDouble() * 20 - 10;
    colors[i] = random.nextInt(256);
  }
  return (positions: positions, colors: colors);
}

void main() {
  test('fromArrays keeps the order and packs colors as 24-bit numbers', () {
    final cloud = PointCloud.fromArrays(
      positions: Float32List.fromList([1, 2, 3, 4, 5, 6]),
      colors: Uint8List.fromList([255, 128, 0, 1, 2, 3]),
    );
    expect(cloud.count, 2);
    expect(cloud.hasColors, isTrue);
    expect(cloud.isOrganized, isFalse);
    expect(cloud.positionAt(1).storage, [4, 5, 6]);
    expect(cloud.colorAt(0), 0xFF8000);
    expect(cloud.colorAt(1), 0x010203);
    expect(cloud.bounds!.min.storage, [1, 2, 3]);
    expect(cloud.bounds!.max.storage, [4, 5, 6]);
  });

  test('a cloud without colors reads white', () {
    final cloud = PointCloud.fromArrays(
      positions: Float32List.fromList([0, 0, 0]),
    );
    expect(cloud.hasColors, isFalse);
    expect(cloud.colorAt(0), 0xFFFFFF);
  });

  test('mismatched arrays are rejected', () {
    expect(
      () => PointCloud.fromArrays(positions: Float32List(4)),
      throwsArgumentError,
    );
    expect(
      () => PointCloud.fromArrays(
        positions: Float32List(6),
        colors: Uint8List(3),
      ),
      throwsArgumentError,
    );
  });

  test('organizing keeps every point and its color', () {
    final source = _randomPoints(5000, 1);
    final cloud = PointCloud.organized(
      positions: source.positions,
      colors: source.colors,
      chunkSize: 512,
      keepSourceIndices: true,
    );
    expect(cloud.count, 5000);
    expect(cloud.isOrganized, isTrue);
    expect(cloud.chunks, hasLength(10));
    final indices = cloud.sourceIndices!;
    expect(indices.toSet(), hasLength(5000));
    for (var i = 0; i < cloud.count; i += 37) {
      final s = indices[i] * 3;
      expect(cloud.positionAt(i).storage, [
        source.positions[s],
        source.positions[s + 1],
        source.positions[s + 2],
      ]);
      expect(
        cloud.colorAt(i),
        source.colors[s] * 65536 +
            source.colors[s + 1] * 256 +
            source.colors[s + 2],
      );
    }
  });

  test('chunks are spatially compact', () {
    final source = _randomPoints(1 << 15, 2);
    final cloud = PointCloud.organized(
      positions: source.positions,
      chunkSize: 512,
    );
    // 64 chunks of a 20 unit cube, whose own radius is 17. A chunk cut along
    // a Morton curve covers about a cell and its neighbor, where a chunk of
    // the source order spans the whole cube.
    var total = 0.0;
    for (final chunk in cloud.chunks) {
      total += chunk.radius;
    }
    expect(total / cloud.chunks.length, lessThan(8.0));
    final unordered = PointCloud.fromArrays(
      positions: source.positions,
      chunkSize: 512,
    );
    expect(unordered.chunks.first.radius, greaterThan(15.0));
  });

  test('a prefix of a chunk samples it evenly', () {
    // Points on a line along x. After organizing, the first tenth of a chunk
    // should spread over the chunk's whole x range rather than one end.
    const count = 4096;
    final positions = Float32List(count * 3);
    for (var i = 0; i < count; i++) {
      positions[i * 3] = i.toDouble();
    }
    final cloud = PointCloud.organized(positions: positions, chunkSize: count);
    final chunk = cloud.chunks.single;
    var lo = double.infinity, hi = double.negativeInfinity;
    for (var i = 0; i < count ~/ 10; i++) {
      final x = cloud.positionAt(chunk.start + i).x;
      lo = math.min(lo, x);
      hi = math.max(hi, x);
    }
    expect(hi - lo, greaterThan(count * 0.9));
  });

  test('organizing is deterministic', () {
    final source = _randomPoints(3000, 3);
    final a = organizePoints(source.positions, source.colors, chunkSize: 256);
    final b = organizePoints(source.positions, source.colors, chunkSize: 256);
    expect(a.packed, b.packed);
    // Pinned so the order cannot drift between the VM and the web.
    var hash = 0;
    for (var i = 0; i < a.count; i += 97) {
      hash = (hash * 31 + (a.packed[i * 4] * 1000).round()) & 0xFFFFFF;
    }
    expect(hash, _expectedOrderHash);
  });

  test('organize works off the calling thread', () async {
    final source = _randomPoints(2000, 4);
    final cloud = await PointCloud.organize(
      positions: source.positions,
      colors: source.colors,
      chunkSize: 500,
    );
    expect(cloud.count, 2000);
    expect(cloud.chunks, hasLength(4));
  });
}

const int _expectedOrderHash = 3285460;
