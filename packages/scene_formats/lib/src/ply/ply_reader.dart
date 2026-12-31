import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../ascii_scanner.dart';
import 'ply_file.dart';

// The span of a binary table decoded before moving to the next rows.
const int _blockBytes = 256 * 1024;

class _PropertySpec {
  _PropertySpec(this.name, this.type, this.countType);

  final String name;
  final PlyScalarType type;

  // Null for a scalar property.
  final PlyScalarType? countType;
}

class _ElementSpec {
  _ElementSpec(this.name, this.count);

  final String name;
  final int count;
  final List<_PropertySpec> properties = [];

  bool get hasLists => properties.any((p) => p.countType != null);
}

class _Header {
  PlyFormat? format;
  String version = '';
  final List<String> comments = [];
  final List<String> objInfo = [];
  final List<_ElementSpec> elements = [];

  // The first byte after the end_header line.
  int bodyOffset = 0;
  int lineCount = 0;
}

/// Reads a PLY file into columns, one typed list per property.
///
/// Handles the ASCII, binary little endian and binary big endian encodings,
/// and any element and property names. Every column is decoded, including
/// elements the caller has no use for.
///
/// Throws a [FormatException] for a malformed header or a body shorter than
/// the header declares.
/// {@category PLY}
PlyFile readPly(Uint8List bytes) {
  // TODO(ply): Take a filter naming the elements and properties to decode,
  // so a caller that wants a few columns of a wide table skips the rest.
  final header = _readHeader(bytes);
  final format = header.format!;
  final elements = <PlyElement>[];
  if (format == PlyFormat.ascii) {
    final scanner = AsciiScanner(
      bytes,
      format: 'PLY',
      start: header.bodyOffset,
      line: header.lineCount + 1,
    );
    for (final spec in header.elements) {
      elements.add(_readAsciiElement(scanner, spec));
    }
  } else {
    final reader = _BinaryReader(
      ByteData.sublistView(bytes),
      format == PlyFormat.binaryLittleEndian ? Endian.little : Endian.big,
      header.bodyOffset,
    );
    for (final spec in header.elements) {
      elements.add(
        spec.hasLists ? reader.readRows(spec) : reader.readColumns(spec),
      );
    }
  }
  return PlyFile(
    format: format,
    version: header.version,
    comments: header.comments,
    objInfo: header.objInfo,
    elements: elements,
  );
}

List<String> _words(String line) {
  final words = <String>[];
  var start = -1;
  for (var i = 0; i <= line.length; i++) {
    final blank = i == line.length || line.codeUnitAt(i) <= 0x20;
    if (!blank) {
      if (start < 0) start = i;
      continue;
    }
    if (start < 0) continue;
    words.add(line.substring(start, i));
    start = -1;
  }
  return words;
}

_Header _readHeader(Uint8List bytes) {
  // Checked up front so a file of some other kind is not scanned for a line
  // break first.
  if (bytes.length < 3 ||
      bytes[0] != 0x70 ||
      bytes[1] != 0x6C ||
      bytes[2] != 0x79) {
    throw const FormatException(
      'PLY file does not start with the "ply" magic line',
    );
  }
  final header = _Header();
  var pos = 0;
  var ended = false;
  while (pos < bytes.length) {
    var lineEnd = pos;
    while (lineEnd < bytes.length && bytes[lineEnd] != 0x0A) {
      lineEnd++;
    }
    final line = utf8
        .decode(
          Uint8List.sublistView(bytes, pos, lineEnd),
          allowMalformed: true,
        )
        .trim();
    pos = lineEnd < bytes.length ? lineEnd + 1 : lineEnd;
    header.lineCount++;

    if (header.lineCount == 1) {
      if (line != 'ply') {
        throw const FormatException(
          'PLY file does not start with the "ply" magic line',
        );
      }
      continue;
    }
    if (line.isEmpty) continue;
    final words = _words(line);
    final keyword = words[0];
    if (keyword == 'end_header') {
      ended = true;
      break;
    }
    switch (keyword) {
      case 'format':
        _readFormatLine(header, words);
      case 'comment':
        header.comments.add(line.substring(keyword.length).trim());
      case 'obj_info':
        header.objInfo.add(line.substring(keyword.length).trim());
      case 'element':
        header.elements.add(_readElementLine(header, words));
      case 'property':
        if (header.elements.isEmpty) {
          throw FormatException(
            'PLY header line ${header.lineCount} declares a property before '
            'any element',
          );
        }
        header.elements.last.properties.add(_readPropertyLine(header, words));
      default:
        throw FormatException(
          'PLY header line ${header.lineCount} starts with unknown keyword '
          '"$keyword"',
        );
    }
  }
  if (!ended) {
    throw const FormatException('PLY header has no end_header line');
  }
  if (header.format == null) {
    throw const FormatException('PLY header has no format line');
  }
  header.bodyOffset = pos;
  return header;
}

