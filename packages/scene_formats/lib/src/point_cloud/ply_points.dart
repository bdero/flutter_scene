import 'dart:typed_data';

import '../ply/ply_file.dart';
import '../ply/ply_reader.dart';
import 'point_cloud_data.dart';

/// Reads the `vertex` element of a PLY file as a point cloud, through
/// `readPly`, so ASCII and both binary byte orders work.
///
/// Positions come from `x y z` in double precision when the file stores
/// doubles. Colors come from `red green blue`, `r g b` or the `diffuse_`
/// names, integers scaled by their type's range and floats taken as 0 to 1,
/// and intensity from `intensity` or `scalar_Intensity`.
/// {@category Point clouds}
PointCloudData readPlyPointCloud(
  Uint8List bytes, {
  PointCloudReadOptions options = const PointCloudReadOptions(),
}) {
  final vertex = readPly(bytes).element('vertex');
  if (vertex == null) {
    throw const FormatException('PLY file has no "vertex" element');
  }
  List<PlyProperty>? columns(List<String> names) {
    final found = <PlyProperty>[];
    for (final name in names) {
      final property = vertex.property(name);
      if (property == null || property.isList) return null;
      found.add(property);
    }
    return found;
  }

  final position = columns(const ['x', 'y', 'z']);
  if (position == null) {
    throw const FormatException(
      'PLY "vertex" element has no scalar x, y and z properties',
    );
  }
  final color =
      columns(const ['red', 'green', 'blue']) ??
      columns(const ['r', 'g', 'b']) ??
      columns(const ['diffuse_red', 'diffuse_green', 'diffuse_blue']);
  final intensity =
      columns(const ['intensity']) ?? columns(const ['scalar_Intensity']);

  final (:stride, :kept) = pointBudgetStride(vertex.count, options.maxPoints);
  final builder = PointCloudBuilder(
    kept,
    vertex.count,
    colors: color != null,
    intensities: intensity != null,
  );
  // A color channel as a byte, by the type the file stores it in.
  int channel(PlyProperty property, int row) {
    final value = property.values[row];
    final scaled = switch (property.type) {
      PlyScalarType.float32 || PlyScalarType.float64 => value * 255.0,
      PlyScalarType.uint16 || PlyScalarType.int16 => value / 257.0,
      PlyScalarType.uint32 || PlyScalarType.int32 => value / 16843009.0,
      _ => value.toDouble(),
    };
    return scaled.round().clamp(0, 255);
  }

  var intensityScale = 1.0;
  if (intensity != null) {
    for (final value in intensity[0].values) {
      if (value > intensityScale) intensityScale = value.toDouble();
    }
  }
  for (var i = 0; i < kept; i++) {
    final row = i * stride;
    builder.setPosition(
      i,
      position[0].values[row].toDouble(),
      position[1].values[row].toDouble(),
      position[2].values[row].toDouble(),
    );
    if (color != null) {
      builder.setColor(
        i,
        channel(color[0], row),
        channel(color[1], row),
        channel(color[2], row),
      );
    }
    if (intensity != null) {
      builder.setIntensity(
        i,
        (intensity[0].values[row] / intensityScale).clamp(0.0, 1.0),
      );
    }
  }
  return builder.build(options);
}
