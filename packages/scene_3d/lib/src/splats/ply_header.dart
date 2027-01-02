// A reader for the headers of binary little-endian PLY files.

import 'dart:math' as math;
import 'dart:typed_data';

/// One property of a PLY element.
class PlyProperty {
  PlyProperty(this.name, this.type, this.offset);

  /// The property's name.
  final String name;

  /// Its scalar type, as [PlyScalar] names them.
  final PlyScalar type;

  /// Its byte offset within one record of the element.
  final int offset;
}

/// The scalar types a PLY property can have.
enum PlyScalar {
  int8(1),
  uint8(1),
  int16(2),
  uint16(2),
  int32(4),
  uint32(4),
  float32(4),
  float64(8);

  const PlyScalar(this.size);

  /// The size of one value in bytes.
  final int size;

  static const Map<String, PlyScalar> _names = {
    'char': int8,
    'int8': int8,
    'uchar': uint8,
    'uint8': uint8,
    'short': int16,
    'int16': int16,
    'ushort': uint16,
    'uint16': uint16,
    'int': int32,
    'int32': int32,
    'uint': uint32,
    'uint32': uint32,
    'float': float32,
    'float32': float32,
    'double': float64,
    'float64': float64,
  };
}

/// One element of a PLY file, a run of fixed-size records.
class PlyElement {
  PlyElement(this.name, this.count);

  /// The element's name.
  final String name;

  /// How many records it holds.
  final int count;

  /// Its properties by name.
  final Map<String, PlyProperty> properties = {};

  /// The size of one record in bytes.
  int stride = 0;

  /// The byte offset of its first record in the file.
  int dataOffset = 0;

  /// The size of all its records in bytes.
  int get byteLength => count * stride;
}

/// The header of a binary little-endian PLY file.
class PlyHeader {
  PlyHeader(this.elements, this.dataOffset);

  /// The elements in file order.
  final List<PlyElement> elements;

  /// The byte offset of the first element's records.
  final int dataOffset;

  /// The element named [name], or null.
  PlyElement? element(String name) {
    for (final element in elements) {
      if (element.name == name) return element;
    }
    return null;
  }
}

/// Parses the header of a binary little-endian PLY in [bytes]. Elements with
/// list properties are rejected, since their records have no fixed size.
PlyHeader parsePlyHeader(Uint8List bytes) {
  const terminator = 'end_header\n';
  final end = _indexOf(bytes, terminator.codeUnits);
  if (end < 0) {
    throw const FormatException('PLY header is missing end_header.');
  }
  final dataOffset = end + terminator.length;
  final lines = String.fromCharCodes(
    Uint8List.sublistView(bytes, 0, end),
  ).split(RegExp(r'\r?\n'));
  if (lines.isEmpty || lines.first.trim() != 'ply') {
    throw const FormatException('Not a PLY file.');
  }

  final elements = <PlyElement>[];
  var sawFormat = false;
  for (final raw in lines.skip(1)) {
    final line = raw.trim();
    if (line.isEmpty || line.startsWith('comment')) continue;
    final parts = line.split(RegExp(r'\s+'));
    switch (parts[0]) {
      case 'format':
        if (parts.length < 2 || parts[1] != 'binary_little_endian') {
          throw FormatException(
            'Only binary little-endian PLYs are supported '
            '(got "${parts.length > 1 ? parts[1] : ''}").',
          );
        }
        sawFormat = true;
      case 'element':
        if (parts.length < 3) {
          throw const FormatException('PLY element line is malformed.');
        }
        elements.add(PlyElement(parts[1], int.parse(parts[2])));
      case 'property':
        if (elements.isEmpty || parts.length < 3) {
          throw const FormatException('PLY property line is malformed.');
        }
        if (parts[1] == 'list') {
          throw const FormatException('PLY list properties are not supported.');
        }
        final type = PlyScalar._names[parts[1]];
        if (type == null) {
          throw FormatException('Unknown PLY property type "${parts[1]}".');
        }
        final element = elements.last;
        element.properties[parts[2]] = PlyProperty(
          parts[2],
          type,
          element.stride,
        );
        element.stride += type.size;
    }
  }
  if (!sawFormat) {
    throw const FormatException('PLY header is missing its format.');
  }
  var offset = dataOffset;
  for (final element in elements) {
    element.dataOffset = offset;
    offset += element.byteLength;
  }
  return PlyHeader(elements, dataOffset);
}

int _indexOf(Uint8List haystack, List<int> needle) {
  final limit = math.min(haystack.length - needle.length, 64 * 1024);
  outer:
  for (var i = 0; i <= limit; i++) {
    for (var j = 0; j < needle.length; j++) {
      if (haystack[i + j] != needle[j]) continue outer;
    }
    return i;
  }
  return -1;
}