void _readFormatLine(_Header header, List<String> words) {
  if (words.length < 3) {
    throw FormatException(
      'PLY format line ${header.lineCount} needs an encoding and a version',
    );
  }
  header.format = switch (words[1]) {
    'ascii' => PlyFormat.ascii,
    'binary_little_endian' => PlyFormat.binaryLittleEndian,
    'binary_big_endian' => PlyFormat.binaryBigEndian,
    _ => throw FormatException(
      'PLY header names unknown encoding "${words[1]}"',
    ),
  };
  header.version = words[2];
}

_ElementSpec _readElementLine(_Header header, List<String> words) {
  final count = words.length == 3 ? int.tryParse(words[2]) : null;
  if (count == null || count < 0) {
    throw FormatException(
      'PLY element line ${header.lineCount} needs a name and a row count',
    );
  }
  return _ElementSpec(words[1], count);
}

_PropertySpec _readPropertyLine(_Header header, List<String> words) {
  PlyScalarType type(String name) =>
      PlyScalarType.fromHeaderName(name) ??
      (throw FormatException(
        'PLY header line ${header.lineCount} names unknown type "$name"',
      ));

  if (words.length == 3) return _PropertySpec(words[2], type(words[1]), null);
  if (words.length == 5 && words[1] == 'list') {
    final countType = type(words[2]);
    if (countType.isFloat) {
      throw FormatException(
        'PLY header line ${header.lineCount} gives a list a float count type',
      );
    }
    return _PropertySpec(words[4], type(words[3]), countType);
  }
  throw FormatException(
    'PLY property line ${header.lineCount} needs a type and a name',
  );
}

FormatException _truncated(_ElementSpec spec, int row) => FormatException(
  'PLY body is truncated, element "${spec.name}" ends at row $row of '
  '${spec.count}',
);

/// Decodes binary element bodies in file order.
class _BinaryReader {
  _BinaryReader(this._data, this._endian, this._offset);

  final ByteData _data;
  final Endian _endian;
  int _offset;

  /// Reads an element of scalar properties, whose rows share one stride, a
  /// column at a time.
  PlyElement readColumns(_ElementSpec spec) {
    final specs = spec.properties;
    final count = spec.count;
    var stride = 0;
    for (final property in specs) {
      stride += property.type.byteSize;
    }
    final needed = count * stride;
    final remaining = _data.lengthInBytes - _offset;
    if (needed > remaining) {
      throw FormatException(
        'PLY body is truncated, element "${spec.name}" needs $needed bytes '
        'and $remaining remain',
      );
    }
    final columns = [
      for (final property in specs) property.type.createList(count),
    ];

    // Rows are taken a block at a time and each column filled across the
    // block, so a wide table stays in cache while the inner loops stay tight.
    final blockRows = stride == 0 ? count : math.max(64, _blockBytes ~/ stride);
    for (var row = 0; row < count; row += blockRows) {
      final rows = math.min(blockRows, count - row);
      var at = _offset + row * stride;
      for (var p = 0; p < specs.length; p++) {
        final type = specs[p].type;
        _readRun(type, at, stride, rows, columns[p], row);
        at += type.byteSize;
      }
    }
    _offset += needed;
    return PlyElement(
      name: spec.name,
      count: count,
      properties: [
        for (var p = 0; p < specs.length; p++)
          PlyProperty.scalar(
            name: specs[p].name,
            type: specs[p].type,
            values: columns[p],
          ),
      ],
    );
  }

