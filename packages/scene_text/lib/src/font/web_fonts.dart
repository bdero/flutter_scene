import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:brotli_fast/brotli_fast.dart';

import 'font_data.dart';

const _decodedLimit = 256 * 1024 * 1024;

/// Decodes WOFF or WOFF2 into an sfnt font or TrueType collection.
///
/// Plain sfnt and collection bytes are returned unchanged. Untransformed
/// tables are preserved byte for byte, including the stored head adjustment.
/// Throws [FontFormatException] for malformed containers or decoded data
/// exceeding 256 MB.
Uint8List decodeWebFont(Uint8List bytes) {
  final data = FontBytes(ByteData.sublistView(bytes));
  final signature = data.u32(0);
  if (signature == tagOf('wOFF')) return _decodeWoff(data);
  if (signature == tagOf('wOF2')) return _decodeWoff2(data);
  return bytes;
}

Never _badWebFont(String message) => throw FontFormatException(message);

int _boundedSize(int size) {
  if (size < 0 || size > _decodedLimit) {
    _badWebFont('decoded font exceeds 256 MB');
  }
  return size;
}

int _align4(int size) => (size + 3) ~/ 4 * 4;

Uint8List _view(FontBytes data) =>
    Uint8List.view(data.data.buffer, data.data.offsetInBytes, data.length);

FontBytes _fontBytes(Uint8List bytes) => FontBytes(ByteData.sublistView(bytes));

void _checkFlavor(int flavor) {
  if (flavor != 0x00010000 &&
      flavor != tagOf('OTTO') &&
      flavor != tagOf('true')) {
    _badWebFont('invalid sfnt flavor');
  }
}

void _checkTableCount(int count) {
  if (count == 0 || count > 4095) _badWebFont('invalid sfnt table count');
}

void _padding(FontBytes data, int start, int end) {
  if (end < start || end - start > 3) _badWebFont('invalid block padding');
  data.check(start, end - start);
  for (var i = start; i < end; i++) {
    if (data.u8(i) != 0) _badWebFont('nonzero block padding');
  }
}

void _checkTail(FontBytes data, int end, int headerOffset) {
  final metaOffset = data.u32(headerOffset);
  final metaLength = data.u32(headerOffset + 4);
  final metaOriginal = data.u32(headerOffset + 8);
  final privateOffset = data.u32(headerOffset + 12);
  final privateLength = data.u32(headerOffset + 16);
  if (metaOffset == 0) {
    if (metaLength != 0 || metaOriginal != 0) {
      _badWebFont('inconsistent metadata length');
    }
  } else {
    if (metaLength == 0 || metaOriginal == 0 || metaOffset != _align4(end)) {
      _badWebFont('invalid metadata block');
    }
    _padding(data, end, metaOffset);
    data.check(metaOffset, metaLength);
    end = metaOffset + metaLength;
  }
  if (privateOffset == 0) {
    if (privateLength != 0) _badWebFont('inconsistent private length');
  } else {
    if (privateLength == 0 || privateOffset != _align4(end)) {
      _badWebFont('invalid private block');
    }
    _padding(data, end, privateOffset);
    data.check(privateOffset, privateLength);
    end = privateOffset + privateLength;
  }
  _padding(data, end, data.length);
}

final class _WebTable {
  _WebTable(this.tag, this.originalLength, this.streamLength, this.transformed);
  final int tag;
  final int originalLength;
  final int streamLength;
  final bool transformed;
  late FontBytes encoded;
  FontBytes? decoded;
  int offset = 0;
  int checksum = 0;
  (int, int)? glyphShape;
}

final class _WebFace {
  _WebFace(this.flavor, this.tables) {
    _checkFlavor(flavor);
    _checkTableCount(tables.length);
    for (final table in tables) {
      if (byTag.containsKey(table.tag)) _badWebFont('duplicate table tag');
      byTag[table.tag] = table;
    }
  }
  final int flavor;
  final List<_WebTable> tables;
  final Map<int, _WebTable> byTag = {};
}

_WebTable _need(_WebFace face, String tag) =>
    face.byTag[tagOf(tag)] ?? _badWebFont('missing $tag table');

FontBytes _decoded(_WebTable table) =>
    table.decoded ?? _badWebFont('unresolved table transform');

