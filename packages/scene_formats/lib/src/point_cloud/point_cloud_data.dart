import 'dart:math' as math;
import 'dart:typed_data';

import '../up_axis.dart';

/// The point cloud file formats this package reads.
/// {@category Point clouds}
enum PointCloudFormat {
  /// PLY with a `vertex` element and no faces, ASCII or binary.
  ply,

  /// The Point Cloud Data format, `ascii`, `binary` or `binary_compressed`.
  pcd,

  /// Text with a point a line, `x y z` and optional intensity and color.
  xyz,

  /// ASPRS LAS versions 1.0 to 1.4, point formats 0 to 10, uncompressed.
  las,
}

/// Options for the point cloud readers.
/// {@category Point clouds}
class PointCloudReadOptions {
  const PointCloudReadOptions({
    this.maxPoints,
    this.recenter = true,
    this.sourceUpAxis = UpAxis.y,
  }) : assert(maxPoints == null || maxPoints > 0);

  /// The most points to keep, the cloud's budget. A file with more is read
  /// at an even stride, every second point, every third, and so on, so what
  /// is kept still covers the whole cloud. Null keeps every point.
  final int? maxPoints;

  /// Whether to subtract the center of the cloud's bounds from every point,
  /// reported as [PointCloudData.originX] and the other two.
  ///
  /// Positions are stored as 32-bit floats, which hold about seven digits.
  /// Survey coordinates run to millions of meters, so without this a point
  /// would land meters from where it belongs.
  final bool recenter;

  /// The up axis the file was written with. Scans are usually Z-up.
  final UpAxis sourceUpAxis;
}

/// The points of a file, positions and what else it carried.
/// {@category Point clouds}
class PointCloudData {
  /// Wraps arrays a reader filled.
  PointCloudData({
    required this.count,
    required this.sourceCount,
    required this.positions,
    this.colors,
    this.intensities,
    this.originX = 0,
    this.originY = 0,
    this.originZ = 0,
  }) : assert(positions.length == count * 3),
       assert(colors == null || colors.length == count * 3),
       assert(intensities == null || intensities.length == count);

  /// How many points were kept.
  final int count;

  /// How many points the file holds, more than [count] when
  /// [PointCloudReadOptions.maxPoints] thinned it.
  final int sourceCount;

  /// `x, y, z` per point, Y-up, relative to the origin.
  final Float32List positions;

  /// `r, g, b` per point as bytes, or null when the file has no colors.
  /// Scans store display-referred (sRGB) color.
  final Uint8List? colors;

  /// A return strength per point from 0 to 1, or null when the file has
  /// none.
  final Float32List? intensities;

  /// What was subtracted from every x, y and z, in the cloud's Y-up frame.
  /// Add them back, in double precision, for a point's place in the file's
  /// own coordinates. Zero unless [PointCloudReadOptions.recenter] is set.
  final double originX, originY, originZ;
}

/// Collects points in double precision, then thins nothing itself (the
/// readers stride), recenters and converts.
class PointCloudBuilder {
  /// A builder for [count] points kept out of [sourceCount].
  PointCloudBuilder(
    this.count,
    this.sourceCount, {
    bool colors = false,
    bool intensities = false,
  }) : _xyz = Float64List(count * 3),
       _colors = colors ? Uint8List(count * 3) : null,
       _intensities = intensities ? Float32List(count) : null;

  /// Points kept.
  final int count;

  /// Points in the file.
  final int sourceCount;

  final Float64List _xyz;
  final Uint8List? _colors;
  final Float32List? _intensities;

  /// Sets the position of point [index].
  void setPosition(int index, double x, double y, double z) {
    final o = index * 3;
    _xyz[o] = x;
    _xyz[o + 1] = y;
    _xyz[o + 2] = z;
  }

  /// Sets the color of point [index], each channel 0 to 255.
  void setColor(int index, int r, int g, int b) {
    final o = index * 3;
    final colors = _colors!;
    colors[o] = r;
    colors[o + 1] = g;
    colors[o + 2] = b;
  }

  /// Sets the intensity of point [index], 0 to 1.
  void setIntensity(int index, double value) => _intensities![index] = value;

  /// The finished cloud.
  PointCloudData build(PointCloudReadOptions options) {
    var ox = 0.0, oy = 0.0, oz = 0.0;
    if (options.recenter && count > 0) {
      var minX = double.infinity, minY = double.infinity;
      var minZ = double.infinity;
      var maxX = double.negativeInfinity, maxY = double.negativeInfinity;
      var maxZ = double.negativeInfinity;
      for (var i = 0; i < count * 3; i += 3) {
        final x = _xyz[i], y = _xyz[i + 1], z = _xyz[i + 2];
        // A scanner writes a point it could not measure as NaN.
        if (x.isNaN || y.isNaN || z.isNaN) continue;
        minX = math.min(minX, x);
        maxX = math.max(maxX, x);
        minY = math.min(minY, y);
        maxY = math.max(maxY, y);
        minZ = math.min(minZ, z);
        maxZ = math.max(maxZ, z);
      }
      if (minX.isFinite) {
        ox = (minX + maxX) / 2;
        oy = (minY + maxY) / 2;
        oz = (minZ + maxZ) / 2;
      }
    }
    final positions = Float32List(count * 3);
    for (var i = 0; i < count * 3; i += 3) {
      positions[i] = _xyz[i] - ox;
      positions[i + 1] = _xyz[i + 1] - oy;
      positions[i + 2] = _xyz[i + 2] - oz;
    }
    if (options.sourceUpAxis == UpAxis.z) {
      rotateZUpToYUp(positions);
      final y = oy;
      oy = oz;
      oz = -y;
    }
    return PointCloudData(
      count: count,
      sourceCount: sourceCount,
      positions: positions,
      colors: _colors,
      intensities: _intensities,
      originX: ox,
      originY: oy,
      originZ: oz,
    );
  }
}

/// The stride that keeps at most [maxPoints] of [sourceCount] points, and
/// how many that keeps.
({int stride, int kept}) pointBudgetStride(int sourceCount, int? maxPoints) {
  if (maxPoints == null || sourceCount <= maxPoints) {
    return (stride: 1, kept: sourceCount);
  }
  final stride = (sourceCount / maxPoints).ceil();
  return (stride: stride, kept: (sourceCount + stride - 1) ~/ stride);
}
