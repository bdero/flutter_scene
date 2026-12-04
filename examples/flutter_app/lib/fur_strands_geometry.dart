import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

/// Loads the shared converted Alembic fixture. A stride allows a smaller
/// screen-space groom to retain the source points and widths of selected hairs.
Future<MeshGeometry> loadFurStrands({int stride = 1}) async {
  final packed = await rootBundle.load(
    'assets/fur_strands/silver-down.strands.gz',
  );
  final asset = const GZipDecoder().decodeBytes(
    packed.buffer.asUint8List(packed.offsetInBytes, packed.lengthInBytes),
    verify: true,
  );
  return strandGeometry(ByteData.sublistView(asset), stride: stride);
}

/// Builds renderable ribbons from a static, build-time Alembic conversion.
MeshGeometry strandGeometry(ByteData data, {int stride = 1}) {
  if (stride < 1) throw ArgumentError.value(stride, 'stride');
  const byteOrder = Endian.little;
  if (data.lengthInBytes < 16 || data.getUint32(0, byteOrder) != 0x32525453) {
    throw const FormatException('Expected an STR2 strand asset');
  }
  final strandCount = data.getUint32(4, byteOrder);
  final pointCount = data.getUint32(8, byteOrder);
  final pointsStart = 12 + (strandCount + 1) * 4;
  final depthStart = pointsStart + pointCount * 16;
  if (strandCount == 0 ||
      pointCount < strandCount * 2 ||
      data.lengthInBytes != depthStart + pointCount * 6 ||
      data.getUint32(12, byteOrder) != 0 ||
      data.getUint32(pointsStart - 4, byteOrder) != pointCount) {
    throw const FormatException('Invalid strand offsets or point count');
  }

  var selectedPoints = 0;
  var selectedStrands = 0;
  var previousOffset = 0;
  for (var strand = 0; strand < strandCount; strand++) {
    final end = data.getUint32(16 + strand * 4, byteOrder);
    if (end < previousOffset + 2 || end > pointCount) {
      throw FormatException('Invalid offsets for curve ${strand + 1}');
    }
    if (strand % stride == 0) {
      selectedPoints += end - previousOffset;
      selectedStrands++;
    }
    previousOffset = end;
  }

  final vertexCount = selectedPoints * 2;
  final positions = Float32List(vertexCount * 3);
  final normals = Float32List(vertexCount * 3);
  final tangents = Float32List(vertexCount * 4);
  final depths = Float32List(vertexCount * 3);
  final uv = Float32List(vertexCount * 2);
  final radius = Float32List(vertexCount * 2);
  final indices = Uint32List((selectedPoints - selectedStrands) * 6);

  final point = Vector3.zero();
  final previous = Vector3.zero();
  final next = Vector3.zero();
  void loadPosition(Vector3 into, int index) {
    final byte = pointsStart + index * 16;
    into.setValues(
      data.getFloat32(byte, byteOrder),
      data.getFloat32(byte + 4, byteOrder),
      data.getFloat32(byte + 8, byteOrder),
    );
  }

  var end = 0;
  var index = 0;
  var vertex = 0;
  for (var strand = 0; strand < strandCount; strand++) {
    final start = end;
    end = data.getUint32(16 + strand * 4, byteOrder);
    if (strand % stride != 0) continue;
    loadPosition(point, start);
    final normal = point.normalized();
    for (var sample = start; sample < end; sample++) {
      loadPosition(point, sample);
      loadPosition(previous, sample == start ? sample : sample - 1);
      loadPosition(next, sample == end - 1 ? sample : sample + 1);
      next.sub(previous);
      if (next.length2 < 1e-14) next.setFrom(normal);
      next.normalize();
      final t = (sample - start) / (end - start - 1);
      final pointRadius = data.getFloat32(
        pointsStart + sample * 16 + 12,
        byteOrder,
      );

      final sampleDepth = depthStart + sample * 6;
      final keyDepth = data.getUint16(sampleDepth, byteOrder) / 8192;
      final rimDepth = data.getUint16(sampleDepth + 2, byteOrder) / 8192;
      final fillDepth = data.getUint16(sampleDepth + 4, byteOrder) / 8192;
      for (var side = 0; side < 2; side++) {
        point.copyIntoArray(positions, (vertex + side) * 3);
        normal.copyIntoArray(normals, (vertex + side) * 3);
        final tangentOffset = (vertex + side) * 4;
        next.copyIntoArray(tangents, tangentOffset);
        tangents[tangentOffset + 3] = 1;
        final depth = (vertex + side) * 3;
        depths[depth] = keyDepth;
        depths[depth + 1] = rimDepth;
        depths[depth + 2] = fillDepth;
        final texel = (vertex + side) * 2;
        uv[texel] = side.toDouble();
        uv[texel + 1] = t;
        radius[texel] = pointRadius;
      }
      if (sample < end - 1) {
        indices[index++] = vertex;
        indices[index++] = vertex + 1;
        indices[index++] = vertex + 2;
        indices[index++] = vertex + 1;
        indices[index++] = vertex + 3;
        indices[index++] = vertex + 2;
      }
      vertex += 2;
    }
  }

  return MeshGeometry.fromArrays(
    positions: positions,
    normals: normals,
    texCoords: uv,
    texCoords1: radius,
    indices: indices,
    tangents: tangents,
  )..setCustomAttribute('light_depth', depths, components: 3);
}