Uint8List _decodeWoff(FontBytes data) {
  data.check(0, 44);
  final flavor = data.u32(4);
  _checkFlavor(flavor);
  if (data.u32(8) != data.length || data.u16(14) != 0) {
    _badWebFont('invalid WOFF header');
  }
  final count = data.u16(12);
  _checkTableCount(count);
  data.check(44, count * 20);
  final expectedSize = _boundedSize(data.u32(16));
  var size = 12 + count * 16;
  final tables = <_WebTable>[];
  final blocks = <(int, int)>[];
  for (var i = 0; i < count; i++) {
    final record = 44 + i * 20;
    final offset = data.u32(record + 4);
    final compressedLength = data.u32(record + 8);
    final originalLength = _boundedSize(data.u32(record + 12));
    if (compressedLength > originalLength ||
        offset % 4 != 0 ||
        offset < 44 + count * 20) {
      _badWebFont('invalid WOFF table range');
    }
    final table = _WebTable(
      data.u32(record),
      originalLength,
      compressedLength,
      false,
    );
    table.encoded = data.sub(offset, compressedLength);
    tables.add(table);
    blocks.add((offset, compressedLength));
    size = _boundedSize(size + _align4(originalLength));
  }
  if (size != expectedSize) _badWebFont('inconsistent WOFF sfnt size');
  final face = _WebFace(flavor, tables);
  blocks.sort((a, b) => a.$1.compareTo(b.$1));
  var end = 44 + count * 20;
  for (final block in blocks) {
    if (block.$1 != _align4(end)) _badWebFont('overlapping WOFF tables');
    _padding(data, end, block.$1);
    end = block.$1 + block.$2;
  }
  _checkTail(data, end, 24);
  for (final table in tables) {
    table.decoded = table.streamLength == table.originalLength
        ? table.encoded
        : _fontBytes(_inflateTable(table.encoded, table.originalLength));
  }
  return _assemble([face], tables);
}

Uint8List _inflateTable(FontBytes compressed, int expected) {
  // WOFF 1.0, Font Data Tables.
  try {
    compressed.check(0, 6);
    final cmf = compressed.u8(0), flg = compressed.u8(1);
    if (cmf & 15 != 8 ||
        cmf >> 4 > 7 ||
        flg & 32 != 0 ||
        (cmf * 256 + flg) % 31 != 0) {
      _badWebFont('invalid zlib header');
    }
    _validateDeflate(compressed.sub(2, compressed.length - 6), expected);
    final input = InputMemoryStream(_view(compressed.from(2)));
    final output = _BoundedInflateOutput(expected);
    Inflate.stream(input, output: output);
    if (input.length != 4 || output.length != expected) {
      _badWebFont('inconsistent zlib length');
    }
    final bytes = output.getBytes();
    final decoded = _fontBytes(bytes);
    var a = 1, b = 0;
    for (var i = 0; i < decoded.length; i++) {
      a = (a + decoded.u8(i)) % 65521;
      b = (b + a) % 65521;
    }
    if (b * 65536 + a != compressed.u32(compressed.length - 4)) {
      _badWebFont('invalid zlib checksum');
    }
    return bytes;
  } on FontFormatException {
    rethrow;
  } catch (_) {
    _badWebFont('invalid zlib stream');
  }
}

final class _BoundedInflateOutput extends OutputMemoryStream {
  _BoundedInflateOutput(this.limit) : super(size: limit);
  final int limit;

  void _check(int count) {
    if (count < 0 || length + count > limit) {
      _badWebFont('zlib output exceeds declared length');
    }
  }

  @override
  void writeByte(int value) {
    _check(1);
    super.writeByte(value);
  }

  @override
  void writeBytes(List<int> bytes, {int? length}) {
    _check(length ?? bytes.length);
    super.writeBytes(bytes, length: length);
  }

  @override
  void writeStream(InputStream stream) {
    _check(stream.length);
    super.writeStream(stream);
  }

  @override
  void writeBackReference(int distance, int count) {
    _check(count);
    if (distance <= 0 || distance > length) {
      _badWebFont('invalid zlib back reference');
    }
    while (count > 0) {
      final n = count < distance ? count : distance;
      writeBytes(subset(length - distance, length - distance + n));
      count -= n;
    }
  }

  @override
  void reserve(int total) {
    if (total > limit) _badWebFont('zlib output exceeds declared length');
  }
}

const _knownTags = [
  'cmap',
  'head',
  'hhea',
  'hmtx',
  'maxp',
  'name',
  'OS/2',
  'post',
  'cvt ',
  'fpgm',
  'glyf',
  'loca',
  'prep',
  'CFF ',
  'VORG',
  'EBDT',
  'EBLC',
  'gasp',
  'hdmx',
  'kern',
  'LTSH',
  'PCLT',
  'VDMX',
  'vhea',
  'vmtx',
  'BASE',
  'GDEF',
  'GPOS',
  'GSUB',
  'EBSC',
  'JSTF',
  'MATH',
  'CBDT',
  'CBLC',
  'COLR',
  'CPAL',
  'SVG ',
  'sbix',
  'acnt',
  'avar',
  'bdat',
  'bloc',
  'bsln',
  'cvar',
  'fdsc',
  'feat',
  'fmtx',
  'fvar',
  'gvar',
  'hsty',
  'just',
  'lcar',
  'mort',
  'morx',
  'opbd',
  'prop',
  'trak',
  'Zapf',
  'Silf',
  'Glat',
  'Gloc',
  'Feat',
  'Sill',
];

final class _WebReader {
  _WebReader(this.data, this.position);
  final FontBytes data;
  int position;
  int u8() => data.u8(position++);
  int u32() {
    final value = data.u32(position);
    position += 4;
    return value;
  }

  int uint255() {
    final code = u8();
    if (code == 253) {
      final value = data.u16(position);
      position += 2;
      return value;
    }
    if (code == 254) return 506 + u8();
    if (code == 255) return 253 + u8();
    return code;
  }

