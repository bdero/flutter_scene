// A reader and a builder for the FlatBuffers binary format, holding only what
// the shader bundle schema needs. The layout (little-endian scalars, offsets
// measured from where they are stored, tables found through a vtable, strings
// and vectors led by a 32-bit length, a buffer written leaves first) follows
// the format's description at https://flatbuffers.dev/internals/.
//
// A browser has no 64-bit integer accessors, so a 64-bit scalar is handled as
// two 32-bit halves.

import 'dart:convert';
import 'dart:typed_data';

/// Throws a [FormatException] unless [bytes] are well-formed UTF-8.
///
/// Checked here so that a corrupt string fails the same way on every runtime.
/// Some decoders assert or trap on malformed input where they should throw.
void _checkUtf8(Uint8List bytes) {
  final end = bytes.length;
  var i = 0;
  while (i < end) {
    final lead = bytes[i++];
    if (lead < 0x80) continue;
    // The range the first continuation byte may take, which rules out
    // overlong forms, surrogates and code points past U+10FFFF.
    final int extra, low, high;
    if (lead >= 0xC2 && lead <= 0xDF) {
      (extra, low, high) = (1, 0x80, 0xBF);
    } else if (lead >= 0xE0 && lead <= 0xEF) {
      (extra, low, high) = (
        2,
        lead == 0xE0 ? 0xA0 : 0x80,
        lead == 0xED ? 0x9F : 0xBF,
      );
    } else if (lead >= 0xF0 && lead <= 0xF4) {
      (extra, low, high) = (
        3,
        lead == 0xF0 ? 0x90 : 0x80,
        lead == 0xF4 ? 0x8F : 0xBF,
      );
    } else {
      throw FormatException('A string holds malformed UTF-8.', bytes, i - 1);
    }
    if (i + extra > end) {
      throw FormatException('A string ends inside a character.', bytes, i - 1);
    }
    final first = bytes[i];
    if (first < low || first > high) {
      throw FormatException('A string holds malformed UTF-8.', bytes, i);
    }
    for (var k = 1; k < extra; k++) {
      if (bytes[i + k] & 0xC0 != 0x80) {
        throw FormatException('A string holds malformed UTF-8.', bytes, i + k);
      }
    }
    i += extra;
  }
}

/// A buffer in the FlatBuffers format, read in place.
///
/// Every read is bounds checked, so a truncated or corrupt buffer throws a
/// [FormatException] instead of reading past its end.
class FlatBuffer {
  /// Reads [bytes], without copying them when they are a [Uint8List].
  FlatBuffer(List<int> bytes)
    : _data = ByteData.sublistView(
        bytes is Uint8List ? bytes : Uint8List.fromList(bytes),
      );

  final ByteData _data;

  /// The table the offset at the start of the buffer points to.
  FlatTable get root => FlatTable(this, indirect(0));

  void _check(int offset, int size) {
    if (offset >= 0 && offset + size <= _data.lengthInBytes) return;
    throw FormatException(
      'A read of $size bytes at $offset is outside the buffer of '
      '${_data.lengthInBytes} bytes.',
    );
  }

  int int8(int offset) {
    _check(offset, 1);
    return _data.getInt8(offset);
  }

  int uint16(int offset) {
    _check(offset, 2);
    return _data.getUint16(offset, Endian.little);
  }

  int int32(int offset) {
    _check(offset, 4);
    return _data.getInt32(offset, Endian.little);
  }

  int uint32(int offset) {
    _check(offset, 4);
    return _data.getUint32(offset, Endian.little);
  }

  /// The low 32 bits of the 64-bit scalar at [offset].
  int uint64Low(int offset) {
    _check(offset, 8);
    return _data.getUint32(offset, Endian.little);
  }

  /// Where the offset stored at [offset] points.
  int indirect(int offset) => offset + uint32(offset);

  /// The elements of the byte vector at [offset].
  Uint8List _vector(int offset) {
    final length = uint32(offset);
    _check(offset + 4, length);
    return Uint8List.sublistView(_data, offset + 4, offset + 4 + length);
  }
}

/// A table in a [FlatBuffer].
///
/// A field is named by its index in the schema and found through the table's
/// vtable. A field the writer left out reads as zero or null.
class FlatTable {
  /// The table at [offset] in [buffer].
  factory FlatTable(FlatBuffer buffer, int offset) {
    final vtable = offset - buffer.int32(offset);
    final vtableSize = buffer.uint16(vtable);
    if (vtableSize < 4) {
      throw FormatException('The vtable at $vtable is $vtableSize bytes.');
    }
    buffer._check(vtable, vtableSize);
    return FlatTable._(buffer, offset, vtable, vtableSize);
  }

