import 'dart:typed_data';

import 'package:scene_3d/scene.dart' show PointCloud, PointColorSpace;

import 'point_cloud_data.dart';
import 'point_cloud_reader.dart';

/// A point cloud file made ready to draw.
/// {@category Point clouds}
class LoadedPointCloud {
  /// Pairs a cloud with the data it was built from.
  LoadedPointCloud(this.cloud, this.data);

  /// The points, sorted into chunks for a `PointsComponent`, which uploads
  /// them a few chunks a frame and draws them under its point budget.
  final PointCloud cloud;

  /// What the file held, including the origin subtracted from its
  /// coordinates and how many points it has in all.
  final PointCloudData data;
}

/// Reads a point cloud file and organizes its points for drawing.
///
/// [options] holds the budget of points to keep. The chunks are sorted on a
/// background isolate where the platform has one. The file itself is read on
/// the calling thread, so for a large file on a UI thread call
/// [readPointCloud] from an isolate of your own and pass the result to
/// `PointCloud.organize`.
/// {@category Point clouds}
// TODO(scene-formats-isolate): read off the calling thread too, as a decode
// task, so the web's worker pool takes it.
Future<LoadedPointCloud> loadPointCloud(
  Uint8List bytes, {
  PointCloudFormat? format,
  PointCloudReadOptions options = const PointCloudReadOptions(),
  PointColorSpace colorSpace = PointColorSpace.displayReferred,
  int chunkSize = 65536,
}) async {
  final data = readPointCloud(bytes, format: format, options: options);
  final cloud = await PointCloud.organize(
    positions: data.positions,
    colors: data.colors,
    colorSpace: colorSpace,
    chunkSize: chunkSize,
  );
  return LoadedPointCloud(cloud, data);
}
