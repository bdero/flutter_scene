import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/gpu.dart' show PrimitiveType;
import 'package:scene_3d/scene.dart' show MeshData;
import 'package:vector_math/vector_math.dart' show Matrix4;

import '../up_axis.dart';

/// One mesh of a multi-part STL export, with the transform that places it.
/// {@category STL}
class StlPart {
  StlPart(this.mesh, [this.transform]);

  /// An indexed or unindexed triangle list.
  final MeshData mesh;

  /// Applied to the mesh's positions before writing. Null leaves them as
  /// they are. A mirroring transform reverses winding, so facets keep
  /// facing outward.
  final Matrix4? transform;
}

/// Writes [mesh] as a binary STL file.
///
/// [header] fills the 80 byte header, cut short or zero padded to fit. Some
/// readers take a header that starts with `solid` for an ASCII file, so
/// avoid that word there. See [writeStlBinaryParts] for the rest.
/// {@category STL}
Uint8List writeStlBinary(
  MeshData mesh, {
  String header = '',
  UpAxis targetUpAxis = UpAxis.y,
}) => writeStlBinaryParts(
  [StlPart(mesh)],
  header: header,
  targetUpAxis: targetUpAxis,
);

/// Writes [parts] as one binary STL solid, each placed by its transform.
///
/// Each facet normal is computed from its corners, counter-clockwise front,
/// and is zero for a degenerate triangle. Stored normals, colors and texture
/// coordinates are not written. [targetUpAxis] set to [UpAxis.z] rotates the
/// Y-up meshes into a Z-up file.
///
/// Throws an [ArgumentError] when a part is not a triangle list or indexes
/// past its vertices.
/// {@category STL}
Uint8List writeStlBinaryParts(
  Iterable<StlPart> parts, {
  String header = '',
  UpAxis targetUpAxis = UpAxis.y,
}) {
  final triangles = _collectTriangles(parts, targetUpAxis);
  final count = triangles.length ~/ 9;
  if (count > 0xFFFFFFFF) {
    throw ArgumentError('binary STL holds at most 4294967295 triangles');
  }
  final bytes = Uint8List(84 + count * 50);
  final headerBytes = utf8.encode(header);
  bytes.setRange(0, math.min(80, headerBytes.length), headerBytes);
  final data = ByteData.sublistView(bytes);
  data.setUint32(80, count, Endian.little);
  final normal = Float64List(3);
  var offset = 84;
  for (var t = 0; t < count; t++) {
    final at = t * 9;
    _facetNormal(triangles, at, normal);
    data.setFloat32(offset, normal[0], Endian.little);
    data.setFloat32(offset + 4, normal[1], Endian.little);
    data.setFloat32(offset + 8, normal[2], Endian.little);
    for (var i = 0; i < 9; i++) {
      data.setFloat32(offset + 12 + i * 4, triangles[at + i], Endian.little);
    }
    offset += 50;
  }
  return bytes;
}

/// Writes [mesh] as an ASCII STL file with the solid named [name].
///
/// See [writeStlAsciiParts] for the rest.
/// {@category STL}
String writeStlAscii(
  MeshData mesh, {
  String name = '',
  UpAxis targetUpAxis = UpAxis.y,
}) =>
    writeStlAsciiParts([StlPart(mesh)], name: name, targetUpAxis: targetUpAxis);

/// Writes [parts] as one ASCII STL solid named [name], each placed by its
/// transform.
///
/// Numbers are written with enough digits to read back as the same 32-bit
/// floats. Normals, [targetUpAxis] and errors follow [writeStlBinaryParts].
/// {@category STL}
String writeStlAsciiParts(
  Iterable<StlPart> parts, {
  String name = '',
  UpAxis targetUpAxis = UpAxis.y,
}) {
  final triangles = _collectTriangles(parts, targetUpAxis);
  final count = triangles.length ~/ 9;
  // The name ends at the line break.
  final solidName = name.replaceAll('\r', ' ').replaceAll('\n', ' ').trim();
  final nameSuffix = solidName.isEmpty ? '' : ' $solidName';
  final out = StringBuffer('solid$nameSuffix\n');
  final normal = Float64List(3);
  final rounded = Float32List(1);
  String number(double value) => _formatFloat32(value, rounded);
  for (var t = 0; t < count; t++) {
    final at = t * 9;
    _facetNormal(triangles, at, normal);
    out
      ..write(' facet normal ')
      ..write(number(normal[0]))
      ..write(' ')
      ..write(number(normal[1]))
      ..write(' ')
      ..write(number(normal[2]))
      ..write('\n  outer loop\n');
    for (var corner = 0; corner < 3; corner++) {
      final v = at + corner * 3;
      out
        ..write('   vertex ')
        ..write(number(triangles[v]))
        ..write(' ')
        ..write(number(triangles[v + 1]))
        ..write(' ')
        ..write(number(triangles[v + 2]))
        ..write('\n');
    }
    out.write('  endloop\n endfacet\n');
  }
  out.write('endsolid$nameSuffix\n');
  return out.toString();
}