  FlatTable._(this.buffer, this.offset, this._vtable, this._vtableSize);

  final FlatBuffer buffer;

  /// Where the table starts in [buffer].
  final int offset;

  final int _vtable;
  final int _vtableSize;

  /// Where [field] is stored, or null when the table does not hold it.
  int? _position(int field) {
    final entry = 4 + 2 * field;
    if (entry + 2 > _vtableSize) return null;
    final fieldOffset = buffer.uint16(_vtable + entry);
    return fieldOffset == 0 ? null : offset + fieldOffset;
  }

  int int8(int field) {
    final position = _position(field);
    return position == null ? 0 : buffer.int8(position);
  }

  int uint32(int field) {
    final position = _position(field);
    return position == null ? 0 : buffer.uint32(position);
  }

  /// The low 32 bits of a 64-bit [field].
  int uint64Low(int field) {
    final position = _position(field);
    return position == null ? 0 : buffer.uint64Low(position);
  }

  String? string(int field) {
    final position = _position(field);
    if (position == null) return null;
    final bytes = buffer._vector(buffer.indirect(position));
    _checkUtf8(bytes);
    return utf8.decode(bytes);
  }

  /// A view of a byte vector [field] that cannot be written through.
  Uint8List? bytes(int field) {
    final position = _position(field);
    if (position == null) return null;
    return buffer._vector(buffer.indirect(position)).asUnmodifiableView();
  }

  FlatTable? table(int field) {
    final position = _position(field);
    if (position == null) return null;
    return FlatTable(buffer, buffer.indirect(position));
  }

  /// The tables of a vector [field], each passed through [wrap].
  List<T>? tables<T>(int field, T Function(FlatTable table) wrap) {
    final position = _position(field);
    if (position == null) return null;
    final vector = buffer.indirect(position);
    final length = buffer.uint32(vector);
    buffer._check(vector + 4, 4 * length);
    return List<T>.unmodifiable([
      for (var i = 0; i < length; i++)
        wrap(FlatTable(buffer, buffer.indirect(vector + 4 + 4 * i))),
    ]);
  }

  /// Where a struct [field] of [size] bytes is stored inline.
  int? struct(int field, int size) {
    final position = _position(field);
    if (position == null) return null;
    buffer._check(position, size);
    return position;
  }
}

/// Writes a buffer in the FlatBuffers format.
///
/// The format is written back to front (strings, vectors and child tables
/// before the table that points to them, the root table last), so a position
/// here counts bytes back from the end of the buffer. The write methods
/// return such positions and the `add` methods take them.
class FlatBufferBuilder {
  Uint8List _bytes = Uint8List(1024);
  late ByteData _data = ByteData.sublistView(_bytes);

  /// Bytes written so far, which is also the position of the last write.
  int _tail = 0;

  /// The widest scalar written, which the whole buffer is aligned to.
  int _maxAlign = 1;

  /// Position of each field of the open table, zero for one not added.
  List<int>? _fields;
  int _tableEnd = 0;

  /// The position of the last write.
  int get offset => _tail;

  int _index(int position) => _bytes.length - position;

  /// Makes room for [count] scalars of [size] bytes after [extra] bytes,
  /// padded so the first scalar is aligned, and moves the tail to its start.
  void _prepare(int size, int count, {int extra = 0}) {
    if (_maxAlign < size) _maxAlign = size;
    final dataSize = size * count + extra;
    final padding = (size - (_tail + dataSize) % size) % size;
    final needed = _tail + dataSize + padding;
    if (needed > _bytes.length) {
      var capacity = _bytes.length * 2;
      while (capacity < needed) {
        capacity *= 2;
      }
      // Written bytes stay at the end. A fresh buffer is zeroed, which is
      // what padding relies on.
      final grown = Uint8List(capacity)
        ..setRange(capacity - _tail, capacity, _bytes, _bytes.length - _tail);
      _bytes = grown;
      _data = ByteData.sublistView(grown);
    }
    _tail = needed;
  }

  void _setUint32(int position, int value) =>
      _data.setUint32(_index(position), value, Endian.little);

