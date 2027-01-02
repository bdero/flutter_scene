import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/points/point_cloud.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/points/point_lod.dart';
import 'package:vector_math/vector_math.dart';

PointCloud _slab(int count, {int chunkSize = 1024, bool organized = true}) {
  final random = math.Random(5);
  final positions = Float32List(count * 3);
  for (var i = 0; i < count; i++) {
    positions[i * 3] = random.nextDouble() * 20 - 10;
    positions[i * 3 + 1] = random.nextDouble() * 0.2;
    positions[i * 3 + 2] = random.nextDouble() * 20 - 10;
  }
  return organized
      ? PointCloud.organized(positions: positions, chunkSize: chunkSize)
      : PointCloud.fromArrays(positions: positions, chunkSize: chunkSize);
}

Matrix4 _viewProjection(Vector3 eye, Vector3 target, {double aspect = 1.0}) =>
    makePerspectiveMatrix(math.pi / 3, aspect, 0.1, 1000.0) *
    makeViewMatrix(eye, target, Vector3(0, 1, 0));

PointChunkSelection _select(
  PointCloud cloud,
  Matrix4 viewProjection, {
  int budget = 0,
  bool adaptiveDensity = false,
  double pixelSize = 2.0,
  double viewport = 800,
}) {
  final selection = PointChunkSelection(cloud.chunks.length);
  selectPointChunks(
    cloud,
    selection,
    viewProjection: viewProjection,
    model: Matrix4.identity(),
    viewportWidth: viewport,
    viewportHeight: viewport,
    pixelSize: pixelSize,
    budget: budget,
    adaptiveDensity: adaptiveDensity,
  );
  return selection;
}

void main() {
  final cloud = _slab(64 * 1024);

  test('with no limits a view of the whole cloud draws all of it', () {
    final selection = _select(
      cloud,
      _viewProjection(Vector3(0, 30, 0.01), Vector3.zero()),
    );
    expect(selection.total, cloud.count);
    expect(selection.visibleChunks, cloud.chunks.length);
    expect(selection.sizeScales.every((s) => s == 1.0), isTrue);
  });

  test('chunks outside the view draw nothing', () {
    // Looking away from the cloud.
    final away = _select(
      cloud,
      _viewProjection(Vector3(0, 5, 30), Vector3(0, 5, 60)),
    );
    expect(away.total, 0);
    expect(away.visibleChunks, 0);

    // Close above one corner, most of the slab is off screen.
    final corner = _select(
      cloud,
      _viewProjection(Vector3(9, 2, 9), Vector3(9, 0, 9.01)),
    );
    expect(corner.visibleChunks, greaterThan(0));
    expect(corner.visibleChunks, lessThan(cloud.chunks.length ~/ 2));
  });

  test('the budget caps the total and enlarges the sprites', () {
    const budget = 8000;
    final selection = _select(
      cloud,
      _viewProjection(Vector3(0, 30, 0.01), Vector3.zero()),
      budget: budget,
    );
    // Every visible chunk keeps at least one point, so allow that slack.
    expect(selection.total, lessThanOrEqualTo(budget + cloud.chunks.length));
    expect(selection.total, greaterThan(budget * 0.8));
    expect(selection.visibleChunks, cloud.chunks.length);
    expect(selection.sizeScales.any((s) => s > 1.5), isTrue);
    expect(
      selection.sizeScales.every((s) => s <= kMaxPointSizeCompensation),
      isTrue,
    );
  });

  test('the budget favors the chunks that cover more of the screen', () {
    // From low at one edge, near chunks cover far more pixels than far ones.
    final selection = _select(
      cloud,
      _viewProjection(Vector3(0, 1.5, 12), Vector3(0, 0, 0)),
      budget: 6000,
    );
    var nearest = 0, farthest = 0;
    var nearZ = double.negativeInfinity, farZ = double.infinity;
    for (var c = 0; c < cloud.chunks.length; c++) {
      if (selection.counts[c] == 0) continue;
      final z = cloud.chunks[c].center.z;
      if (z > nearZ) {
        nearZ = z;
        nearest = selection.counts[c];
      }
      if (z < farZ) {
        farZ = z;
        farthest = selection.counts[c];
      }
    }
    expect(nearest, greaterThan(farthest * 2));
  });

  test('adaptive density thins a distant cloud and keeps a near one', () {
    final far = _select(
      cloud,
      _viewProjection(Vector3(0, 600, 0.01), Vector3.zero()),
      adaptiveDensity: true,
    );
    expect(far.visibleChunks, cloud.chunks.length);
    expect(far.total, lessThan(cloud.count ~/ 20));

    final near = _select(
      cloud,
      _viewProjection(Vector3(0, 20, 0.01), Vector3.zero()),
      adaptiveDensity: true,
    );
    expect(near.total, greaterThan(far.total * 10));
  });

  test('a cloud in the order given is culled but never thinned', () {
    final raw = _slab(16 * 1024, organized: false);
    final selection = _select(
      raw,
      _viewProjection(Vector3(0, 600, 0.01), Vector3.zero()),
      budget: 100,
      adaptiveDensity: true,
    );
    expect(selection.total, raw.count);
  });
}
