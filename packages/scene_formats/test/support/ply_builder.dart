import 'dart:convert';
import 'dart:typed_data';

/// One property of a [PlyTable], named as a header would name it.
class PlyColumn {
  const PlyColumn(this.name, this.type, {this.countType});

  final String name;

  /// The header type name, such as `float` or `uint8`.
  final String type;

  /// The header type name of the list count, or null for a scalar.
  final String? countType;
}

/// One element to encode. A row holds a number per scalar column and a list
/// of numbers per list column.
class PlyTable {
  const PlyTable(this.name, this.columns, this.rows);

  final String name;
  final List<PlyColumn> columns;
  final List<List<Object>> rows;
}

const Map<String, int> _sizes = {
  'char': 1,
  'int8': 1,
  'uchar': 1,
  'uint8': 1,
  'short': 2,
  'int16': 2,
  'ushort': 2,
  'uint16': 2,
  'int': 4,
  'int32': 4,
  'uint': 4,
  'uint32': 4,
  'float': 4,
  'float32': 4,
  'double': 8,
  'float64': 8,
};

/// The header for [tables] in [format], one of `ascii`,
/// `binary_little_endian` or `binary_big_endian`.
String plyHeader(
  String format,
  List<PlyTable> tables, {
  String newline = '\n',
  List<String> extraLines = const [],
}) {
  final lines = ['ply', 'format $format 1.0', ...extraLines];
  for (final table in tables) {
    lines.add('element ${table.name} ${table.rows.length}');
    for (final column in table.columns) {
      final countType = column.countType;
      lines.add(
        countType == null
            ? 'property ${column.type} ${column.name}'
            : 'property list $countType ${column.type} ${column.name}',
      );
    }
  }
  lines.add('end_header');
  return lines.map((line) => '$line$newline').join();
}

/// Encodes [tables] as a whole PLY file in [format].
Uint8List buildPly(
  String format,
  List<PlyTable> tables, {
  String newline = '\n',
  List<String> extraLines = const [],
}) {
  final out = BytesBuilder();
  out.add(
    utf8.encode(
      plyHeader(format, tables, newline: newline, extraLines: extraLines),
    ),
  );
  if (format == 'ascii') {
    final body = StringBuffer();
    for (final table in tables) {
      for (final row in table.rows) {
        final words = <String>[];
        for (final value in row) {
          if (value is List) {
            words.add('${value.length}');
            words.addAll(value.map((v) => '$v'));
          } else {
            words.add('$value');
          }
        }
        body.write('${words.join(' ')}$newline');
      }
    }
    out.add(utf8.encode(body.toString()));
    return out.toBytes();
  }

  final endian = format == 'binary_little_endian' ? Endian.little : Endian.big;
  final scratch = ByteData(8);
  void put(String type, num value) {
    final size = _sizes[type]!;
    switch (type) {
      case 'char' || 'int8':
        scratch.setInt8(0, value.toInt());
      case 'uchar' || 'uint8':
        scratch.setUint8(0, value.toInt());
      case 'short' || 'int16':
        scratch.setInt16(0, value.toInt(), endian);
      case 'ushort' || 'uint16':
        scratch.setUint16(0, value.toInt(), endian);
      case 'int' || 'int32':
        scratch.setInt32(0, value.toInt(), endian);
      case 'uint' || 'uint32':
        scratch.setUint32(0, value.toInt(), endian);
      case 'float' || 'float32':
        scratch.setFloat32(0, value.toDouble(), endian);
      case 'double' || 'float64':
        scratch.setFloat64(0, value.toDouble(), endian);
    }
    out.add(Uint8List.fromList(scratch.buffer.asUint8List(0, size)));
  }

  for (final table in tables) {
    for (final row in table.rows) {
      for (var c = 0; c < table.columns.length; c++) {
        final column = table.columns[c];
        final value = row[c];
        if (value is List) {
          put(column.countType!, value.length);
          for (final item in value) {
            put(column.type, item as num);
          }
        } else {
          put(column.type, value as num);
        }
      }
    }
  }
  return out.toBytes();
}