  int base128() {
    var value = 0;
    for (var i = 0; i < 5; i++) {
      final next = u8();
      if (i == 0 && next == 128) _badWebFont('leading zero in UIntBase128');
      value = value * 128 + (next & 127);
      if (value > 0xffffffff) _badWebFont('UIntBase128 overflow');
      if (next & 128 == 0) return value;
    }
    _badWebFont('unterminated UIntBase128');
  }
}

Uint8List _decodeWoff2(FontBytes data) {
  data.check(0, 48);
  if (data.u32(8) != data.length) _badWebFont('invalid WOFF2 file length');
  _boundedSize(data.u32(16));
  final count = data.u16(12);
  if (count == 0) _badWebFont('empty WOFF2 directory');
  data.check(48, count * 2);
  final reader = _WebReader(data, 48);
  final tables = <_WebTable>[];
  var streamSize = 0, originalSize = 0;
  for (var i = 0; i < count; i++) {
    final flags = reader.u8();
    final tagIndex = flags & 63;
    final tag = tagIndex == 63 ? reader.u32() : tagOf(_knownTags[tagIndex]);
    final version = flags >> 6;
    final glyphTable = tag == tagOf('glyf') || tag == tagOf('loca');
    if (glyphTable
        ? version != 0 && version != 3
        : version != 0 && !(tag == tagOf('hmtx') && version == 1)) {
      _badWebFont('unknown WOFF2 transform');
    }
    final transformed = glyphTable ? version == 0 : version != 0;
    final originalLength = _boundedSize(reader.base128());
    final streamLength = transformed
        ? _boundedSize(reader.base128())
        : originalLength;
    if (tag == tagOf('loca') && transformed && streamLength != 0) {
      _badWebFont('transformed loca must be empty');
    }
    tables.add(_WebTable(tag, originalLength, streamLength, transformed));
    streamSize = _boundedSize(streamSize + streamLength);
    originalSize = _boundedSize(originalSize + _align4(originalLength));
  }
  final flavor = data.u32(4);
  final faces = <_WebFace>[];
  int? collectionVersion;
  if (flavor == tagOf('ttcf')) {
    collectionVersion = reader.u32();
    if (collectionVersion != 0x10000 && collectionVersion != 0x20000) {
      _badWebFont('invalid collection version');
    }
    final faceCount = reader.uint255();
    if (faceCount == 0) _badWebFont('empty WOFF2 collection');
    data.check(reader.position, faceCount * 6);
    var directorySize =
        12 + 4 * faceCount + (collectionVersion == 0x20000 ? 12 : 0);
    for (var i = 0; i < faceCount; i++) {
      final tableCount = reader.uint255();
      _checkTableCount(tableCount);
      final faceFlavor = reader.u32();
      data.check(reader.position, tableCount);
      final faceTables = <_WebTable>[];
      for (var j = 0; j < tableCount; j++) {
        final index = reader.uint255();
        if (index >= tables.length) {
          _badWebFont('collection index out of range');
        }
        faceTables.add(tables[index]);
      }
      directorySize = _boundedSize(directorySize + 12 + 16 * tableCount);
      faces.add(_WebFace(faceFlavor, faceTables));
    }
    _boundedSize(directorySize + originalSize);
  } else {
    faces.add(_WebFace(flavor, tables));
    _boundedSize(12 + count * 16 + originalSize);
  }
  final compressedLength = data.u32(20);
  final compressed = data.sub(reader.position, compressedLength);
  _checkTail(data, reader.position + compressedLength, 28);
  Uint8List unpacked;
  try {
    unpacked = brotliDecode(_view(compressed), maxOutputSize: streamSize);
  } catch (_) {
    _badWebFont('invalid Brotli stream');
  }
  if (unpacked.length != streamSize) {
    _badWebFont('inconsistent WOFF2 stream length');
  }
  final stream = _fontBytes(unpacked);
  var offset = 0;
  for (final table in tables) {
    table.encoded = stream.sub(offset, table.streamLength);
    if (!table.transformed) table.decoded = table.encoded;
    offset += table.streamLength;
  }
  final indices = {for (var i = 0; i < tables.length; i++) tables[i]: i};
  var decodedSize = collectionVersion == null
      ? 0
      : 12 + faces.length * 4 + (collectionVersion == 0x20000 ? 12 : 0);
  for (final face in faces) {
    decodedSize = _boundedSize(decodedSize + 12 + face.tables.length * 16);
  }
  for (final table in tables) {
    if (table.tag != tagOf('glyf') || !table.transformed) {
      decodedSize = _boundedSize(decodedSize + _align4(table.originalLength));
    }
  }
  final glyphPairs = <_WebTable, _WebTable>{};
  final locaPairs = <_WebTable, _WebTable>{};
  final used = <_WebTable>{};
  for (final face in faces) {
    used.addAll(face.tables);
    final glyf = face.byTag[tagOf('glyf')];
    final loca = face.byTag[tagOf('loca')];
    if ((glyf == null) != (loca == null)) {
      _badWebFont('missing glyf or loca pair');
    }
    if (glyf != null && loca != null) {
      if (glyf.transformed != loca.transformed ||
          (collectionVersion != null
              ? indices[loca] != indices[glyf]! + 1
              : indices[loca]! <= indices[glyf]!) ||
          (glyphPairs.containsKey(glyf) && glyphPairs[glyf] != loca) ||
          (locaPairs.containsKey(loca) && locaPairs[loca] != glyf)) {
        _badWebFont('mismatched glyf and loca pair');
      }
      glyphPairs[glyf] = loca;
      locaPairs[loca] = glyf;
      if (glyf.transformed) {
        final head = _decoded(_need(face, 'head'));
        final maxp = _decoded(_need(face, 'maxp'));
        final shape = (head.i16(50), maxp.u16(4));
        if (glyf.glyphShape != null && glyf.glyphShape != shape) {
          _badWebFont('inconsistent shared glyph metrics');
        }
        if (glyf.decoded == null) {
          final result = _reconstructGlyf(
            glyf.encoded,
            head,
            maxp,
            loca.originalLength,
            (_decodedLimit - decodedSize) ~/ 4 * 4,
          );
          decodedSize = _boundedSize(decodedSize + _align4(result.glyf.length));
          glyf.decoded = _fontBytes(result.glyf);
          loca.decoded = _fontBytes(result.loca);
          glyf.glyphShape = shape;
        }
      }
    }
    final hmtx = face.byTag[tagOf('hmtx')];
    if (hmtx != null && hmtx.transformed) {
      final result = _fontBytes(
        _reconstructHmtx(
          hmtx.encoded,
          _decoded(_need(face, 'head')),
          _decoded(_need(face, 'maxp')),
          _decoded(_need(face, 'hhea')),
          _decoded(_need(face, 'glyf')),
          _decoded(_need(face, 'loca')),
          hmtx.originalLength,
        ),
      );
      final previous = hmtx.decoded;
      if (previous != null) {
        if (previous.length != result.length) {
          _badWebFont('inconsistent shared hmtx');
        }
        for (var i = 0; i < result.length; i++) {
          if (previous.u8(i) != result.u8(i)) {
            _badWebFont('inconsistent shared hmtx');
          }
        }
      } else {
        hmtx.decoded = result;
      }
    }
  }
  if (used.length != tables.length) _badWebFont('unused collection table');
  return _assemble(faces, tables, collectionVersion: collectionVersion);
}

