import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' as vm;

import 'package:scene_3d/src/points/point_cloud.dart';

/// How large a sprite may grow to cover for points the budget left out.
const double kMaxPointSizeCompensation = 4.0;

/// Which chunks of a cloud one view draws, and how much of each.
@internal
class PointChunkSelection {
  /// Creates a selection sized for [chunkCount] chunks.
  PointChunkSelection(int chunkCount)
    : counts = Int32List(chunkCount),
      sizeScales = Float32List(chunkCount);

  /// Points to draw from each chunk, 0 for a culled one.
  final Int32List counts;

  /// The factor each chunk's sprites grow by, above 1 where the budget drew
  /// fewer points than cover the chunk.
  final Float32List sizeScales;

  /// The total over [counts].
  int total = 0;

  /// Chunks with a nonzero count.
  int visibleChunks = 0;
}

final Float64List _wanted = Float64List(0);
Float64List _wantedScratch = _wanted;
Float64List _weightScratch = _wanted;

/// Fills [selection] with the points of [cloud] to draw from a camera.
///
/// [viewProjection] and [model] place the cloud on a [viewport] measured in
/// pixels. A chunk outside the view draws nothing. With [adaptiveDensity], a
/// chunk draws no more points than [density] layers of [pixelSize] sprites
/// over the screen area it covers, so a distant chunk thins out.
/// [pixelSize] is null for sprites sized in world units, whose [worldSize]
/// then gives each chunk its own pixel size. The total is held to [budget]
/// (0 for no limit), each chunk's share following the area it covers.
///
/// Thinning only applies to an organized cloud, where a prefix of a chunk is
/// an even sample of it.
@internal
void selectPointChunks(
  PointCloud cloud,
  PointChunkSelection selection, {
  required vm.Matrix4 viewProjection,
  required vm.Matrix4 model,
  required double viewportWidth,
  required double viewportHeight,
  required double? pixelSize,
  double worldSize = 0.0,
  double minPixelSize = 0.0,
  double maxPixelSize = double.infinity,
  int budget = 0,
  bool adaptiveDensity = true,
  double density = 3.0,
}) {
  final chunks = cloud.chunks;
  final counts = selection.counts;
  final scales = selection.sizeScales;
  if (_wantedScratch.length < chunks.length) {
    _wantedScratch = Float64List(chunks.length);
    _weightScratch = Float64List(chunks.length);
  }
  final wanted = _wantedScratch;
  final weights = _weightScratch;

  final m = (viewProjection * model).storage;
  final vp = viewProjection.storage;
  // The projection's vertical scale, the length of the view-projection's y
  // row over its linear part, and the model's largest axis scale.
  final projectionScale = math.sqrt(
    vp[1] * vp[1] + vp[5] * vp[5] + vp[9] * vp[9],
  );
  final ms = model.storage;
  final modelScale = math.sqrt(
    math.max(
      ms[0] * ms[0] + ms[1] * ms[1] + ms[2] * ms[2],
      math.max(
        ms[4] * ms[4] + ms[5] * ms[5] + ms[6] * ms[6],
        ms[8] * ms[8] + ms[9] * ms[9] + ms[10] * ms[10],
      ),
    ),
  );
  final viewportArea = viewportWidth * viewportHeight;
  final thin = cloud.isOrganized;
  // Sprites reach past their centers, so a chunk just off screen still
  // shows.
  final marginX =
      1.0 +
      2.0 *
          (pixelSize ?? maxPixelSize.clamp(0.0, 64.0)) /
          math.max(viewportWidth, 1.0);
  final marginY =
      1.0 +
      2.0 *
          (pixelSize ?? maxPixelSize.clamp(0.0, 64.0)) /
          math.max(viewportHeight, 1.0);

  var totalWanted = 0.0;
  var totalWeight = 0.0;
  for (var c = 0; c < chunks.length; c++) {
    final chunk = chunks[c];
    counts[c] = 0;
    scales[c] = 1.0;
    wanted[c] = 0.0;
    weights[c] = 0.0;
    final lo = chunk.bounds.min, hi = chunk.bounds.max;
    // Cull a box whose corners all fall outside one side of the view.
    var left = 0, right = 0, below = 0, above = 0, behind = 0;
    for (var corner = 0; corner < 8; corner++) {
      final x = (corner & 1) == 0 ? lo.x : hi.x;
      final y = (corner & 2) == 0 ? lo.y : hi.y;
      final z = (corner & 4) == 0 ? lo.z : hi.z;
      final cx = m[0] * x + m[4] * y + m[8] * z + m[12];
      final cy = m[1] * x + m[5] * y + m[9] * z + m[13];
      final cw = m[3] * x + m[7] * y + m[11] * z + m[15];
      if (cw <= 0.0) behind++;
      if (cx < -cw * marginX) left++;
      if (cx > cw * marginX) right++;
      if (cy < -cw * marginY) below++;
      if (cy > cw * marginY) above++;
    }
    if (left == 8 || right == 8 || below == 8 || above == 8 || behind == 8) {
      continue;
    }

    // The chunk's sphere on screen. Its depth is the center's clip w, held
    // above the radius so a chunk around the eye counts as filling the view.
    final center = chunk.center;
    final w = m[3] * center.x + m[7] * center.y + m[11] * center.z + m[15];
    final radius = chunk.radius * modelScale;
    final perspective = (m[3] * m[3] + m[7] * m[7] + m[11] * m[11]) > 1e-12;
    final depth = perspective ? math.max(w, radius) : 1.0;
    final pixelsPerUnit = projectionScale * 0.5 * viewportHeight / depth;
    final radiusPixels = math.max(radius * pixelsPerUnit, 0.5);
    final area = math.min(math.pi * radiusPixels * radiusPixels, viewportArea);

    var want = chunk.count.toDouble();
    if (thin && adaptiveDensity) {
      final sprite =
          pixelSize ??
          (worldSize * modelScale * pixelsPerUnit).clamp(
            math.max(minPixelSize, 1.0),
            math.max(maxPixelSize, 1.0),
          );
      final spriteArea = math.max(sprite * sprite, 1.0);
      want = math.min(want, math.max(density * area / spriteArea, 1.0));
    }
    wanted[c] = want;
    weights[c] = area;
    totalWanted += want;
    totalWeight += area;
  }

  var remaining = budget > 0 && thin ? budget.toDouble() : double.infinity;
  if (totalWanted <= remaining) {
    // Everything wanted fits.
    var total = 0, visible = 0;
    for (var c = 0; c < chunks.length; c++) {
      if (wanted[c] <= 0.0) continue;
      final n = wanted[c].ceil().clamp(1, chunks[c].count);
      counts[c] = n;
      total += n;
      visible++;
    }
    selection
      ..total = total
      ..visibleChunks = visible;
    return;
  }

  // Share the budget by covered area. A chunk that wants less than its share
  // returns the rest, which the next round hands to the others.
  for (
    var round = 0;
    round < 4 && remaining > 0.5 && totalWeight > 0;
    round++
  ) {
    final perWeight = remaining / totalWeight;
    var given = 0.0;
    var openWeight = 0.0;
    for (var c = 0; c < chunks.length; c++) {
      final want = wanted[c];
      if (want <= 0.0 || counts[c] >= want) continue;
      final share = weights[c] * perWeight;
      final take = math.min(share, want - counts[c]);
      final n = take.floor();
      counts[c] += n;
      given += n;
      if (counts[c] < want.floor()) openWeight += weights[c];
    }
    remaining -= given;
    totalWeight = openWeight;
    if (given < 1.0) break;
  }

  var total = 0, visible = 0;
  for (var c = 0; c < chunks.length; c++) {
    final want = wanted[c];
    if (want <= 0.0) continue;
    // A visible chunk keeps at least one point, so it never blinks out.
    final n = counts[c].clamp(1, chunks[c].count);
    counts[c] = n;
    total += n;
    visible++;
    scales[c] = math
        .sqrt(want / n)
        .clamp(1.0, kMaxPointSizeCompensation)
        .toDouble();
  }
  selection
    ..total = total
    ..visibleChunks = visible;
}
