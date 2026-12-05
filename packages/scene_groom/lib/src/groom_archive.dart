import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:scene_world_3d/scene.dart' show MeshAttributeData;
import 'package:vector_math/vector_math.dart' show Vector3;

import 'groom_asset.dart';

/// Validated view of a packed groom made by `scene_groom:convert`.
///
/// Packed points use Y-up coordinates, an object-space radius, and three
/// optional-to-use baked optical depths from the source studio light rig.
final class GroomArchive {
  GroomArchive._(this._data, this.strandCount, this.pointCount)
    : _pointsStart = 12 + (strandCount + 1) * 4,
      _depthStart = 12 + (strandCount + 1) * 4 + pointCount * 16;

  /// Decompresses a gzip cache, such as a bundled `.strands.gz` asset.
  static ByteData inflate(List<int> bytes) => ByteData.sublistView(
    const GZipDecoder().decodeBytes(bytes, verify: true),
  );

  factory GroomArchive.fromGZip(List<int> bytes) =>
      GroomArchive.fromBytes(inflate(bytes));

  factory GroomArchive.fromBytes(ByteData data) {
    if (data.lengthInBytes < 16 || data.getUint32(0, _endian) != 0x32525453) {
      throw const FormatException('Expected an STR2 strand asset.');
    }
    final strands = data.getUint32(4, _endian);
    final points = data.getUint32(8, _endian);
    final archive = GroomArchive._(data, strands, points);
    if (strands == 0 ||
        points < strands * 2 ||
        data.lengthInBytes != archive._depthStart + points * 6 ||
        archive.offset(0) != 0 ||
        archive.offset(strands) != points) {
      throw const FormatException('Invalid strand offsets or point count.');
    }
    var previous = 0;
    for (var strand = 1; strand <= strands; strand++) {
      final current = archive.offset(strand);
      if (current < previous + 2 || current > points) {
        throw FormatException('Invalid offsets for curve $strand.');
      }
      previous = current;
    }
    for (var point = 0; point < points; point++) {
      final byte = archive._pointsStart + point * 16;
      for (var component = 0; component < 4; component++) {
        final value = data.getFloat32(byte + component * 4, _endian);
        if (!value.isFinite || (component == 3 && value < 0)) {
          throw FormatException(
            'Invalid coordinate or radius at groom point $point.',
          );
        }
      }
    }
    return archive;
  }

  static const _endian = Endian.little;
  final ByteData _data;
  final int _pointsStart, _depthStart;
  final int strandCount, pointCount;

  /// Start point for a strand, or the end of the stream at [strandCount].
  int offset(int strand) => _data.getUint32(
    12 + RangeError.checkValueInInterval(strand, 0, strandCount, 'strand') * 4,
    _endian,
  );

  void readPosition(int point, Vector3 into) {
    final byte = _pointByte(point);
    into.setValues(
      _data.getFloat32(byte, _endian),
      _data.getFloat32(byte + 4, _endian),
      _data.getFloat32(byte + 8, _endian),
    );
  }

  double radius(int point) => _data.getFloat32(_pointByte(point) + 12, _endian);

  double opticalDepth(int point, int light) {
    RangeError.checkValueInInterval(point, 0, pointCount - 1, 'point');
    RangeError.checkValueInInterval(light, 0, 2, 'light');
    return _data.getUint16(_depthStart + point * 6 + light * 2, _endian) / 8192;
  }

  int _pointByte(int point) =>
      _pointsStart +
      RangeError.checkValueInInterval(point, 0, pointCount - 1, 'point') * 16;

  /// Builds a reusable groom asset. The `light_depth` attribute is opt-in
  /// for materials using the same fixed light rig as the converter.
  GroomAsset toAsset({
    GroomMetadata? metadata,
    bool includeOpticalDepth = false,
  }) {
    final offsets = Uint32List(strandCount + 1);
    for (var strand = 0; strand <= strandCount; strand++) {
      offsets[strand] = offset(strand);
    }
    final positions = Float32List(pointCount * 3);
    final radii = Float32List(pointCount);
    final depths = includeOpticalDepth ? Float32List(pointCount * 3) : null;
    final value = Vector3.zero();
    for (var point = 0; point < pointCount; point++) {
      readPosition(point, value);
      value.copyIntoArray(positions, point * 3);
      radii[point] = radius(point);
      if (depths != null) {
        for (var light = 0; light < 3; light++) {
          depths[point * 3 + light] = opticalDepth(point, light);
        }
      }
    }
    return GroomAsset(
      offsets: offsets,
      positions: positions,
      radii: radii,
      metadata: metadata,
      attributes: {
        if (depths != null)
          'light_depth': MeshAttributeData(depths, components: 3),
      },
    );
  }
}
