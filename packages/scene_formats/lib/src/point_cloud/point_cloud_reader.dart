import 'dart:typed_data';

import 'las_reader.dart';
import 'pcd_reader.dart';
import 'ply_points.dart';
import 'point_cloud_data.dart';
import 'xyz_reader.dart';

/// The format of [bytes] by how they start. A LAS file opens with `LASF`, a
/// PLY with `ply`, and a PCD with a `VERSION` or `FIELDS` line among its
/// first, perhaps after comments. Anything else is read as text.
/// {@category Point clouds}
PointCloudFormat sniffPointCloudFormat(Uint8List bytes) {
  bool startsWith(String text) {
    if (bytes.length < text.length) return false;
    for (var i = 0; i < text.length; i++) {
      if (bytes[i] != text.codeUnitAt(i)) return false;
    }
    return true;
  }

  if (startsWith('LASF')) return PointCloudFormat.las;
  if (startsWith('ply\n') || startsWith('ply\r')) return PointCloudFormat.ply;
  final head = String.fromCharCodes(
    bytes.length > 512 ? Uint8List.sublistView(bytes, 0, 512) : bytes,
  );
  for (final line in head.split('\n')) {
    final trimmed = line.trim();
    if (trimmed.isEmpty || trimmed.startsWith('#')) continue;
    final keyword = trimmed.split(RegExp(r'\s+')).first.toUpperCase();
    if (keyword == 'VERSION' || keyword == 'FIELDS') {
      return PointCloudFormat.pcd;
    }
    break;
  }
  return PointCloudFormat.xyz;
}

/// Reads a point cloud file in any format this package knows, sniffing which
/// from [bytes] unless [format] names it.
/// {@category Point clouds}
PointCloudData readPointCloud(
  Uint8List bytes, {
  PointCloudFormat? format,
  PointCloudReadOptions options = const PointCloudReadOptions(),
}) => switch (format ?? sniffPointCloudFormat(bytes)) {
  PointCloudFormat.ply => readPlyPointCloud(bytes, options: options),
  PointCloudFormat.pcd => readPcdPointCloud(bytes, options: options),
  PointCloudFormat.xyz => readXyzPointCloud(bytes, options: options),
  PointCloudFormat.las => readLasPointCloud(bytes, options: options),
};