  /// Reads an element with list properties, whose rows vary in size. One
  /// pass sizes the lists and checks bounds, a second fills the columns.
  PlyElement readRows(_ElementSpec spec) {
    final data = _data;
    final specs = spec.properties;
    final propertyCount = specs.length;
    final count = spec.count;
    final end = data.lengthInBytes;

    final totals = List<int>.filled(propertyCount, 0);
    var at = _offset;
    for (var row = 0; row < count; row++) {
      for (var p = 0; p < propertyCount; p++) {
        final property = specs[p];
        final countType = property.countType;
        if (countType == null) {
          at += property.type.byteSize;
        } else {
          if (at + countType.byteSize > end) throw _truncated(spec, row);
          final length = _readInt(countType, at);
          if (length < 0) {
            throw FormatException(
              'PLY element "${spec.name}" row $row has a negative list '
              'length in "${property.name}"',
            );
          }
          at += countType.byteSize + length * property.type.byteSize;
          totals[p] += length;
        }
        if (at > end) throw _truncated(spec, row);
      }
    }

    final columns = <List<num>>[];
    final offsets = <Uint32List?>[];
    for (var p = 0; p < propertyCount; p++) {
      final property = specs[p];
      if (property.countType == null) {
        columns.add(property.type.createList(count));
        offsets.add(null);
        continue;
      }
      if (totals[p] > 0xFFFFFFFF) {
        throw FormatException(
          'PLY list property "${property.name}" holds more than 4294967295 '
          'values, which is not supported',
        );
      }
      columns.add(property.type.createList(totals[p]));
      offsets.add(Uint32List(count + 1));
    }

    final filled = List<int>.filled(propertyCount, 0);
    at = _offset;
    for (var row = 0; row < count; row++) {
      for (var p = 0; p < propertyCount; p++) {
        final property = specs[p];
        final countType = property.countType;
        if (countType == null) {
          _readRun(property.type, at, 0, 1, columns[p], row);
          at += property.type.byteSize;
          continue;
        }
        final length = _readInt(countType, at);
        at += countType.byteSize;
        final start = filled[p];
        final size = property.type.byteSize;
        _readRun(property.type, at, size, length, columns[p], start);
        at += length * size;
        filled[p] = start + length;
        offsets[p]![row + 1] = start + length;
      }
    }
    _offset = at;

    return PlyElement(
      name: spec.name,
      count: count,
      properties: [
        for (var p = 0; p < propertyCount; p++)
          specs[p].countType == null
              ? PlyProperty.scalar(
                  name: specs[p].name,
                  type: specs[p].type,
                  values: columns[p],
                )
              : PlyProperty.list(
                  name: specs[p].name,
                  type: specs[p].type,
                  listCountType: specs[p].countType!,
                  values: columns[p],
                  offsets: offsets[p]!,
                ),
      ],
    );
  }

  int _readInt(PlyScalarType type, int at) => switch (type) {
    PlyScalarType.uint8 => _data.getUint8(at),
    PlyScalarType.int8 => _data.getInt8(at),
    PlyScalarType.uint16 => _data.getUint16(at, _endian),
    PlyScalarType.int16 => _data.getInt16(at, _endian),
    PlyScalarType.uint32 => _data.getUint32(at, _endian),
    PlyScalarType.int32 => _data.getInt32(at, _endian),
    PlyScalarType.float32 || PlyScalarType.float64 => throw StateError(
      'float types are rejected as list counts when the header is read',
    ),
  };

