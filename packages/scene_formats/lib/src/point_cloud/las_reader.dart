// Reader for ASPRS LAS files. Offsets follow the public header block and
// point data record formats of the LAS 1.4 specification (R16), which the
// earlier versions' headers are prefixes of.

import 'dart:typed_data';

import 'point_cloud_data.dart';

// The byte offset of the red channel in each point data record format that
// has color, three 16-bit channels in a row.
const Map<int, int> _colorOffsets = {2: 20, 3: 28, 5: 28, 7: 30, 8: 30, 10: 30};

/// Reads the points of an uncompressed LAS file, versions 1.0 to 1.4, point
/// data record formats 0 to 10.
///
/// Positions are the stored integers times the header's scale plus its
/// offset, in double precision, recentered before they narrow to floats.
/// Colors are 16-bit in the file and come back as their high bytes, or as
/// they are when a writer stored 8-bit values unscaled. Intensity is the
/// 16-bit return strength over 65535.
///
/// Throws an [UnsupportedError] for a compressed file (LAZ).
/// {@category Point clouds}
// TODO(laz): read LAZ, which needs its arithmetic decoder and its
// per-format point models.
PointCloudData readLasPointCloud(
  Uint8List bytes, {
  PointCloudReadOptions options = const PointCloudReadOptions(),
}) {
  if (bytes.length < 227 ||
      bytes[0] != 0x4C || // L
      bytes[1] != 0x41 || // A
      bytes[2] != 0x53 || // S
      bytes[3] != 0x46) {
    throw const FormatException('Not a LAS file.');
  }
  final view = ByteData.sublistView(bytes);
  final versionMinor = bytes[25];
  final headerSize = view.getUint16(94, Endian.little);
  final pointsOffset = view.getUint32(96, Endian.little);
  final formatByte = bytes[104];
  // A compressed file is marked in the top bits of the format.
  if (formatByte & 0xC0 != 0) {
    throw UnsupportedError(
      'This LAS file is compressed (LAZ), which is not read yet. '
      'Decompress it to LAS first.',
    );
  }
  final format = formatByte;
  if (format > 10) {
    throw FormatException('Unknown LAS point data record format $format.');
  }
  final recordLength = view.getUint16(105, Endian.little);
  final minimum = const [20, 28, 26, 34, 57, 63, 30, 36, 38, 59, 67][format];
  if (recordLength < minimum) {
    throw FormatException(
      'LAS point records are $recordLength bytes, format $format needs '
      '$minimum.',
    );
  }
  var sourceCount = view.getUint32(107, Endian.little);
  if (versionMinor >= 4 && headerSize >= 375 && bytes.length >= 375) {
    // The 64-bit count, which a 1.4 file may use alone.
    final wide =
        view.getUint32(247, Endian.little) +
        view.getUint32(251, Endian.little) * 4294967296;
    if (wide > 0) sourceCount = wide;
  }
  if (pointsOffset + sourceCount * recordLength > bytes.length) {
    throw const FormatException('LAS point data is truncated.');
  }
  final scaleX = view.getFloat64(131, Endian.little);
  final scaleY = view.getFloat64(139, Endian.little);
  final scaleZ = view.getFloat64(147, Endian.little);
  final offsetX = view.getFloat64(155, Endian.little);
  final offsetY = view.getFloat64(163, Endian.little);
  final offsetZ = view.getFloat64(171, Endian.little);

  final (:stride, :kept) = pointBudgetStride(sourceCount, options.maxPoints);
  final colorOffset = _colorOffsets[format];
  final builder = PointCloudBuilder(
    kept,
    sourceCount,
    colors: colorOffset != null,
    intensities: true,
  );

  // The specification asks for 16-bit color, but files with 8-bit values
  // left unscaled are common. Any value past 255 settles it.
  var wideColor = false;
  if (colorOffset != null) {
    for (var i = 0; i < kept && !wideColor; i++) {
      final at = pointsOffset + i * stride * recordLength + colorOffset;
      wideColor =
          view.getUint16(at, Endian.little) > 255 ||
          view.getUint16(at + 2, Endian.little) > 255 ||
          view.getUint16(at + 4, Endian.little) > 255;
    }
  }
  final shift = wideColor ? 8 : 0;

  for (var i = 0; i < kept; i++) {
    final at = pointsOffset + i * stride * recordLength;
    builder.setPosition(
      i,
      view.getInt32(at, Endian.little) * scaleX + offsetX,
      view.getInt32(at + 4, Endian.little) * scaleY + offsetY,
      view.getInt32(at + 8, Endian.little) * scaleZ + offsetZ,
    );
    builder.setIntensity(i, view.getUint16(at + 12, Endian.little) / 65535.0);
    if (colorOffset != null) {
      builder.setColor(
        i,
        view.getUint16(at + colorOffset, Endian.little) >> shift,
        view.getUint16(at + colorOffset + 2, Endian.little) >> shift,
        view.getUint16(at + colorOffset + 4, Endian.little) >> shift,
      );
    }
  }
  return builder.build(options);
}
