import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

/// Loads the shared converted Alembic fixture. A stride allows a smaller
/// screen-space groom to retain the source points and widths of selected hairs.
Future<StrandGeometry> loadFurStrands({int stride = 1}) async =>
    strandGeometry(await loadFurStrandBytes(), stride: stride);

Future<ByteData> loadFurStrandBytes() async {
  final packed = await rootBundle.load(
    'assets/fur_strands/silver-down.strands.gz',
  );
  final asset = const GZipDecoder().decodeBytes(
    packed.buffer.asUint8List(packed.offsetInBytes, packed.lengthInBytes),
    verify: true,
  );
  return ByteData.sublistView(asset);
}

Future<GroomMetadata> loadFurStrandMetadata(String path) async =>
    GroomMetadata.fromJson(
      (jsonDecode(await rootBundle.loadString(path)) as Map)
          .cast<String, Object?>(),
    );

/// Loads centerlines from a static, build-time Alembic conversion.
StrandGeometry strandGeometry(
  ByteData data, {
  int stride = 1,
  bool adjustableDensity = false,
  GroomMetadata? metadata,
  double Function(Vector3 root)? cutout,
}) {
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

  if (metadata != null && metadata.strandIds.length != strandCount) {
    throw const FormatException(
      'Groom metadata does not match the strand cache.',
    );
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

  final positions = Float32List(selectedPoints * 3);
  final normals = Float32List(selectedPoints * 3);
  final depths = Float32List(selectedPoints * 3);
  final radii = Float32List(selectedPoints);
  final offsets = Uint32List(selectedStrands + 1);

  final point = Vector3.zero();
  void loadPosition(Vector3 into, int index) {
    final byte = pointsStart + index * 16;
    into.setValues(
      data.getFloat32(byte, byteOrder),
      data.getFloat32(byte + 4, byteOrder),
      data.getFloat32(byte + 8, byteOrder),
    );
  }

  var end = 0;
  var pointIndex = 0;
  var curveIndex = 0;
  for (var strand = 0; strand < strandCount; strand++) {
    final start = end;
    end = data.getUint32(16 + strand * 4, byteOrder);
    if (strand % stride != 0) continue;
    loadPosition(point, start);
    final normal = point.normalized();
    final widthScale = cutout?.call(point) ?? 1.0;
    for (var sample = start; sample < end; sample++) {
      loadPosition(point, sample);
      point.copyIntoArray(positions, pointIndex * 3);
      normal.copyIntoArray(normals, pointIndex * 3);
      radii[pointIndex] =
          data.getFloat32(pointsStart + sample * 16 + 12, byteOrder) *
          widthScale;
      for (var light = 0; light < 3; light++) {
        depths[pointIndex * 3 + light] =
            data.getUint16(depthStart + sample * 6 + light * 2, byteOrder) /
            8192;
      }
      pointIndex++;
    }
    offsets[++curveIndex] = pointIndex;
  }

  final asset = GroomAsset(
    offsets: offsets,
    metadata: metadata == null || stride == 1
        ? metadata
        : GroomMetadata(
            strandIds: [
              for (var i = 0; i < strandCount; i += stride)
                metadata.strandIds[i],
            ],
            groupIds: [
              for (var i = 0; i < strandCount; i += stride)
                metadata.groupIds?[i] ?? 0,
            ],
            guideIds: [
              for (var i = 0; i < strandCount; i += stride)
                metadata.guideIds?[i] ?? -1,
            ],
            rootUvs: metadata.rootUvs == null
                ? null
                : [
                    for (var i = 0; i < strandCount; i += stride) ...[
                      metadata.rootUvs![i * 2],
                      metadata.rootUvs![i * 2 + 1],
                    ],
                  ],
          ),
    positions: positions,
    radii: radii,
    normals: normals,
    attributes: {'light_depth': MeshAttributeData(depths, components: 3)},
  );
  return asset.buildGeometry(
    radiusSpace: StrandRadiusSpace.world,
    adjustableDensity: adjustableDensity,
    opacitySampleLimit: adjustableDensity ? 1800 : 0,
  );
}
