import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_3d/scene.dart' show MeshData;

import '../up_axis.dart';
import 'ply_file.dart';
import 'ply_reader.dart';

/// Options for [readPlyMesh] and [plyToMeshData].
/// {@category PLY}
class PlyReadOptions {
  const PlyReadOptions({
    this.flipTexCoordV = true,
    this.sourceUpAxis = UpAxis.y,
  });

  /// Whether to replace each texture v with `1 - v`. PLY files put the
  /// texture origin at the bottom left by convention, meshes in memory put
  /// it at the top left.
  final bool flipTexCoordV;

  /// The up axis the file was authored with.
  final UpAxis sourceUpAxis;
}

/// Reads a PLY file as a mesh or a point cloud.
///
/// Shorthand for [plyToMeshData] over `readPly`.
/// {@category PLY}
MeshData readPlyMesh(
  Uint8List bytes, {
  PlyReadOptions options = const PlyReadOptions(),
}) => plyToMeshData(readPly(bytes), options: options);

/// Builds a mesh or a point cloud from the `vertex` and `face` elements of
/// [file].
///
/// Reads positions from `x y z`, normals from `nx ny nz`, texture
/// coordinates from the first of `s t`, `u v` or `texture_u texture_v`, and
/// colors from `red green blue` with an optional `alpha`, or the same names
/// prefixed with `diffuse_`. Integer colors are scaled to 0..1 by their
/// type's maximum and float colors pass through, with no transfer function
/// applied either way.
///
/// Faces come from the `face` element's `vertex_indices` or `vertex_index`
/// list, fan triangulated, and normals are generated when the file has none.
/// A file with no faces gives a [PrimitiveType.point] mesh with no indices
/// and only the normals the file stores.
///
/// Throws a [FormatException] when the vertex element or its positions are
/// missing, or a face names a vertex the file does not have.
/// {@category PLY}
MeshData plyToMeshData(
  PlyFile file, {
  PlyReadOptions options = const PlyReadOptions(),
}) {
  final vertex = file.element('vertex');
  if (vertex == null) {
    throw const FormatException('PLY file has no "vertex" element');
  }
  final position = _scalars(vertex, const ['x', 'y', 'z']);
  if (position == null) {
    throw const FormatException(
      'PLY "vertex" element has no scalar x, y and z properties',
    );
  }
  final count = vertex.count;
  final positions = _interleave(position, count, 3);

  final normal = _scalars(vertex, const ['nx', 'ny', 'nz']);
  final normals = normal == null ? null : _interleave(normal, count, 3);

  final texCoord =
      _scalars(vertex, const ['s', 't']) ??
      _scalars(vertex, const ['u', 'v']) ??
      _scalars(vertex, const ['texture_u', 'texture_v']);
  final texCoords = texCoord == null ? null : _interleave(texCoord, count, 2);
  if (texCoords != null && options.flipTexCoordV) {
    for (var i = 1; i < texCoords.length; i += 2) {
      texCoords[i] = 1.0 - texCoords[i];
    }
  }

  final colors =
      _readColors(vertex, '', count) ?? _readColors(vertex, 'diffuse_', count);

  if (options.sourceUpAxis == UpAxis.z) {
    rotateZUpToYUp(positions);
    if (normals != null) rotateZUpToYUp(normals);
  }

  // TODO(ply): Read triangle strips from a tristrips element, and per-face
  // texture coordinates from the face element's texcoord list, which needs
  // vertices split per corner.
  final indices = _readTriangles(file.element('face'), count);
  if (indices == null) {
    return MeshData(
      positions: positions,
      vertexCount: count,
      normals: normals,
      texCoords: texCoords,
      colors: colors,
      primitiveType: PrimitiveType.point,
    );
  }
  return MeshData.build(
    positions: positions,
    normals: normals,
    texCoords: texCoords,
    colors: colors,
    indices: indices,
  );
}

// The named properties when every one is present and scalar.
List<PlyProperty>? _scalars(PlyElement element, List<String> names) {
  final properties = <PlyProperty>[];
  for (final name in names) {
    final property = element.property(name);
    if (property == null || property.isList) return null;
    properties.add(property);
  }
  return properties;
}

// Packs up to [stride] columns into one float list, a column per component.
Float32List _interleave(
  List<PlyProperty> columns,
  int count,
  int stride, {
  List<double>? scales,
}) {
  final out = Float32List(count * stride);
  for (var c = 0; c < columns.length; c++) {
    final values = columns[c].values;
    final scale = scales?[c] ?? 1.0;
    if (values is Float32List && scale == 1.0) {
      for (var i = 0, at = c; i < count; i++, at += stride) {
        out[at] = values[i];
      }
      continue;
    }
    for (var i = 0, at = c; i < count; i++, at += stride) {
      out[at] = values[i] * scale;
    }
  }
  return out;
}

// Maps an integer color channel onto 0..1. Float channels are stored
// normalized already.
double _colorScale(PlyScalarType type) => switch (type) {
  PlyScalarType.uint8 => 1 / 255,
  PlyScalarType.int8 => 1 / 127,
  PlyScalarType.uint16 => 1 / 65535,
  PlyScalarType.int16 => 1 / 32767,
  PlyScalarType.uint32 => 1 / 4294967295,
  PlyScalarType.int32 => 1 / 2147483647,
  PlyScalarType.float32 || PlyScalarType.float64 => 1.0,
};

Float32List? _readColors(PlyElement vertex, String prefix, int count) {
  final rgb = _scalars(vertex, [
    '${prefix}red',
    '${prefix}green',
    '${prefix}blue',
  ]);
  if (rgb == null) return null;
  final alpha = vertex.property('${prefix}alpha');
  final columns = [...rgb, if (alpha != null && !alpha.isList) alpha];
  final out = _interleave(
    columns,
    count,
    4,
    scales: [for (final column in columns) _colorScale(column.type)],
  );
  if (columns.length == 4) return out;
  for (var i = 3; i < out.length; i += 4) {
    out[i] = 1.0;
  }
  return out;
}

// The fan triangulated faces, or null when the file has none.
Uint32List? _readTriangles(PlyElement? face, int vertexCount) {
  if (face == null || face.count == 0) return null;
  final property =
      face.property('vertex_indices') ?? face.property('vertex_index');
  final offsets = property?.offsets;
  if (property == null || offsets == null) {
    throw const FormatException(
      'PLY "face" element has no vertex_indices list property',
    );
  }
  final values = property.values;
  if (values is! List<int>) {
    throw const FormatException(
      'PLY face indices are floats, expected an integer type',
    );
  }

  var triangleCount = 0;
  for (var row = 0; row < face.count; row++) {
    final corners = offsets[row + 1] - offsets[row];
    if (corners >= 3) triangleCount += corners - 2;
  }
  if (triangleCount == 0) return null;

  for (var i = 0; i < values.length; i++) {
    final index = values[i];
    if (index < 0 || index >= vertexCount) {
      throw FormatException(
        'PLY face references vertex $index and the file has $vertexCount',
      );
    }
  }

  final indices = Uint32List(triangleCount * 3);
  var at = 0;
  for (var row = 0; row < face.count; row++) {
    final start = offsets[row];
    final end = offsets[row + 1];
    if (end - start < 3) continue;
    final first = values[start];
    var previous = values[start + 1];
    for (var i = start + 2; i < end; i++) {
      final next = values[i];
      indices[at] = first;
      indices[at + 1] = previous;
      indices[at + 2] = next;
      at += 3;
      previous = next;
    }
  }
  return indices;
}
