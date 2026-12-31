// Reader for Point Cloud Data files, as the format's own documentation
// describes them (PCD version 0.7).

import 'dart:convert';
import 'dart:typed_data';

import 'point_cloud_data.dart';

class _Field {
  _Field(this.name);

  final String name;
  int size = 4;
  String type = 'F';
  int count = 1;

  // The byte offset in a binary row, and in a compressed file the offset of
  // the field's plane.
  int offset = 0;
  int plane = 0;

  // The column of the field's first value in a text row.
  int column = 0;

  int get byteLength => size * count;
}

/// Reads a PCD file in any of its three data modes, `ascii`, `binary` and
/// `binary_compressed`.
///
/// Takes positions from the `x`, `y` and `z` fields, color from `rgb` or
/// `rgba` (a packed 32-bit value, whatever type the header gives it), and
/// intensity from `intensity`, which is kept as stored and clamped to 0 to
/// 1. Points a scanner could not measure (NaN) are dropped.
/// {@category Point clouds}
PointCloudData readPcdPointCloud(
  Uint8List bytes, {
  PointCloudReadOptions options = const PointCloudReadOptions(),
}) {
  // The header is text up to and including the DATA line.
  final fields = <_Field>[];
  var points = -1, width = -1, height = 1;
  String? mode;
  var pos = 0;
  while (pos < bytes.length && mode == null) {
    var end = bytes.indexOf(0x0A, pos);
    if (end < 0) end = bytes.length;
    final line = latin1.decode(bytes.sublist(pos, end)).trim();
    pos = end + 1;
    if (line.isEmpty || line.startsWith('#')) continue;
    final parts = line.split(RegExp(r'\s+'));
    final values = parts.sublist(1);
    void perField(void Function(_Field field, String value) apply) {
      if (values.length != fields.length) {
        throw FormatException('PCD ${parts[0]} does not match FIELDS.');
      }
      for (var i = 0; i < fields.length; i++) {
        apply(fields[i], values[i]);
      }
    }

    switch (parts[0].toUpperCase()) {
      case 'FIELDS' || 'COLUMNS':
        fields.addAll(values.map(_Field.new));
      case 'SIZE':
        perField((field, value) => field.size = int.parse(value));
      case 'TYPE':
        perField((field, value) => field.type = value.toUpperCase());
      case 'COUNT':
        perField((field, value) => field.count = int.parse(value));
      case 'WIDTH':
        width = int.parse(values.first);
      case 'HEIGHT':
        height = int.parse(values.first);
      case 'POINTS':
        points = int.parse(values.first);
      case 'DATA':
        mode = values.isEmpty ? '' : values.first.toLowerCase();
    }
  }
  if (mode == null || fields.isEmpty) {
    throw const FormatException('Not a PCD file.');
  }
  if (points < 0) points = width < 0 ? 0 : width * height;
  var rowBytes = 0, column = 0;
  for (final field in fields) {
    field
      ..offset = rowBytes
      ..column = column;
    rowBytes += field.byteLength;
    column += field.count;
  }
  _Field? named(String name) {
    for (final field in fields) {
      if (field.name == name) return field;
    }
    return null;
  }

  final x = named('x'), y = named('y'), z = named('z');
  if (x == null || y == null || z == null) {
    throw const FormatException('PCD file has no x, y and z fields.');
  }
  final rgb = named('rgb') ?? named('rgba');
  final intensity = named('intensity');

  // Each source row as doubles and a packed color, read by mode.
  final rowX = Float64List(points);
  final rowY = Float64List(points);
  final rowZ = Float64List(points);
  final rowColor = rgb == null ? null : Uint32List(points);
  final rowIntensity = intensity == null ? null : Float32List(points);

  if (mode == 'ascii') {
    final scratch = Float32List(1);
    final scratchBits = Uint32List.view(scratch.buffer);
    final text = latin1.decode(Uint8List.sublistView(bytes, pos));
    var row = 0;
    for (final line in const LineSplitter().convert(text)) {
      if (row >= points) break;
      final tokens = line.trim().split(RegExp(r'\s+'));
      if (tokens.length < column) continue;
      rowX[row] = _number(tokens[x.column]);
      rowY[row] = _number(tokens[y.column]);
      rowZ[row] = _number(tokens[z.column]);
      if (rowColor != null) {
        final token = tokens[rgb!.column];
        if (rgb.type == 'F') {
          // The packed color written as the float with its bits.
          scratch[0] = _number(token);
          rowColor[row] = scratchBits[0];
        } else {
          rowColor[row] = int.parse(token) & 0xFFFFFFFF;
        }
      }
      if (rowIntensity != null) {
        rowIntensity[row] = _number(tokens[intensity!.column]);
      }
      row++;
    }
    if (row < points) {
      throw const FormatException('PCD file has fewer rows than POINTS.');
    }
  } else if (mode == 'binary' || mode == 'binary_compressed') {
    final Uint8List data;
    final bool planar;
    if (mode == 'binary') {
      if (pos + points * rowBytes > bytes.length) {
        throw const FormatException('PCD data is truncated.');
      }
      data = Uint8List.sublistView(bytes, pos);
      planar = false;
    } else {
      if (pos + 8 > bytes.length) {
        throw const FormatException('PCD data is truncated.');
      }
      final header = ByteData.sublistView(bytes, pos, pos + 8);
      final compressed = header.getUint32(0, Endian.little);
      final uncompressed = header.getUint32(4, Endian.little);
      if (pos + 8 + compressed > bytes.length) {
        throw const FormatException('PCD data is truncated.');
      }
      data = _lzfDecompress(
        Uint8List.sublistView(bytes, pos + 8, pos + 8 + compressed),
        uncompressed,
      );
      planar = true;
      // One plane a field in header order. Padding fields are not stored.
      var plane = 0;
      for (final field in fields) {
        field.plane = plane;
        if (field.name != '_') plane += field.byteLength * points;
      }
      if (plane > data.length) {
        throw const FormatException('PCD compressed data is too short.');
      }
    }
    final view = ByteData.sublistView(data);
    int at(_Field field, int row) => planar
        ? field.plane + row * field.byteLength
        : row * rowBytes + field.offset;
    double number(_Field field, int row) {
      final o = at(field, row);
      return switch ((field.type, field.size)) {
        ('F', 4) => view.getFloat32(o, Endian.little),
        ('F', 8) => view.getFloat64(o, Endian.little),
        ('I', 1) => view.getInt8(o).toDouble(),
        ('I', 2) => view.getInt16(o, Endian.little).toDouble(),
        ('I', 4) => view.getInt32(o, Endian.little).toDouble(),
        ('U', 1) => view.getUint8(o).toDouble(),
        ('U', 2) => view.getUint16(o, Endian.little).toDouble(),
        ('U', 4) => view.getUint32(o, Endian.little).toDouble(),
        _ => throw FormatException(
          'PCD field "${field.name}" has an unreadable type '
          '(${field.type}${field.size}).',
        ),
      };
    }

    for (var row = 0; row < points; row++) {
      rowX[row] = number(x, row);
      rowY[row] = number(y, row);
      rowZ[row] = number(z, row);
      if (rowColor != null) {
        // The four bytes as stored, whatever type the header claims.
        rowColor[row] = view.getUint32(at(rgb!, row), Endian.little);
      }
      if (rowIntensity != null) rowIntensity[row] = number(intensity!, row);
    }
  } else {
    throw FormatException('Unknown PCD data mode "$mode".');
  }

  // Unmeasured points are NaN in an organized cloud. Drop them, then stride.
  final valid = <int>[];
  for (var row = 0; row < points; row++) {
    if (rowX[row].isNaN || rowY[row].isNaN || rowZ[row].isNaN) continue;
    valid.add(row);
  }
  final (:stride, :kept) = pointBudgetStride(valid.length, options.maxPoints);
  final builder = PointCloudBuilder(
    kept,
    valid.length,
    colors: rowColor != null,
    intensities: rowIntensity != null,
  );
  for (var i = 0; i < kept; i++) {
    final row = valid[i * stride];
    builder.setPosition(i, rowX[row], rowY[row], rowZ[row]);
    if (rowColor != null) {
      final packed = rowColor[row];
      builder.setColor(
        i,
        (packed >> 16) & 0xFF,
        (packed >> 8) & 0xFF,
        packed & 0xFF,
      );
    }
    if (rowIntensity != null) {
      builder.setIntensity(i, rowIntensity[row].clamp(0.0, 1.0));
    }
  }
  return builder.build(options);
}