int _tableChecksum(_WebTable table) {
  final bytes = _decoded(table);
  var sum = 0;
  for (var i = 0; i < bytes.length; i += 4) {
    if (table.tag == tagOf('head') && i == 8) continue;
    var word = 0;
    for (var j = 0; j < 4; j++) {
      word = word * 256 + (i + j < bytes.length ? bytes.u8(i + j) : 0);
    }
    sum = (sum + word) % 4294967296;
  }
  return sum;
}

Uint8List _assemble(
  List<_WebFace> faces,
  List<_WebTable> tables, {
  int? collectionVersion,
}) {
  var size = collectionVersion == null
      ? 0
      : 12 + faces.length * 4 + (collectionVersion == 0x20000 ? 12 : 0);
  final faceOffsets = <int>[];
  for (final face in faces) {
    faceOffsets.add(size);
    size = _boundedSize(size + 12 + face.tables.length * 16);
  }
  for (final table in tables) {
    table.offset = size;
    size = _boundedSize(size + _align4(_decoded(table).length));
    table.checksum = _tableChecksum(table);
  }
  final out = Uint8List(size);
  final writer = ByteData.sublistView(out);
  if (collectionVersion != null) {
    writer.setUint32(0, tagOf('ttcf'));
    writer.setUint32(4, collectionVersion);
    writer.setUint32(8, faces.length);
    for (var i = 0; i < faces.length; i++) {
      writer.setUint32(12 + i * 4, faceOffsets[i]);
    }
  }
  for (var i = 0; i < faces.length; i++) {
    final face = faces[i];
    final offset = faceOffsets[i];
    final sorted = [...face.tables]..sort((a, b) => a.tag.compareTo(b.tag));
    var power = 1, selector = 0;
    while (power * 2 <= sorted.length) {
      power *= 2;
      selector++;
    }
    writer.setUint32(offset, face.flavor);
    writer.setUint16(offset + 4, sorted.length);
    writer.setUint16(offset + 6, power * 16);
    writer.setUint16(offset + 8, selector);
    writer.setUint16(offset + 10, sorted.length * 16 - power * 16);
    for (var j = 0; j < sorted.length; j++) {
      final table = sorted[j];
      final record = offset + 12 + j * 16;
      writer.setUint32(record, table.tag);
      writer.setUint32(record + 4, table.checksum);
      writer.setUint32(record + 8, table.offset);
      writer.setUint32(record + 12, _decoded(table).length);
    }
  }
  for (final table in tables) {
    final bytes = _view(_decoded(table));
    out.setRange(table.offset, table.offset + bytes.length, bytes);
  }
  return out;
}

