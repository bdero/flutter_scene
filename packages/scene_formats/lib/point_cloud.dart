/// Point cloud readers, PLY, PCD, XYZ and LAS, for drawing with a
/// `PointsComponent`.
///
/// ```dart
/// import 'package:scene_formats/point_cloud.dart';
///
/// // Positions and colors, at most two million points of the file.
/// final data = readPointCloud(
///   bytes,
///   options: const PointCloudReadOptions(maxPoints: 2000000),
/// );
///
/// // Or straight to something a PointsComponent draws.
/// final cloud = await loadPointCloud(bytes);
/// scene.add(Node()..addComponent(PointsComponent(cloud.cloud)));
/// ```
library;

export 'src/point_cloud/las_reader.dart' show readLasPointCloud;
export 'src/point_cloud/load_point_cloud.dart'
    show LoadedPointCloud, loadPointCloud;
export 'src/point_cloud/pcd_reader.dart' show readPcdPointCloud;
export 'src/point_cloud/ply_points.dart' show readPlyPointCloud;
export 'src/point_cloud/point_cloud_data.dart'
    show PointCloudData, PointCloudFormat, PointCloudReadOptions;
export 'src/point_cloud/point_cloud_reader.dart'
    show readPointCloud, sniffPointCloudFormat;
export 'src/point_cloud/xyz_reader.dart' show readXyzPointCloud;
export 'src/up_axis.dart' show UpAxis;
