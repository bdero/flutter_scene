// Times the point cloud readers on a file, and reports what the result
// holds in memory.
//
// Run from the package directory with
// `dart run tool/bench_point_cloud.dart <file> [max points]`.
import 'dart:io';

import 'package:scene_formats/point_cloud.dart';

String _megabytes(int bytes) => (bytes / 1048576).toStringAsFixed(0);

Future<void> main(List<String> arguments) async {
  if (arguments.isEmpty) {
    stderr.writeln('usage: bench_point_cloud.dart <file> [max points]');
    exitCode = 64;
    return;
  }
  final maxPoints = arguments.length > 1 ? int.parse(arguments[1]) : null;
  final watch = Stopwatch()..start();
  final bytes = File(arguments[0]).readAsBytesSync();
  final readFile = watch.elapsedMilliseconds;

  watch.reset();
  final data = readPointCloud(
    bytes,
    options: PointCloudReadOptions(maxPoints: maxPoints),
  );
  final parse = watch.elapsedMilliseconds;

  watch.reset();
  final loaded = await loadPointCloud(
    bytes,
    options: PointCloudReadOptions(maxPoints: maxPoints),
  );
  final load = watch.elapsedMilliseconds;

  // Positions and colors as read, and the 16 bytes a point the renderer
  // keeps and uploads.
  final readBytes =
      data.positions.lengthInBytes +
      (data.colors?.lengthInBytes ?? 0) +
      (data.intensities?.lengthInBytes ?? 0);
  stdout.writeln(
    'file_mb=${_megabytes(bytes.length)} read_file_ms=$readFile '
    'points=${data.sourceCount} kept=${data.count} parse_ms=$parse '
    'parse_and_organize_ms=$load chunks=${loaded.cloud.chunks.length} '
    'read_arrays_mb=${_megabytes(readBytes)} '
    'cloud_mb=${_megabytes(loaded.cloud.count * 16)} '
    'gpu_mb=${_megabytes(loaded.cloud.count * 16)} '
    'rss_mb=${_megabytes(ProcessInfo.currentRss)} '
    'max_rss_mb=${_megabytes(ProcessInfo.maxRss)}',
  );
}