const int _glyphSizeLimit = 256 * 1024 * 1024;

// WOFF 2.0, sections 5.1 through 5.3.
({Uint8List glyf, Uint8List loca}) _reconstructGlyf(
  FontBytes transformed,
  FontBytes head,
  FontBytes maxp,
  int locaLength,
  int glyphLimit,
) {
  transformed.check(0, 36);
  final options = transformed.u16(2);
  final glyphCount = transformed.u16(4);
  final indexFormat = transformed.u16(6);
  if (transformed.u16(0) != 0 || options & 0xfffe != 0) {
    throw const FontFormatException('invalid transformed glyf header');
  }
  if (glyphCount != maxp.u16(4) ||
      indexFormat > 1 ||
      indexFormat != head.i16(50) ||
      locaLength != (glyphCount + 1) * (indexFormat == 0 ? 2 : 4)) {
    throw const FontFormatException('inconsistent transformed glyf metrics');
  }

  var offset = 36;
  final streams = <_GlyphReader>[];
  for (var i = 0; i < 7; i++) {
    final size = transformed.u32(8 + i * 4);
    streams.add(_GlyphReader(transformed.sub(offset, size)));
    offset += size;
  }
  final overlapSize = options & 1 == 0 ? 0 : (glyphCount + 7) ~/ 8;
  final overlap = transformed.sub(offset, overlapSize);
  if (offset + overlapSize != transformed.length) {
    throw const FontFormatException('incorrect transformed glyf size');
  }
  final contours = streams[0];
  final points = streams[1];
  final flags = streams[2];
  final glyphs = streams[3];
  final composites = streams[4];
  final boxes = streams[5];
  final instructions = streams[6];
  if (contours.remaining != glyphCount * 2) {
    throw const FontFormatException('incorrect contour stream size');
  }
  final boxBitmap = boxes.take(((glyphCount + 31) ~/ 32) * 4);
  final glyf = _GlyphWriter(limit: glyphLimit);
  final loca = _GlyphWriter();
  for (var glyph = 0; glyph < glyphCount; glyph++) {
    _writeGlyphOffset(loca, glyf.length, indexFormat);
    final contourCount = contours.i16();
    final explicitBox = boxBitmap.u8(glyph ~/ 8) & (0x80 >> (glyph % 8)) != 0;
    if (contourCount == 0) {
      if (explicitBox) {
        throw const FontFormatException('empty glyph has an explicit box');
      }
      continue;
    }
    if (contourCount < -1) {
      throw const FontFormatException('invalid transformed contour count');
    }
    final box = explicitBox
        ? [for (var i = 0; i < 4; i++) boxes.i16()]
        : <int>[];
    if (contourCount == -1) {
      if (!explicitBox) {
        throw const FontFormatException('composite glyph has no box');
      }
      _writeGlyphHeader(glyf, contourCount, box);
      var haveInstructions = false;
      var more = true;
      while (more) {
        final componentFlags = composites.u16();
        final component = composites.u16();
        if (component >= glyphCount) {
          throw const FontFormatException('component glyph out of range');
        }
        final scale = componentFlags & 0x00c8;
        if (scale != 0 && scale != 8 && scale != 0x40 && scale != 0x80) {
          throw const FontFormatException('conflicting component transforms');
        }
        var size = componentFlags & 1 != 0 ? 4 : 2;
        if (scale == 8) size += 2;
        if (scale == 0x40) size += 4;
        if (scale == 0x80) size += 8;
        glyf
          ..u16(componentFlags)
          ..u16(component)
          ..copy(composites.take(size));
        more = componentFlags & 0x20 != 0;
        haveInstructions |= componentFlags & 0x100 != 0;
      }
      if (haveInstructions) {
        final count = glyphs.uint255();
        glyf
          ..u16(count)
          ..copy(instructions.take(count));
      }
    } else {
      if (contourCount > points.remaining) {
        throw const FontFormatException('contour count exceeds point stream');
      }
      final ends = Uint16List(contourCount);
      var pointCount = 0;
      for (var i = 0; i < contourCount; i++) {
        final count = points.uint255();
        pointCount += count;
        if (count == 0 || pointCount > 65536) {
          throw const FontFormatException('invalid contour point count');
        }
        ends[i] = pointCount - 1;
      }
      if (pointCount > flags.remaining || pointCount > glyphs.remaining) {
        throw const FontFormatException('point count exceeds glyph streams');
      }
      final pointFlags = Uint8List(pointCount);
      final dxs = Int32List(pointCount);
      final dys = Int32List(pointCount);
      var x = 0, y = 0;
      var xMin = 0, yMin = 0, xMax = 0, yMax = 0;
      for (var i = 0; i < pointCount; i++) {
        final flag = flags.u8();
        final (dx, dy) = _decodeTriplet(glyphs, flag & 0x7f);
        if (dx < -32768 || dx > 32767 || dy < -32768 || dy > 32767) {
          throw const FontFormatException('glyph delta exceeds signed word');
        }
        dxs[i] = dx;
        dys[i] = dy;
        pointFlags[i] =
            (flag & 0x80 == 0 ? 1 : 0) |
            _deltaFlags(dx, 2, 0x10) |
            _deltaFlags(dy, 4, 0x20);
        x += dx;
        y += dy;
        if (i == 0 || x < xMin) xMin = x;
        if (i == 0 || y < yMin) yMin = y;
        if (i == 0 || x > xMax) xMax = x;
        if (i == 0 || y > yMax) yMax = y;
      }
      if (!explicitBox) box.addAll([xMin, yMin, xMax, yMax]);
      if (overlapSize != 0 &&
          overlap.u8(glyph ~/ 8) & (0x80 >> (glyph % 8)) != 0) {
        pointFlags[0] |= 0x40;
      }
      _writeGlyphHeader(glyf, contourCount, box);
      for (final end in ends) {
        glyf.u16(end);
      }
      final instructionCount = glyphs.uint255();
      glyf
        ..u16(instructionCount)
        ..copy(instructions.take(instructionCount));
      for (var i = 0; i < pointCount;) {
        final flag = pointFlags[i];
        var run = 1;
        while (run < 256 &&
            i + run < pointCount &&
            pointFlags[i + run] == flag) {
          run++;
        }
        if (run > 1) {
          glyf
            ..u8(flag | 8)
            ..u8(run - 1);
        } else {
          glyf.u8(flag);
        }
        i += run;
      }
      for (final delta in dxs) {
        _writeGlyphDelta(glyf, delta);
      }
      for (final delta in dys) {
        _writeGlyphDelta(glyf, delta);
      }
    }
    if (indexFormat == 0 && glyf.length.isOdd) glyf.u8(0);
  }
  _writeGlyphOffset(loca, glyf.length, indexFormat);
  for (final stream in streams) {
    if (stream.remaining != 0) {
      throw const FontFormatException('unused transformed glyph stream data');
    }
  }
  return (glyf: glyf.finish(), loca: loca.finish());
}