  /// Opens a table whose schema has [fieldCount] fields.
  void startTable(int fieldCount) {
    assert(_fields == null, 'A table is already open.');
    _fields = List<int>.filled(fieldCount, 0);
    _tableEnd = _tail;
  }

  /// Adds an 8-bit [field], unless [value] is null.
  void addInt8(int field, int? value) {
    if (value == null) return;
    _prepare(1, 1);
    _fields![field] = _tail;
    _data.setInt8(_index(_tail), value);
  }

  /// Adds a 32-bit [field], unless [value] is null.
  void addUint32(int field, int? value) {
    if (value == null) return;
    _prepare(4, 1);
    _fields![field] = _tail;
    _setUint32(_tail, value);
  }

  /// Adds a 64-bit [field], unless [value] is null.
  void addUint64(int field, int? value) {
    if (value == null) return;
    _prepare(8, 1);
    _fields![field] = _tail;
    // Split with arithmetic. A browser's bitwise operators keep 32 bits.
    final low = value % 0x100000000;
    final high = (value - low) ~/ 0x100000000;
    _setUint32(_tail, low);
    _setUint32(_tail - 4, high);
  }

  /// Adds a [field] that points to the string, vector or table written at
  /// [position], unless it is null.
  void addOffset(int field, int? position) {
    if (position == null) return;
    _prepare(4, 1);
    _fields![field] = _tail;
    _setUint32(_tail, _tail - position);
  }

  /// Adds a struct [field] whose scalars were just written with
  /// [putUint32], last member first, ending at [position].
  void addStruct(int field, int position) {
    _fields![field] = position;
  }

  /// Writes one member of a struct inside the open table.
  void putUint32(int value) {
    _prepare(4, 1);
    _setUint32(_tail, value);
  }

  /// Closes the open table by writing its vtable, and returns the table's
  /// position.
  int endTable() {
    final fields = _fields!;
    _fields = null;

    // The table starts with the offset back to its vtable.
    _prepare(4, 1);
    final table = _tail;
    final tableSize = table - _tableEnd;

    // The vtable is its own size, the table's size, then where each field
    // sits in the table, zero for a field left out.
    _prepare(2, 2 + fields.length);
    final vtable = _tail;
    var index = _index(vtable);
    _data.setUint16(index, 2 * (2 + fields.length), Endian.little);
    _data.setUint16(index + 2, tableSize, Endian.little);
    index += 4;
    for (final field in fields) {
      _data.setUint16(index, field == 0 ? 0 : table - field, Endian.little);
      index += 2;
    }

    _data.setInt32(_index(table), vtable - table, Endian.little);
    return table;
  }

  /// Writes [value] as UTF-8 with its length and a trailing zero, and returns
  /// its position.
  int writeString(String value) {
    final encoded = utf8.encode(value);
    _prepare(4, 1, extra: encoded.length + 1);
    _setUint32(_tail, encoded.length);
    final start = _index(_tail) + 4;
    _bytes.setRange(start, start + encoded.length, encoded);
    return _tail;
  }

  /// Writes a vector of bytes and returns its position.
  int writeBytes(List<int> values) {
    _prepare(4, 1, extra: values.length);
    _setUint32(_tail, values.length);
    final start = _index(_tail) + 4;
    _bytes.setRange(start, start + values.length, values);
    return _tail;
  }

  /// Writes a vector that points to the tables at [positions], and returns
  /// its position.
  int writeOffsets(List<int> positions) {
    _prepare(4, 1 + positions.length);
    _setUint32(_tail, positions.length);
    var element = _tail - 4;
    for (final position in positions) {
      _setUint32(element, element - position);
      element -= 4;
    }
    return _tail;
  }

  /// Finishes the buffer with the table at [root] as its root, and returns a
  /// copy of exactly its bytes.
  ///
  /// A [fileIdentifier] is four ASCII characters, stored after the root
  /// offset.
  Uint8List finish(int root, [String? fileIdentifier]) {
    assert(_fields == null, 'A table is still open.');
    assert(fileIdentifier == null || fileIdentifier.length == 4);
    final header = fileIdentifier == null ? 4 : 8;
    _prepare(header > _maxAlign ? header : _maxAlign, 1);
    _setUint32(_tail, _tail - root);
    if (fileIdentifier != null) {
      final start = _index(_tail) + 4;
      _bytes.setRange(start, start + 4, fileIdentifier.codeUnits);
    }
    return Uint8List.fromList(Uint8List.sublistView(_bytes, _index(_tail)));
  }
}
