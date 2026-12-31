// Reader for plain text point files, a point a line.

import 'dart:convert';
import 'dart:typed_data';

import 'point_cloud_data.dart';

/// Reads a text file of points, one a line, with values separated by spaces,
/// tabs, commas or semicolons (`.xyz`, `.txt`, `.pts`, `.csv`).
///
/// A line's first three numbers are `x y z`. Four numbers add an intensity,
/// six add a color, and seven or more add an intensity then a color, the
/// usual scanner export. Colors may be 0 to 255 or 0 to 1, and intensity is
/// scaled by the largest value in the file. Lines that do not start with
/// three numbers, such as a header or a point count, are skipped.
/// {@category Point clouds}
PointCloudData readXyzPointCloud(
  Uint8List bytes, {
  PointCloudReadOptions options = const PointCloudReadOptions(),
}) {
  final rows = <List<double>>[];
  var columns = 0;
  final separator = RegExp(r'[\s,;]+');
  for (final raw in const LineSplitter().convert(latin1.decode(bytes))) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('#') || line.startsWith('//')) {
      continue;
    }
    final tokens = line.split(separator);
    if (tokens.length < 3) continue;
    final values = <double>[];
    for (final token in tokens) {
      final value = double.tryParse(token);
      if (value == null) break;
      values.add(value);
    }
    if (values.length < 3) continue;
    if (columns == 0) columns = values.length;
    // A ragged line keeps what every line has.
    if (values.length < columns) columns = values.length;
    rows.add(values);
  }
  final hasColor = columns >= 6;
  final hasIntensity = columns == 4 || columns >= 7;
  final colorAt = columns >= 7 ? 4 : 3;

  final (:stride, :kept) = pointBudgetStride(rows.length, options.maxPoints);
  final builder = PointCloudBuilder(
    kept,
    rows.length,
    colors: hasColor,
    intensities: hasIntensity,
  );
  // A color above 1 anywhere means bytes, and the largest intensity sets its
  // scale.
  var colorScale = 255.0;
  var intensityScale = 1.0;
  for (final row in rows) {
    if (hasColor &&
        (row[colorAt] > 1 || row[colorAt + 1] > 1 || row[colorAt + 2] > 1)) {
      colorScale = 1.0;
    }
    if (hasIntensity && row[3] > intensityScale) intensityScale = row[3];
  }
  for (var i = 0; i < kept; i++) {
    final row = rows[i * stride];
    builder.setPosition(i, row[0], row[1], row[2]);
    if (hasIntensity) {
      builder.setIntensity(i, (row[3] / intensityScale).clamp(0.0, 1.0));
    }
    if (hasColor) {
      builder.setColor(
        i,
        (row[colorAt] * colorScale).round().clamp(0, 255),
        (row[colorAt + 1] * colorScale).round().clamp(0, 255),
        (row[colorAt + 2] * colorScale).round().clamp(0, 255),
      );
    }
  }
  return builder.build(options);
}