// WOFF 2.0, section 5.4.
Uint8List _reconstructHmtx(
  FontBytes transformed,
  FontBytes head,
  FontBytes maxp,
  FontBytes hhea,
  FontBytes glyf,
  FontBytes loca,
  int originalLength,
) {
  final glyphCount = maxp.u16(4);
  final metricCount = hhea.u16(34);
  final format = head.i16(50);
  if (metricCount == 0 ||
      metricCount > glyphCount ||
      format < 0 ||
      format > 1) {
    throw const FontFormatException('invalid transformed hmtx metrics');
  }
  final expected = metricCount * 4 + (glyphCount - metricCount) * 2;
  if (expected != originalLength) {
    throw const FontFormatException('incorrect original hmtx size');
  }
  loca.check(0, (glyphCount + 1) * (format == 0 ? 2 : 4));
  final source = _GlyphReader(transformed);
  final flags = source.u8();
  if (flags == 0 || flags & 0xfc != 0) {
    throw const FontFormatException('invalid transformed hmtx flags');
  }
  final storedBearings =
      (flags & 1 == 0 ? metricCount : 0) +
      (flags & 2 == 0 ? glyphCount - metricCount : 0);
  if (source.remaining != (metricCount + storedBearings) * 2) {
    throw const FontFormatException('incorrect transformed hmtx size');
  }
  final advances = source.take(metricCount * 2);
  final bearings = Int16List(glyphCount);
  for (var glyph = 0; glyph < glyphCount; glyph++) {
    final omitted = flags & (glyph < metricCount ? 1 : 2) != 0;
    if (omitted) {
      final start = format == 0 ? loca.u16(glyph * 2) * 2 : loca.u32(glyph * 4);
      final end = format == 0
          ? loca.u16((glyph + 1) * 2) * 2
          : loca.u32((glyph + 1) * 4);
      if (end < start || end > glyf.length) {
        throw const FontFormatException('invalid glyph offsets for hmtx');
      }
      if (start != end) {
        final data = glyf.sub(start, end - start);
        data.check(0, 10);
        bearings[glyph] = data.i16(0) == 0 ? 0 : data.i16(2);
      }
    } else {
      bearings[glyph] = source.i16();
    }
  }
  final out = _GlyphWriter();
  for (var glyph = 0; glyph < glyphCount; glyph++) {
    if (glyph < metricCount) out.u16(advances.u16(glyph * 2));
    out.u16(bearings[glyph]);
  }
  return out.finish();
}

int _deltaFlags(int delta, int shortFlag, int sameFlag) {
  if (delta == 0) return sameFlag;
  if (delta.abs() > 255) return 0;
  return shortFlag | (delta > 0 ? sameFlag : 0);
}

void _writeGlyphDelta(_GlyphWriter out, int delta) {
  if (delta == 0) return;
  if (delta.abs() <= 255) {
    out.u8(delta.abs());
  } else {
    out.u16(delta);
  }
}

void _writeGlyphOffset(_GlyphWriter out, int offset, int format) {
  if (format == 0) {
    if (offset > 131070 || offset.isOdd) {
      throw const FontFormatException('glyph offsets exceed short loca');
    }
    out.u16(offset ~/ 2);
  } else {
    out.u32(offset);
  }
}