// A number of a text row. Writers spell an unmeasured value `nan`, which
// Dart's own parser does not read.
double _number(String token) {
  final value = double.tryParse(token);
  if (value != null) return value;
  return switch (token.toLowerCase()) {
    'nan' || '-nan' || '+nan' => double.nan,
    'inf' || '+inf' => double.infinity,
    '-inf' => double.negativeInfinity,
    _ => throw FormatException('PCD file has a value that is not a number.'),
  };
}

// Decompresses an LZF stream into [length] bytes. A
// control byte under 32 copies that many literals plus one. Any other holds
// a length in its top three bits (7 means another byte adds to it) and the
// high bits of a distance back into the output.
Uint8List _lzfDecompress(Uint8List input, int length) {
  final out = Uint8List(length);
  var i = 0, o = 0;
  while (i < input.length) {
    final control = input[i++];
    if (control < 32) {
      final run = control + 1;
      if (i + run > input.length || o + run > length) {
        throw const FormatException('PCD compressed data is corrupt.');
      }
      out.setRange(o, o + run, input, i);
      i += run;
      o += run;
      continue;
    }
    var run = control >> 5;
    if (run == 7) {
      if (i >= input.length) {
        throw const FormatException('PCD compressed data is corrupt.');
      }
      run += input[i++];
    }
    if (i >= input.length) {
      throw const FormatException('PCD compressed data is corrupt.');
    }
    var from = o - ((control & 0x1F) << 8) - input[i++] - 1;
    run += 2;
    if (from < 0 || o + run > length) {
      throw const FormatException('PCD compressed data is corrupt.');
    }
    // Byte by byte, since the source may overlap what is being written.
    for (var k = 0; k < run; k++) {
      out[o++] = out[from++];
    }
  }
  if (o != length) {
    throw const FormatException('PCD compressed data is too short.');
  }
  return out;
}
