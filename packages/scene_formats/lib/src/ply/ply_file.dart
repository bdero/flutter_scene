import 'dart:typed_data';

/// How the body of a PLY file is encoded.
/// {@category PLY}
enum PlyFormat {
  /// Whitespace separated text.
  ascii,

  /// Packed binary, least significant byte first.
  binaryLittleEndian,

  /// Packed binary, most significant byte first.
  binaryBigEndian,
}

/// The scalar types a PLY property can declare.
///
/// A header spells each either by its C name or its sized name, so `uchar`
/// and `uint8` both parse to [uint8].
/// {@category PLY}
enum PlyScalarType {
  /// `char` or `int8`, held in an [Int8List].
  int8(1),

  /// `uchar` or `uint8`, held in a [Uint8List].
  uint8(1),

  /// `short` or `int16`, held in an [Int16List].
  int16(2),

  /// `ushort` or `uint16`, held in a [Uint16List].
  uint16(2),

  /// `int` or `int32`, held in an [Int32List].
  int32(4),

  /// `uint` or `uint32`, held in a [Uint32List].
  uint32(4),

  /// `float` or `float32`, held in a [Float32List].
  float32(4),

  /// `double` or `float64`, held in a [Float64List].
  float64(8);

  const PlyScalarType(this.byteSize);

  /// The size of one value in a binary body.
  final int byteSize;

  /// Whether this is one of the two float types.
  bool get isFloat => this == float32 || this == float64;

  /// The type a header names [name], or null when it names none.
  static PlyScalarType? fromHeaderName(String name) => switch (name) {
    'char' || 'int8' => int8,
    'uchar' || 'uint8' => uint8,
    'short' || 'int16' => int16,
    'ushort' || 'uint16' => uint16,
    'int' || 'int32' => int32,
    'uint' || 'uint32' => uint32,
    'float' || 'float32' => float32,
    'double' || 'float64' => float64,
    _ => null,
  };

  /// A zeroed typed list of this type.
  List<num> createList(int length) => switch (this) {
    int8 => Int8List(length),
    uint8 => Uint8List(length),
    int16 => Int16List(length),
    uint16 => Uint16List(length),
    int32 => Int32List(length),
    uint32 => Uint32List(length),
    float32 => Float32List(length),
    float64 => Float64List(length),
  };
}

/// One property of a [PlyElement], stored as a column across every row of
/// the element.
///
/// A scalar property holds one value per row in [values]. A list property
/// holds every row's values back to back in [values], with row `i` spanning
/// `offsets[i]` up to `offsets[i + 1]`.
/// {@category PLY}
class PlyProperty {
  /// A scalar property with one value per row.
  PlyProperty.scalar({
    required this.name,
    required this.type,
    required this.values,
  }) : listCountType = null,
       offsets = null;

  /// A list property with a variable number of values per row.
  PlyProperty.list({
    required this.name,
    required this.type,
    required PlyScalarType this.listCountType,
    required this.values,
    required Uint32List this.offsets,
  });

  /// The property name from the header.
  final String name;

  /// The declared type of each value.
  final PlyScalarType type;

  /// The declared type of the per-row count, or null for a scalar property.
  final PlyScalarType? listCountType;

  /// The values as the typed list [type] names, a [Float32List] for
  /// [PlyScalarType.float32] and so on. It is a copy, never a view into the
  /// source bytes.
  final List<num> values;

  /// For a list property, where each row starts in [values], with one
  /// extra entry at the end. Null for a scalar property.
  final Uint32List? offsets;

  /// Whether this is a list property.
  bool get isList => offsets != null;

  /// The values as 32-bit floats. Returns [values] itself when it already
  /// is a [Float32List], otherwise a converted copy.
  Float32List toFloat32List() {
    final values = this.values;
    if (values is Float32List) return values;
    final out = Float32List(values.length);
    for (var i = 0; i < out.length; i++) {
      out[i] = values[i].toDouble();
    }
    return out;
  }
}

/// One element of a [PlyFile], a table of [count] rows with a column per
/// property.
/// {@category PLY}
class PlyElement {
  PlyElement({
    required this.name,
    required this.count,
    required this.properties,
  }) {
    for (final property in properties) {
      _byName.putIfAbsent(property.name, () => property);
    }
  }

  /// The element name from the header, such as `vertex` or `face`.
  final String name;

  /// The number of rows.
  final int count;

  /// The properties in header order.
  final List<PlyProperty> properties;

  final Map<String, PlyProperty> _byName = {};

  /// The property named [name], or null when the element has none.
  PlyProperty? property(String name) => _byName[name];
}

/// The decoded contents of a PLY file, as returned by `readPly`.
/// {@category PLY}
class PlyFile {
  PlyFile({
    required this.format,
    required this.version,
    required this.elements,
    this.comments = const [],
    this.objInfo = const [],
  });

  /// The encoding the body was read from.
  final PlyFormat format;

  /// The version from the `format` line, `1.0` in practice.
  final String version;

  /// The text of each `comment` line.
  final List<String> comments;

  /// The text of each `obj_info` line.
  final List<String> objInfo;

  /// The elements in file order.
  final List<PlyElement> elements;

  /// The first element named [name], or null when the file has none.
  PlyElement? element(String name) {
    for (final element in elements) {
      if (element.name == name) return element;
    }
    return null;
  }
}