void _writeGlyphHeader(_GlyphWriter out, int count, List<int> box) {
  out.u16(count);
  for (final coordinate in box) {
    if (coordinate < -32768 || coordinate > 32767) {
      throw const FontFormatException('glyph box exceeds signed word');
    }
    out.u16(coordinate);
  }
}

(int, int) _decodeTriplet(_GlyphReader source, int flag) {
  int sign(int bit, int value) => flag & bit != 0 ? value : -value;
  if (flag < 10) return (0, sign(1, (flag & 14) * 128 + source.u8()));
  if (flag < 20) return (sign(1, ((flag - 10) & 14) * 128 + source.u8()), 0);
  if (flag < 84) {
    final group = flag - 20;
    final byte = source.u8();
    return (
      sign(1, 1 + (group & 0x30) + (byte >> 4)),
      sign(2, 1 + (group & 0x0c) * 4 + (byte & 15)),
    );
  }
  if (flag < 120) {
    final group = flag - 84;
    return (
      sign(1, 1 + (group ~/ 12) * 256 + source.u8()),
      sign(2, 1 + ((group % 12) ~/ 4) * 256 + source.u8()),
    );
  }
  if (flag < 124) {
    final a = source.u8(), b = source.u8(), c = source.u8();
    return (sign(1, a * 16 + (b >> 4)), sign(2, (b & 15) * 256 + c));
  }
  return (sign(1, source.u16()), sign(2, source.u16()));
}

final class _GlyphReader {
  _GlyphReader(this.data);

  final FontBytes data;
  int offset = 0;

  int get remaining => data.length - offset;

  int u8() => data.u8(offset++);

  int u16() {
    final value = data.u16(offset);
    offset += 2;
    return value;
  }

  int i16() {
    final value = data.i16(offset);
    offset += 2;
    return value;
  }

  int uint255() {
    final code = u8();
    return switch (code) {
      253 => u16(),
      254 => 506 + u8(),
      255 => 253 + u8(),
      _ => code,
    };
  }

  FontBytes take(int length) {
    final result = data.sub(offset, length);
    offset += length;
    return result;
  }
}

final class _GlyphWriter {
  _GlyphWriter({this.limit = _glyphSizeLimit});

  final int limit;
  Uint8List _bytes = Uint8List(1024);
  int length = 0;

  void _reserve(int count) {
    final size = length + count;
    if (count < 0 || size > limit) {
      throw const FontFormatException('decoded glyph data exceeds size limit');
    }
    if (size <= _bytes.length) return;
    var capacity = _bytes.length;
    while (capacity < size) {
      capacity *= 2;
    }
    if (capacity > limit) capacity = limit;
    final bytes = Uint8List(capacity);
    bytes.setRange(0, length, _bytes);
    _bytes = bytes;
  }

  void u8(int value) {
    _reserve(1);
    _bytes[length++] = value;
  }

  void u16(int value) {
    _reserve(2);
    _bytes[length++] = (value >> 8) & 0xff;
    _bytes[length++] = value & 0xff;
  }

  void u32(int value) {
    _reserve(4);
    _bytes[length++] = (value ~/ 16777216) & 0xff;
    _bytes[length++] = (value >> 16) & 0xff;
    _bytes[length++] = (value >> 8) & 0xff;
    _bytes[length++] = value & 0xff;
  }

  void copy(FontBytes source) {
    _reserve(source.length);
    for (var i = 0; i < source.length; i++) {
      _bytes[length++] = source.u8(i);
    }
  }

  Uint8List finish() => Uint8List.sublistView(_bytes, 0, length);
}

// WOFF 1.0, Font Data Tables, RFC 1951 sections 3.2.2 through 3.2.7.
void _validateDeflate(FontBytes data, int expectedSize) {
  _boundedSize(expectedSize);
  final source = _DeflateBits(data);
  var written = 0;
  var last = false;
  do {
    last = source.read(1) != 0;
    final kind = source.read(2);
    if (kind == 0) {
      source.align();
      final count = source.read(16);
      if (source.read(16) != (count ^ 65535)) {
        _badWebFont('invalid stored deflate length');
      }
      written += count;
      if (written > expectedSize) _badWebFont('deflate output exceeds length');
      source.skip(count);
      continue;
    }
    if (kind == 3) _badWebFont('reserved deflate block type');
    final trees = kind == 1
        ? (_fixedDeflateLiterals, _fixedDeflateDistances)
        : _deflateTrees(source);
    while (true) {
      final code = trees.$1.decode(source);
      if (code == 256) break;
      if (code < 256) {
        written++;
      } else {
        if (code > 285) _badWebFont('reserved deflate length code');
        final extra = code < 265 || code == 285 ? 0 : (code - 261) ~/ 4;
        final length = code < 265
            ? code - 254
            : code == 285
            ? 258
            : (1 << (extra + 2)) +
                  3 +
                  ((code - 265) % 4) * (1 << extra) +
                  source.read(extra);
        final distanceCode = trees.$2.decode(source);
        if (distanceCode > 29) _badWebFont('reserved deflate distance code');
        final distanceExtra = distanceCode < 4 ? 0 : distanceCode ~/ 2 - 1;
        final distance = distanceCode < 4
            ? distanceCode + 1
            : (1 << (distanceExtra + 1)) +
                  1 +
                  (distanceCode & 1) * (1 << distanceExtra) +
                  source.read(distanceExtra);
        if (distance > written) _badWebFont('invalid deflate back reference');
        written += length;
      }
      if (written > expectedSize) _badWebFont('deflate output exceeds length');
    }
  } while (!last);
  if (written != expectedSize || source.offset != data.length) {
    _badWebFont('inconsistent deflate length');
  }
}

