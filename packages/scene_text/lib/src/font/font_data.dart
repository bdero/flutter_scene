import 'dart:typed_data';

/// A font that is malformed, truncated, or in a format this reader does not
/// support.
final class FontFormatException implements Exception {
  const FontFormatException(this.message);

  final String message;

  @override
  String toString() => 'FontFormatException: $message';
}

/// Packs a four-character table or feature tag into an int.
int tagOf(String tag) {
  assert(tag.length == 4);
  return tag.codeUnitAt(0) << 24 |
      tag.codeUnitAt(1) << 16 |
      tag.codeUnitAt(2) << 8 |
      tag.codeUnitAt(3);
}

/// The four characters of a packed [tag].
String tagName(int tag) => String.fromCharCodes([
  tag >> 24 & 0xff,
  tag >> 16 & 0xff,
  tag >> 8 & 0xff,
  tag & 0xff,
]);

/// Big-endian reads over one table's bytes.
///
/// Every read is bounds-checked against the table, so a bad offset inside a
/// table cannot reach another table's bytes, and reading past the end throws
/// [FontFormatException].
extension type const FontBytes(ByteData data) {
  int get length => data.lengthInBytes;

  void check(int offset, int count) {
    if (offset < 0 || count < 0 || offset + count > data.lengthInBytes) {
      throw FontFormatException(
        'read of $count bytes at $offset past a table of ${data.lengthInBytes}',
      );
    }
  }

  int u8(int o) {
    check(o, 1);
    return data.getUint8(o);
  }

  int i8(int o) {
    check(o, 1);
    return data.getInt8(o);
  }

  int u16(int o) {
    check(o, 2);
    return data.getUint16(o);
  }

  int i16(int o) {
    check(o, 2);
    return data.getInt16(o);
  }

  int u24(int o) {
    check(o, 3);
    return data.getUint16(o) << 8 | data.getUint8(o + 2);
  }

  int u32(int o) {
    check(o, 4);
    return data.getUint32(o);
  }

  int i32(int o) {
    check(o, 4);
    return data.getInt32(o);
  }

  /// A 16.16 fixed-point number.
  double fixed(int o) => i32(o) / 65536;

  /// A 2.14 fixed-point number.
  double f2dot14(int o) => i16(o) / 16384;

  /// The [count] bytes at [offset] as their own [FontBytes].
  FontBytes sub(int offset, int count) {
    check(offset, count);
    return FontBytes(ByteData.sublistView(data, offset, offset + count));
  }

  /// The bytes from [offset] to the end.
  FontBytes from(int offset) => sub(offset, length - offset);
}
