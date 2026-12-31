import 'dart:convert';
import 'dart:typed_data';

/// Writes an uncompressed zip archive whose file data each start on a 64
/// byte boundary, the layout a USDZ package requires.
///
/// Follows the ZIP application note, sections 4.3.7 (local file header),
/// 4.3.12 (central directory header) and 4.3.16 (end of central directory),
/// and the USDZ specification's rule that files are stored without
/// compression and aligned to 64 bytes.
class ZipStoreWriter {
  final BytesBuilder _out = BytesBuilder();
  final List<_Entry> _entries = [];

  /// Appends [data] as the file [name].
  void add(String name, Uint8List data) {
    final nameBytes = utf8.encode(name);
    // The data follows a 30 byte header, the name, and an extra field that
    // exists only to pad. An extra field is a 4 byte header plus its data.
    final offset = _out.length;
    final unpadded = offset + 30 + nameBytes.length;
    var extra = (64 - unpadded % 64) % 64;
    if (extra != 0 && extra < 4) extra += 64;
    final crc = _crc32(data);
    final header = ByteData(30)
      ..setUint32(0, 0x04034b50, Endian.little)
      ..setUint16(4, 20, Endian.little)
      // Bit 11 marks the name as UTF-8.
      ..setUint16(6, 0x0800, Endian.little)
      ..setUint16(8, 0, Endian.little)
      ..setUint16(10, 0, Endian.little)
      ..setUint16(12, 0x21, Endian.little)
      ..setUint32(14, crc, Endian.little)
      ..setUint32(18, data.length, Endian.little)
      ..setUint32(22, data.length, Endian.little)
      ..setUint16(26, nameBytes.length, Endian.little)
      ..setUint16(28, extra, Endian.little);
    _out
      ..add(header.buffer.asUint8List())
      ..add(nameBytes);
    if (extra != 0) {
      final field = ByteData(extra)
        // An id no tool assigns a meaning to.
        ..setUint16(0, 0x1986, Endian.little)
        ..setUint16(2, extra - 4, Endian.little);
      _out.add(field.buffer.asUint8List());
    }
    _out.add(data);
    _entries.add(_Entry(nameBytes, crc, data.length, offset));
  }

  /// The finished archive.
  Uint8List finish() {
    final directoryOffset = _out.length;
    for (final entry in _entries) {
      final header = ByteData(46)
        ..setUint32(0, 0x02014b50, Endian.little)
        ..setUint16(4, 20, Endian.little)
        ..setUint16(6, 20, Endian.little)
        ..setUint16(8, 0x0800, Endian.little)
        ..setUint16(10, 0, Endian.little)
        ..setUint16(12, 0, Endian.little)
        ..setUint16(14, 0x21, Endian.little)
        ..setUint32(16, entry.crc, Endian.little)
        ..setUint32(20, entry.size, Endian.little)
        ..setUint32(24, entry.size, Endian.little)
        ..setUint16(28, entry.name.length, Endian.little)
        ..setUint32(42, entry.offset, Endian.little);
      _out
        ..add(header.buffer.asUint8List())
        ..add(entry.name);
    }
    final directorySize = _out.length - directoryOffset;
    final end = ByteData(22)
      ..setUint32(0, 0x06054b50, Endian.little)
      ..setUint16(8, _entries.length, Endian.little)
      ..setUint16(10, _entries.length, Endian.little)
      ..setUint32(12, directorySize, Endian.little)
      ..setUint32(16, directoryOffset, Endian.little);
    _out.add(end.buffer.asUint8List());
    return _out.toBytes();
  }
}

class _Entry {
  _Entry(this.name, this.crc, this.size, this.offset);

  final List<int> name;
  final int crc;
  final int size;
  final int offset;
}

final Uint32List _crcTable = () {
  final table = Uint32List(256);
  for (var n = 0; n < 256; n++) {
    var c = n;
    for (var k = 0; k < 8; k++) {
      c = (c & 1) != 0 ? 0xEDB88320 ^ (c >>> 1) : c >>> 1;
    }
    table[n] = c;
  }
  return table;
}();

// CRC-32 as ISO 3309 defines it. Every step stays under 32 bits, which the
// web's integers need.
int _crc32(Uint8List data) {
  var crc = 0xFFFFFFFF;
  for (final byte in data) {
    crc = _crcTable[(crc ^ byte) & 0xFF] ^ (crc >>> 8);
  }
  return (crc ^ 0xFFFFFFFF) >>> 0;
}