final _fixedDeflateLiterals = _DeflateTree([
  for (var i = 0; i < 288; i++)
    i < 144
        ? 8
        : i < 256
        ? 9
        : i < 280
        ? 7
        : 8,
]);
final _fixedDeflateDistances = _DeflateTree(List<int>.filled(32, 5));

(_DeflateTree, _DeflateTree) _deflateTrees(_DeflateBits source) {
  final literalCount = source.read(5) + 257;
  final distanceCount = source.read(5) + 1;
  final codeCount = source.read(4) + 4;
  if (literalCount > 286) _badWebFont('invalid deflate literal count');
  const order = [
    16,
    17,
    18,
    0,
    8,
    7,
    9,
    6,
    10,
    5,
    11,
    4,
    12,
    3,
    13,
    2,
    14,
    1,
    15,
  ];
  final codeLengths = Uint8List(19);
  for (var i = 0; i < codeCount; i++) {
    codeLengths[order[i]] = source.read(3);
  }
  final codes = _DeflateTree(codeLengths, requireComplete: true);
  final lengths = Uint8List(literalCount + distanceCount);
  var offset = 0;
  while (offset < lengths.length) {
    final code = codes.decode(source);
    if (code < 16) {
      lengths[offset++] = code;
      continue;
    }
    if (code == 16 && offset == 0) {
      _badWebFont('deflate repeat has no preceding length');
    }
    final count = code == 16
        ? source.read(2) + 3
        : code == 17
        ? source.read(3) + 3
        : source.read(7) + 11;
    if (count > lengths.length - offset) {
      _badWebFont('deflate repeat exceeds code lengths');
    }
    lengths.fillRange(
      offset,
      offset + count,
      code == 16 ? lengths[offset - 1] : 0,
    );
    offset += count;
  }
  if (lengths[256] == 0) _badWebFont('deflate tree has no end code');
  return (
    _DeflateTree(Uint8List.sublistView(lengths, 0, literalCount)),
    _DeflateTree(
      Uint8List.sublistView(lengths, literalCount),
      allowEmpty: true,
    ),
  );
}

final class _DeflateBits {
  _DeflateBits(this.data);
  final FontBytes data;
  int offset = 0;
  int _buffer = 0;
  int _count = 0;

  int read(int count) {
    while (_count < count) {
      _buffer |= data.u8(offset++) << _count;
      _count += 8;
    }
    final value = _buffer & ((1 << count) - 1);
    _buffer >>= count;
    _count -= count;
    return value;
  }

  void align() {
    _buffer = 0;
    _count = 0;
  }

  void skip(int count) {
    data.check(offset, count);
    offset += count;
  }
}

final class _DeflateTree {
  _DeflateTree(
    List<int> lengths, {
    bool allowEmpty = false,
    bool requireComplete = false,
  }) : _symbols = Uint16List(lengths.length) {
    for (final length in lengths) {
      if (length > 0) {
        _counts[length]++;
        if (length > _maxLength) _maxLength = length;
      }
    }
    if (_maxLength == 0) {
      if (!allowEmpty) _badWebFont('empty deflate tree');
      return;
    }
    var available = 1, code = 0, start = 0;
    for (var length = 1; length <= _maxLength; length++) {
      available = available * 2 - _counts[length];
      if (available < 0) _badWebFont('oversubscribed deflate tree');
      code = (code + _counts[length - 1]) * 2;
      _first[length] = code;
      _starts[length] = start;
      start += _counts[length];
    }
    if (available != 0 && (requireComplete || _maxLength != 1)) {
      _badWebFont('incomplete deflate tree');
    }
    final next = Uint16List.fromList(_starts);
    for (var symbol = 0; symbol < lengths.length; symbol++) {
      final length = lengths[symbol];
      if (length != 0) _symbols[next[length]++] = symbol;
    }
  }

  final _counts = Uint16List(16);
  final _first = Uint16List(16);
  final _starts = Uint16List(16);
  final Uint16List _symbols;
  int _maxLength = 0;

  int decode(_DeflateBits source) {
    var code = 0;
    for (var length = 1; length <= _maxLength; length++) {
      code = code * 2 + source.read(1);
      final index = code - _first[length];
      if (index >= 0 && index < _counts[length]) {
        return _symbols[_starts[length] + index];
      }
    }
    _badWebFont('invalid deflate code');
  }
}