// The shortest of a few spellings that reads back as the same 32-bit float.
// TODO(stl): Print the shortest round-trip digits of the 32-bit float
// directly. Probing precisions with a parse each costs most of the ASCII
// writer's time and can leave trailing zeros.
String _formatFloat32(double value, Float32List rounded) {
  rounded[0] = value;
  final target = rounded[0];
  if (target == 0 || !target.isFinite) return target == 0 ? '0' : '$target';
  // A whole number prints with a trailing ".0" on some platforms only.
  var plain = target.toString();
  if (plain.endsWith('.0')) plain = plain.substring(0, plain.length - 2);
  if (plain.length <= 9) return plain;
  for (final digits in const [6, 7, 8]) {
    final text = target.toStringAsPrecision(digits);
    rounded[0] = double.parse(text);
    if (rounded[0] == target) return text;
  }
  return target.toStringAsPrecision(9);
}

// Every part's triangles as nine floats each, transformed and in the target
// up axis.
Float32List _collectTriangles(Iterable<StlPart> parts, UpAxis targetUpAxis) {
  final placed = <MeshData>[];
  var cornerCount = 0;
  for (final part in parts) {
    final mesh = part.mesh;
    if (mesh.primitiveType != PrimitiveType.triangle) {
      throw ArgumentError(
        'STL holds triangle lists only, got ${mesh.primitiveType.name}',
      );
    }
    final corners = mesh.indices?.length ?? mesh.vertexCount;
    if (corners % 3 != 0) {
      throw ArgumentError(
        'STL needs whole triangles, got $corners corner indices',
      );
    }
    final transform = part.transform;
    // Only positions matter here, so the other attributes are left out of
    // the transform.
    placed.add(
      transform == null
          ? mesh
          : MeshData(
              positions: mesh.positions,
              vertexCount: mesh.vertexCount,
              indices: mesh.indices,
            ).transformed(transform),
    );
    cornerCount += corners;
  }

  final triangles = Float32List(cornerCount * 3);
  var at = 0;
  for (final mesh in placed) {
    final positions = mesh.positions;
    final indices = mesh.indices;
    if (indices == null) {
      triangles.setRange(at, at + mesh.vertexCount * 3, positions);
      at += mesh.vertexCount * 3;
      continue;
    }
    final vertexCount = mesh.vertexCount;
    for (var i = 0; i < indices.length; i++) {
      final index = indices[i];
      if (index < 0 || index >= vertexCount) {
        throw ArgumentError(
          'mesh index $index is outside its $vertexCount vertices',
        );
      }
      triangles[at] = positions[index * 3];
      triangles[at + 1] = positions[index * 3 + 1];
      triangles[at + 2] = positions[index * 3 + 2];
      at += 3;
    }
  }
  if (targetUpAxis == UpAxis.z) rotateYUpToZUp(triangles);
  return triangles;
}

void _facetNormal(Float32List triangles, int at, Float64List out) {
  final ax = triangles[at];
  final ay = triangles[at + 1];
  final az = triangles[at + 2];
  final e1x = triangles[at + 3] - ax;
  final e1y = triangles[at + 4] - ay;
  final e1z = triangles[at + 5] - az;
  final e2x = triangles[at + 6] - ax;
  final e2y = triangles[at + 7] - ay;
  final e2z = triangles[at + 8] - az;
  final nx = e1y * e2z - e1z * e2y;
  final ny = e1z * e2x - e1x * e2z;
  final nz = e1x * e2y - e1y * e2x;
  final length = math.sqrt(nx * nx + ny * ny + nz * nz);
  if (!(length > 0) || !length.isFinite) {
    out[0] = out[1] = out[2] = 0.0;
    return;
  }
  out[0] = nx / length;
  out[1] = ny / length;
  out[2] = nz / length;
}