  // Copies [length] values spaced [stride] bytes apart into [column] from
  // [start]. One tight loop per type, so no value is boxed or dispatched.
  void _readRun(
    PlyScalarType type,
    int at,
    int stride,
    int length,
    List<num> column,
    int start,
  ) {
    final data = _data;
    final endian = _endian;
    switch (type) {
      case PlyScalarType.int32:
        final out = column as Int32List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getInt32(at, endian);
        }
      case PlyScalarType.uint32:
        final out = column as Uint32List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getUint32(at, endian);
        }
      case PlyScalarType.float32:
        final out = column as Float32List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getFloat32(at, endian);
        }
      case PlyScalarType.float64:
        final out = column as Float64List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getFloat64(at, endian);
        }
      case PlyScalarType.uint8:
        final out = column as Uint8List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getUint8(at);
        }
      case PlyScalarType.int8:
        final out = column as Int8List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getInt8(at);
        }
      case PlyScalarType.uint16:
        final out = column as Uint16List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getUint16(at, endian);
        }
      case PlyScalarType.int16:
        final out = column as Int16List;
        for (var i = 0; i < length; i++, at += stride) {
          out[start + i] = data.getInt16(at, endian);
        }
    }
  }
}

// A growable typed column for list values, whose total is unknown until an
// ASCII body has been read through.
class _GrowableColumn {
  _GrowableColumn(this.type) : values = type.createList(256);

  final PlyScalarType type;
  List<num> values;
  int length = 0;

  void add(num value) {
    if (length == values.length) {
      values = type.createList(length * 2)..setRange(0, length, values);
    }
    values[length++] = value;
  }

  List<num> take() => values.sublist(0, length);
}

PlyElement _readAsciiElement(AsciiScanner s, _ElementSpec spec) {
  final specs = spec.properties;
  final propertyCount = specs.length;
  final count = spec.count;

  // Every value takes a digit and a separator at least, which bounds the
  // rows a body can hold before any column is allocated.
  final remaining = s.end - s.pos;
  if (count * propertyCount * 2 > remaining + 1) {
    throw FormatException(
      'PLY body is truncated, element "${spec.name}" declares $count rows '
      'and $remaining bytes remain',
    );
  }

  if (propertyCount == 0) {
    return PlyElement(name: spec.name, count: count, properties: const []);
  }

  final scalars = <List<num>?>[];
  final lists = <_GrowableColumn?>[];
  final offsets = <Uint32List?>[];
  for (final property in specs) {
    final isList = property.countType != null;
    scalars.add(isList ? null : property.type.createList(count));
    lists.add(isList ? _GrowableColumn(property.type) : null);
    offsets.add(isList ? Uint32List(count + 1) : null);
  }

  for (var row = 0; row < count; row++) {
    for (var p = 0; p < propertyCount; p++) {
      final property = specs[p];
      s.skipWhitespace();
      if (s.isAtEnd) throw _truncated(spec, row);
      final column = scalars[p];
      if (column != null) {
        column[row] = property.type.isFloat
            ? s.readDouble()
            : s.readIntLenient();
        continue;
      }
      final length = s.readIntLenient();
      if (length < 0 || length > s.end - s.pos) throw _truncated(spec, row);
      final list = lists[p]!;
      final isFloat = property.type.isFloat;
      for (var i = 0; i < length; i++) {
        s.skipWhitespace();
        if (s.isAtEnd) throw _truncated(spec, row);
        list.add(isFloat ? s.readDouble() : s.readIntLenient());
      }
      offsets[p]![row + 1] = list.length;
    }
  }

  return PlyElement(
    name: spec.name,
    count: count,
    properties: [
      for (var p = 0; p < propertyCount; p++)
        specs[p].countType == null
            ? PlyProperty.scalar(
                name: specs[p].name,
                type: specs[p].type,
                values: scalars[p]!,
              )
            : PlyProperty.list(
                name: specs[p].name,
                type: specs[p].type,
                listCountType: specs[p].countType!,
                values: lists[p]!.take(),
                offsets: offsets[p]!,
              ),
    ],
  );
}
