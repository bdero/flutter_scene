// Brotli decoder, written from RFC 7932.
//
// Implements prefix codes (Section 3), distances (4), insert and copy lengths
// (5), block switches (6), context modeling (7), the static dictionary and
// its word transforms (8, Appendices A and B), the stream and meta-block
// formats (9) and the decoding algorithm (10).
//
// The bit accumulator and every packed value stay below 2^32, so the decoder
// behaves the same where integers are doubles with 32 bit bitwise operators.
import 'dart:convert';
import 'dart:typed_data';

import 'brotli_dictionary.g.dart';

/// Output cap when the caller gives none.
const _defaultOutputLimit = 1 << 30;

/// Bits that index the first level of a prefix code table.
const _rootBits = 8;
const _rootSize = 1 << _rootBits;

/// Marks a first level entry that points at a second level table.
const _linkFlag = 0x80;

const _literalAlphabet = 256;
const _commandAlphabet = 704;
const _blockCountAlphabet = 26;
const _codeLengthAlphabet = 18;
const _largestAlphabet = _commandAlphabet;

/// Block count of a category with one block type, never used up since a
/// meta-block holds at most this many bytes.
const _unbrokenBlock = 1 << 24;

const _literals = 0;
const _commands = 1;
const _distances = 2;

/// Decodes the Brotli stream [input].
///
/// Throws a [FormatException] for a malformed or truncated stream, and as
/// soon as the output would pass [maxOutputSize], or 1 GiB when that is
/// null. Bytes after the end of the stream are malformed.
Uint8List brotliDecode(Uint8List input, {int? maxOutputSize}) {
  if (maxOutputSize != null && maxOutputSize < 0) {
    throw ArgumentError.value(maxOutputSize, 'maxOutputSize');
  }
  return _Decoder(input, maxOutputSize ?? _defaultOutputLimit).decode();
}

Never _bad(String message) => throw FormatException('Brotli, $message');

final Uint8List _dictionary = base64.decode(brotliDictionaryBase64);

/// DOFFSET of Section 8.
final Int32List _dictionaryOffsets = () {
  final offsets = Int32List(25);
  var offset = 0;
  for (var length = 4; length <= 24; length++) {
    offsets[length] = offset;
    offset += length << brotliDictionaryBits[length];
  }
  return offsets;
}();

final Uint8List _transformBytes = base64.decode(brotliTransformsBase64);

const _transformCount = 121;
const _fermentFirst = 1;
const _fermentAll = 2;
const _omitFirst1 = 3;
const _omitLast1 = 12;

/// Prefix start, prefix length, elementary transform, suffix start and
/// suffix length of each transform, into [_transformBytes].
final Uint16List _transforms = () {
  final bytes = _transformBytes;
  final fields = Uint16List(_transformCount * 5);
  var at = 0;
  for (var i = 0; i < _transformCount; i++) {
    final prefix = at;
    while (bytes[at] != 0) {
      at++;
    }
    fields[i * 5] = prefix;
    fields[i * 5 + 1] = at - prefix;
    fields[i * 5 + 2] = bytes[at + 1];
    at += 2;
    final suffix = at;
    while (bytes[at] != 0) {
      at++;
    }
    fields[i * 5 + 3] = suffix;
    fields[i * 5 + 4] = at - suffix;
    at++;
  }
  return fields;
}();

/// Per context mode, a table for the last byte then one for the byte before
/// it, whose entries OR into the literal context ID of Section 7.1.
final Uint8List _contextLookup = () {
  final lut0 = base64.decode(brotliContextLut0Base64);
  final lut1 = base64.decode(brotliContextLut1Base64);
  final lut2 = base64.decode(brotliContextLut2Base64);
  final lookup = Uint8List(4 * 512);
  for (var i = 0; i < 256; i++) {
    lookup[i] = i & 0x3f;
    lookup[512 + i] = i >> 2;
    lookup[1024 + i] = lut0[i];
    lookup[1024 + 256 + i] = lut1[i];
    lookup[1536 + i] = lut2[i] << 3;
    lookup[1536 + 256 + i] = lut2[i];
  }
  return lookup;
}();

const _insertExtraBits = [
  0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, //
  4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
];
const _copyExtraBits = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, //
  3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
];
const _blockCountExtraBits = [
  2, 2, 2, 2, 3, 3, 3, 3, 4, 4, 4, 4, 5, //
  5, 5, 5, 6, 6, 7, 8, 9, 10, 11, 12, 13, 24,
];

/// The first insert and copy length codes of each 64 symbol cell of the
/// table in Section 5.
const _cellInsertCode = [0, 0, 0, 0, 8, 8, 0, 16, 8, 16, 16];
const _cellCopyCode = [0, 8, 0, 8, 0, 8, 16, 0, 16, 8, 16];

/// The smallest value of each code, shifted left 8, over its extra bits.
Int32List _withBases(List<int> extraBits, int first) {
  final packed = Int32List(extraBits.length);
  var base = first;
  for (var code = 0; code < extraBits.length; code++) {
    packed[code] = base << 8 | extraBits[code];
    base += 1 << extraBits[code];
  }
  return packed;
}

/// Insert length base and extra bits of each insert-and-copy symbol.
final Int32List _commandInsert = () {
  final codes = _withBases(_insertExtraBits, 0);
  final table = Int32List(_commandAlphabet);
  for (var symbol = 0; symbol < _commandAlphabet; symbol++) {
    table[symbol] = codes[_cellInsertCode[symbol >> 6] + (symbol >> 3 & 7)];
  }
  return table;
}();

/// Copy length base and extra bits of each insert-and-copy symbol.
final Int32List _commandCopy = () {
  final codes = _withBases(_copyExtraBits, 2);
  final table = Int32List(_commandAlphabet);
  for (var symbol = 0; symbol < _commandAlphabet; symbol++) {
    table[symbol] = codes[_cellCopyCode[symbol >> 6] + (symbol & 7)];
  }
  return table;
}();

final Int32List _blockCounts = _withBases(_blockCountExtraBits, 1);

/// Order in which a complex prefix code stores its code length code lengths.
const _codeLengthOrder = [
  1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15, //
];

/// Which of the last distances each special distance symbol starts from,
/// and what it adds.
const _specialDistanceBack = [0, 1, 2, 3, 0, 0, 0, 0, 0, 0, 1, 1, 1, 1, 1, 1];
const _specialDistanceDelta = [
  0, 0, 0, 0, -1, 1, -2, 2, -3, 3, -1, 1, -2, 2, -3, 3, //
];

final Uint8List _reversed = () {
  final table = Uint8List(256);
  for (var i = 0; i < 256; i++) {
    var value = 0;
    for (var bit = 0; bit < 8; bit++) {
      value |= (i >> bit & 1) << (7 - bit);
    }
    table[i] = value;
  }
  return table;
}();

final class _Decoder {
  _Decoder(this._input, this._limit);

  final Uint8List _input;
  final int _limit;

  /// Next input byte to load.
  int _inputAt = 0;

  /// Loaded bits not yet consumed, the next one lowest.
  int _accumulator = 0;
  int _bitCount = 0;

  Uint8List _output = Uint8List(0);
  int _length = 0;

  /// Past distances, [_ringNext] the slot the next one overwrites.
  final Int32List _ring = Int32List(4)
    ..[0] = 16
    ..[1] = 15
    ..[2] = 11
    ..[3] = 4;
  int _ringNext = 0;

  /// Prefix code tables of the current meta-block. The first [_rootSize]
  /// entries hold the code length code while a complex code is read.
  ///
  /// A first level entry is indexed by the next [_rootBits] bits. A leaf
  /// holds its symbol shifted left 8 over its code length. A link has
  /// [_linkFlag] set over the index width of a second level table, whose
  /// offset from the code's first entry is in the bits above.
  Int32List _tables = Int32List(4096);
  int _tablesUsed = _rootSize;

  final Uint8List _codeLengths = Uint8List(_largestAlphabet);
  final Uint16List _sorted = Uint16List(_largestAlphabet);
  final Int32List _lengthCounts = Int32List(16);
  final Int32List _lengthStarts = Int32List(16);
  final Uint8List _linkBits = Uint8List(_rootSize);
  final Int32List _linkOffsets = Int32List(_rootSize);
  final Int32List _simpleSymbols = Int32List(4);
  final Uint8List _moveToFront = Uint8List(256);

  // Block state per category, literals, insert-and-copy lengths, distances.
  final Int32List _blockTypeCount = Int32List(3);
  final Int32List _blockType = Int32List(3);
  final Int32List _previousBlockType = Int32List(3);
  final Int32List _blockLength = Int32List(3);
  final Int32List _blockTypeCode = Int32List(3);
  final Int32List _blockCountCode = Int32List(3);

  final Uint8List _contextModes = Uint8List(256);
  Uint8List _literalMap = Uint8List(64);
  final Uint8List _distanceMap = Uint8List(4 * 256);
  final Int32List _literalCodes = Int32List(256);
  final Int32List _commandCodes = Int32List(256);
  final Int32List _distanceCodes = Int32List(256);

  Uint8List decode() {
    final window = (1 << _readWindowBits()) - 16;
    var last = false;
    while (!last) {
      last = _readBits(1) == 1;
      if (last && _readBits(1) == 1) break;
      final extraNibbles = _readBits(2);
      if (extraNibbles == 3) {
        _skipMetadata();
        continue;
      }
      var length = _readBits(16);
      if (extraNibbles > 0) {
        final high = _readBits(extraNibbles * 4);
        if (high >> (extraNibbles * 4 - 4) == 0) _bad('padded length');
        length |= high << 16;
      }
      length++;
      if (length > _limit - _length) _bad('output too large');
      if (!last && _readBits(1) == 1) {
        _copyUncompressed(length);
        continue;
      }
      _decodeCompressed(length, window);
    }
    _alignToByte();
    if (_bitCount != 0 || _inputAt != _input.length) {
      _bad('data after the stream');
    }
    if (_length == _output.length) return _output;
    return _output.sublist(0, _length);
  }

  // Bit reader.

  /// Loads whole bytes while they fit below bit 32.
  void _fill() {
    final input = _input;
    while (_bitCount <= 24 && _inputAt < input.length) {
      _accumulator |= input[_inputAt++] << _bitCount;
      _bitCount += 8;
    }
  }

  /// The next [count] bits, at most 24, as an unsigned integer.
  @pragma('vm:prefer-inline')
  @pragma('dart2js:prefer-inline')
  int _readBits(int count) {
    if (_bitCount < count) {
      _fill();
      if (_bitCount < count) _bad('truncated');
    }
    final value = _accumulator & ((1 << count) - 1);
    _accumulator >>>= count;
    _bitCount -= count;
    return value;
  }

  /// Decodes one symbol of the prefix code whose table starts at [code].
  @pragma('vm:prefer-inline')
  @pragma('dart2js:prefer-inline')
  int _readSymbol(int code) {
    if (_bitCount < 15) _fill();
    final tables = _tables;
    final bits = _accumulator;
    var entry = tables[code + (bits & (_rootSize - 1))];
    if (entry & _linkFlag != 0) {
      final index = bits >>> _rootBits & ((1 << (entry & 0x7f)) - 1);
      entry = tables[code + (entry >> 8) + index];
    }
    final length = entry & 0x7f;
    if (length > _bitCount) _bad('truncated');
    _accumulator = bits >>> length;
    _bitCount -= length;
    return entry >> 8;
  }

  /// Drops the rest of the current byte, which must be zero.
  void _alignToByte() {
    if (_readBits(_bitCount & 7) != 0) _bad('nonzero padding');
  }

  /// Hands loaded whole bytes back to the input, after [_alignToByte].
  void _unloadBytes() {
    _inputAt -= _bitCount >> 3;
    _bitCount = 0;
    _accumulator = 0;
  }

  // Stream and meta-block headers, Sections 9.1 and 9.2.

  int _readWindowBits() {
    if (_readBits(1) == 0) return 16;
    final high = _readBits(3);
    if (high != 0) return 17 + high;
    final low = _readBits(3);
    if (low == 0) return 17;
    if (low == 1) _bad('invalid window size');
    return 8 + low;
  }

  void _skipMetadata() {
    if (_readBits(1) != 0) _bad('reserved bit set');
    final sizeBytes = _readBits(2);
    var length = 0;
    if (sizeBytes > 0) {
      final value = _readBits(sizeBytes * 8);
      if (sizeBytes > 1 && value >> (sizeBytes * 8 - 8) == 0) {
        _bad('padded length');
      }
      length = value + 1;
    }
    _alignToByte();
    _unloadBytes();
    if (length > _input.length - _inputAt) _bad('truncated');
    _inputAt += length;
  }

  void _copyUncompressed(int length) {
    _alignToByte();
    _unloadBytes();
    if (length > _input.length - _inputAt) _bad('truncated');
    _reserve(_length + length);
    _output.setRange(_length, _length + length, _input, _inputAt);
    _inputAt += length;
    _length += length;
  }

  /// The 1 to 11 bit count of block types or prefix trees, 1 to 256.
  int _readCount() {
    if (_readBits(1) == 0) return 1;
    final width = _readBits(3);
    return (1 << width) + 1 + _readBits(width);
  }

  int _readBlockCount(int code) {
    final packed = _blockCounts[_readSymbol(code)];
    return (packed >> 8) + _readBits(packed & 0xff);
  }

  /// Grows the output to hold [length] bytes, which is within the limit.
  void _reserve(int length) {
    if (length <= _output.length) return;
    var capacity = _output.length * 2;
    if (capacity < length) capacity = length;
    if (capacity > _limit) capacity = _limit;
    _output = Uint8List(capacity)..setRange(0, _length, _output);
  }

  // Prefix codes, Section 3.

  /// Reads a prefix code over [alphabetSize] symbols and returns where its
  /// table starts.
  int _readPrefixCode(int alphabetSize) {
    final kind = _readBits(2);
    if (kind != 1) return _readComplexCode(alphabetSize, kind);

    final count = _readBits(2) + 1;
    final width = (alphabetSize - 1).bitLength;
    final symbols = _simpleSymbols;
    for (var i = 0; i < count; i++) {
      final symbol = _readBits(width);
      if (symbol >= alphabetSize) _bad('symbol out of range');
      for (var j = 0; j < i; j++) {
        if (symbols[j] == symbol) _bad('repeated symbol');
      }
      symbols[i] = symbol;
    }
    if (count == 1) return _singleSymbolTable(symbols[0]);

    final lengths = _codeLengths..fillRange(0, alphabetSize, 0);
    if (count == 2) {
      lengths[symbols[0]] = 1;
      lengths[symbols[1]] = 1;
    } else if (count == 3) {
      lengths[symbols[0]] = 1;
      lengths[symbols[1]] = 2;
      lengths[symbols[2]] = 2;
    } else if (_readBits(1) == 0) {
      for (var i = 0; i < 4; i++) {
        lengths[symbols[i]] = 2;
      }
    } else {
      lengths[symbols[0]] = 1;
      lengths[symbols[1]] = 2;
      lengths[symbols[2]] = 3;
      lengths[symbols[3]] = 3;
    }
    return _appendTable(alphabetSize);
  }

  int _readComplexCode(int alphabetSize, int skip) {
    final lengths = _codeLengths..fillRange(0, _codeLengthAlphabet, 0);
    var space = 32;
    var used = 0;
    var only = 0;
    for (var i = skip; i < _codeLengthAlphabet && space > 0; i++) {
      // 0 is 00, 1 is 0111, 2 is 011, 3 is 10, 4 is 01 and 5 is 1111, each
      // read from its right end.
      var length = _readBits(2);
      if (length == 1) {
        length = 4;
      } else if (length == 2) {
        length = 3;
      } else if (length == 3) {
        length = _readBits(1) == 0 ? 2 : (_readBits(1) == 0 ? 1 : 5);
      }
      if (length == 0) continue;
      only = _codeLengthOrder[i];
      lengths[only] = length;
      space -= 32 >> length;
      used++;
    }
    if (used == 0) _bad('empty code length code');
    if (used == 1) {
      _tables.fillRange(0, _rootSize, only << 8);
    } else {
      if (space != 0) _bad('code length code not complete');
      _buildTable(_codeLengthAlphabet, 0);
    }

    lengths.fillRange(0, alphabetSize, 0);
    space = 32768;
    var symbol = 0;
    var previousLength = 8;
    var repeatCode = 0;
    var repeat = 0;
    while (symbol < alphabetSize && space > 0) {
      final code = _readSymbol(0);
      if (code < 16) {
        repeatCode = 0;
        lengths[symbol++] = code;
        if (code == 0) continue;
        previousLength = code;
        space -= 32768 >> code;
        continue;
      }
      // 16 repeats the previous length with 2 extra bits, 17 repeats zero
      // with 3. A run of the same code extends the count it started.
      final extraBits = code - 14;
      if (repeatCode != code) {
        repeatCode = code;
        repeat = 0;
      }
      final before = repeat;
      if (repeat > 0) repeat = (repeat - 2) << extraBits;
      repeat += 3 + _readBits(extraBits);
      final added = repeat - before;
      if (added > alphabetSize - symbol) _bad('too many code lengths');
      if (code == 16) {
        lengths.fillRange(symbol, symbol + added, previousLength);
        space -= added * (32768 >> previousLength);
      }
      symbol += added;
    }
    if (space != 0) _bad('prefix code not complete');
    return _appendTable(alphabetSize);
  }

  /// A table that yields [symbol] without reading bits.
  int _singleSymbolTable(int symbol) {
    final start = _tablesUsed;
    _reserveTables(start + _rootSize);
    _tables.fillRange(start, start + _rootSize, symbol << 8);
    _tablesUsed = start + _rootSize;
    return start;
  }

  int _appendTable(int alphabetSize) {
    final start = _tablesUsed;
    _tablesUsed = start + _buildTable(alphabetSize, start);
    return start;
  }

  void _reserveTables(int length) {
    if (length <= _tables.length) return;
    var capacity = _tables.length * 2;
    if (capacity < length) capacity = length;
    _tables = Int32List(capacity)..setRange(0, _tablesUsed, _tables);
  }

  /// Builds the table of the complete canonical code whose lengths are in
  /// [_codeLengths] at [start] and returns its size.
  int _buildTable(int alphabetSize, int start) {
    final lengths = _codeLengths;
    final counts = _lengthCounts..fillRange(0, 16, 0);
    for (var symbol = 0; symbol < alphabetSize; symbol++) {
      counts[lengths[symbol]]++;
    }
    final starts = _lengthStarts;
    var total = 0;
    for (var length = 1; length < 16; length++) {
      starts[length] = total;
      total += counts[length];
    }
    final sorted = _sorted;
    for (var symbol = 0; symbol < alphabetSize; symbol++) {
      final length = lengths[symbol];
      if (length != 0) sorted[starts[length]++] = symbol;
    }

    // Codes longer than the root index share a second level table per root
    // prefix, as wide as the longest of them.
    final linkBits = _linkBits..fillRange(0, _rootSize, 0);
    final linkOffsets = _linkOffsets..fillRange(0, _rootSize, 0);
    var size = _rootSize;
    var code = 0;
    for (var length = 1; length < 16; length++) {
      final count = counts[length];
      if (length > _rootBits) {
        final shift = length - _rootBits;
        for (var i = 0; i < count; i++) {
          final prefix = (code + i) >> shift;
          size +=
              (1 << shift) -
              (linkBits[prefix] == 0 ? 0 : 1 << linkBits[prefix]);
          linkBits[prefix] = shift;
        }
      }
      code = (code + count) << 1;
    }
    _reserveTables(start + size);

    final tables = _tables;
    final reversed = _reversed;
    var next = _rootSize;
    var at = 0;
    code = 0;
    for (var length = 1; length < 16; length++) {
      final count = counts[length];
      for (var i = 0; i < count; i++, code++) {
        final entry = sorted[at++] << 8 | length;
        if (length <= _rootBits) {
          final step = 1 << length;
          var slot = reversed[code] >> (8 - length);
          for (; slot < _rootSize; slot += step) {
            tables[start + slot] = entry;
          }
          continue;
        }
        final shift = length - _rootBits;
        final prefix = code >> shift;
        final width = linkBits[prefix];
        var offset = linkOffsets[prefix];
        if (offset == 0) {
          offset = linkOffsets[prefix] = next;
          next += 1 << width;
          tables[start + reversed[prefix]] = offset << 8 | _linkFlag | width;
        }
        final step = 1 << shift;
        var slot = reversed[code & (step - 1)] >> (8 - shift);
        for (; slot < 1 << width; slot += step) {
          tables[start + offset + slot] = entry;
        }
      }
      code <<= 1;
    }
    return size;
  }

  // Context maps, Section 7.3.

  void _readContextMap(Uint8List map, int size, int treeCount) {
    if (treeCount < 2) {
      map.fillRange(0, size, 0);
      return;
    }
    final runCodes = _readBits(1) == 0 ? 0 : 1 + _readBits(4);
    final tablesUsed = _tablesUsed;
    final code = _readPrefixCode(treeCount + runCodes);
    var i = 0;
    while (i < size) {
      final symbol = _readSymbol(code);
      if (symbol == 0 || symbol > runCodes) {
        map[i++] = symbol == 0 ? 0 : symbol - runCodes;
        continue;
      }
      final run = (1 << symbol) + _readBits(symbol);
      if (run > size - i) _bad('context map overrun');
      map.fillRange(i, i + run, 0);
      i += run;
    }
    _tablesUsed = tablesUsed;
    if (_readBits(1) == 0) return;

    final front = _moveToFront;
    for (var value = 0; value < 256; value++) {
      front[value] = value;
    }
    for (i = 0; i < size; i++) {
      final index = map[i];
      if (index == 0) {
        map[i] = front[0];
        continue;
      }
      final value = front[index];
      map[i] = value;
      front.setRange(1, index + 1, front);
      front[0] = value;
    }
  }

  // Block switches, Section 6.

  void _readBlockTypes(int category) {
    final count = _blockTypeCount[category] = _readCount();
    _blockType[category] = 0;
    _previousBlockType[category] = 1;
    if (count < 2) {
      _blockLength[category] = _unbrokenBlock;
      return;
    }
    _blockTypeCode[category] = _readPrefixCode(count + 2);
    final code = _readPrefixCode(_blockCountAlphabet);
    _blockCountCode[category] = code;
    _blockLength[category] = _readBlockCount(code);
  }

  void _switchBlock(int category) {
    final count = _blockTypeCount[category];
    if (count < 2) {
      _blockLength[category] = _unbrokenBlock;
      return;
    }
    final symbol = _readSymbol(_blockTypeCode[category]);
    final current = _blockType[category];
    var next = symbol - 2;
    if (symbol == 0) {
      next = _previousBlockType[category];
    } else if (symbol == 1) {
      next = current + 1 == count ? 0 : current + 1;
    }
    _previousBlockType[category] = current;
    _blockType[category] = next;
    _blockLength[category] = _readBlockCount(_blockCountCode[category]);
  }

  // Meta-block data, Sections 9.3 and 10.

  void _decodeCompressed(int length, int window) {
    _tablesUsed = _rootSize;
    _readBlockTypes(_literals);
    _readBlockTypes(_commands);
    _readBlockTypes(_distances);
    final postfixBits = _readBits(2);
    final directCodes = _readBits(4) << postfixBits;
    final postfixMask = (1 << postfixBits) - 1;
    final literalTypes = _blockTypeCount[_literals];
    final modes = _contextModes;
    for (var type = 0; type < literalTypes; type++) {
      modes[type] = _readBits(2);
    }
    if (_literalMap.length < literalTypes * 64) {
      _literalMap = Uint8List(literalTypes * 64);
    }
    final literalMap = _literalMap;
    final literalTrees = _readCount();
    _readContextMap(literalMap, literalTypes * 64, literalTrees);
    final distanceMap = _distanceMap;
    final distanceTrees = _readCount();
    _readContextMap(
      distanceMap,
      _blockTypeCount[_distances] * 4,
      distanceTrees,
    );
    final literalCodes = _literalCodes;
    for (var tree = 0; tree < literalTrees; tree++) {
      literalCodes[tree] = _readPrefixCode(_literalAlphabet);
    }
    final commandCodes = _commandCodes;
    for (var type = 0; type < _blockTypeCount[_commands]; type++) {
      commandCodes[type] = _readPrefixCode(_commandAlphabet);
    }
    final distanceCodes = _distanceCodes;
    final distanceAlphabet = 16 + directCodes + (48 << postfixBits);
    for (var tree = 0; tree < distanceTrees; tree++) {
      distanceCodes[tree] = _readPrefixCode(distanceAlphabet);
    }

    // The data loop keeps the bit reader in locals and decodes symbols in
    // place, as [_readBits] and [_readSymbol] do through fields.
    final contextLookup = _contextLookup;
    final commandInsert = _commandInsert;
    final commandCopy = _commandCopy;
    final ring = _ring;
    final input = _input;
    final inputLength = input.length;
    final tables = _tables;
    var bits = _accumulator;
    var bitCount = _bitCount;
    var inputAt = _inputAt;
    var output = _output;
    var outputAt = _length;
    var remaining = length;
    var literalLeft = _blockLength[_literals];
    var commandLeft = _blockLength[_commands];
    var distanceLeft = _blockLength[_distances];
    var literalMapStart = 0;
    var contextStart = modes[0] << 9;
    var commandCode = commandCodes[0];
    var distanceMapStart = 0;

    while (remaining > 0) {
      if (commandLeft == 0) {
        _accumulator = bits;
        _bitCount = bitCount;
        _inputAt = inputAt;
        _switchBlock(_commands);
        bits = _accumulator;
        bitCount = _bitCount;
        inputAt = _inputAt;
        commandLeft = _blockLength[_commands];
        commandCode = commandCodes[_blockType[_commands]];
      }
      commandLeft--;

      if (bitCount < 16) {
        if (inputAt + 1 < inputLength) {
          bits |= (input[inputAt] | input[inputAt + 1] << 8) << bitCount;
          inputAt += 2;
          bitCount += 16;
        } else if (inputAt < inputLength) {
          bits |= input[inputAt++] << bitCount;
          bitCount += 8;
        }
      }
      var entry = tables[commandCode + (bits & (_rootSize - 1))];
      if (entry & _linkFlag != 0) {
        final index = bits >>> _rootBits & ((1 << (entry & 0x7f)) - 1);
        entry = tables[commandCode + (entry >> 8) + index];
      }
      var codeLength = entry & 0x7f;
      if (codeLength > bitCount) _bad('truncated');
      bits >>>= codeLength;
      bitCount -= codeLength;
      final command = entry >> 8;

      var packed = commandInsert[command];
      var insertLength = packed >> 8;
      var extraBits = packed & 0xff;
      if (extraBits != 0) {
        if (bitCount < extraBits) {
          while (bitCount <= 24 && inputAt < inputLength) {
            bits |= input[inputAt++] << bitCount;
            bitCount += 8;
          }
          if (bitCount < extraBits) _bad('truncated');
        }
        insertLength += bits & ((1 << extraBits) - 1);
        bits >>>= extraBits;
        bitCount -= extraBits;
      }
      packed = commandCopy[command];
      var copyLength = packed >> 8;
      extraBits = packed & 0xff;
      if (extraBits != 0) {
        if (bitCount < extraBits) {
          while (bitCount <= 24 && inputAt < inputLength) {
            bits |= input[inputAt++] << bitCount;
            bitCount += 8;
          }
          if (bitCount < extraBits) _bad('truncated');
        }
        copyLength += bits & ((1 << extraBits) - 1);
        bits >>>= extraBits;
        bitCount -= extraBits;
      }

      if (insertLength > remaining) _bad('meta-block overrun');
      if (insertLength > 0) {
        final end = outputAt + insertLength;
        if (end > output.length) {
          _length = outputAt;
          _reserve(end);
          output = _output;
        }
        var last = outputAt > 0 ? output[outputAt - 1] : 0;
        var beforeLast = outputAt > 1 ? output[outputAt - 2] : 0;
        while (outputAt < end) {
          if (literalLeft == 0) {
            _accumulator = bits;
            _bitCount = bitCount;
            _inputAt = inputAt;
            _switchBlock(_literals);
            bits = _accumulator;
            bitCount = _bitCount;
            inputAt = _inputAt;
            literalLeft = _blockLength[_literals];
            final type = _blockType[_literals];
            literalMapStart = type << 6;
            contextStart = modes[type] << 9;
          }
          literalLeft--;
          final context =
              contextLookup[contextStart + last] |
              contextLookup[contextStart + 256 + beforeLast];
          final code = literalCodes[literalMap[literalMapStart + context]];

          if (bitCount < 16) {
            if (inputAt + 1 < inputLength) {
              bits |= (input[inputAt] | input[inputAt + 1] << 8) << bitCount;
              inputAt += 2;
              bitCount += 16;
            } else if (inputAt < inputLength) {
              bits |= input[inputAt++] << bitCount;
              bitCount += 8;
            }
          }
          entry = tables[code + (bits & (_rootSize - 1))];
          if (entry & _linkFlag != 0) {
            final index = bits >>> _rootBits & ((1 << (entry & 0x7f)) - 1);
            entry = tables[code + (entry >> 8) + index];
          }
          codeLength = entry & 0x7f;
          if (codeLength > bitCount) _bad('truncated');
          bits >>>= codeLength;
          bitCount -= codeLength;

          beforeLast = last;
          last = entry >> 8;
          output[outputAt++] = last;
        }
        remaining -= insertLength;
        if (remaining == 0) break;
      }

      // Symbols below 128 reuse the last distance without pushing it.
      var distanceSymbol = 0;
      int distance;
      if (command < 128) {
        distance = ring[(_ringNext - 1) & 3];
      } else {
        if (distanceLeft == 0) {
          _accumulator = bits;
          _bitCount = bitCount;
          _inputAt = inputAt;
          _switchBlock(_distances);
          bits = _accumulator;
          bitCount = _bitCount;
          inputAt = _inputAt;
          distanceLeft = _blockLength[_distances];
          distanceMapStart = _blockType[_distances] << 2;
        }
        distanceLeft--;
        final context = copyLength > 4 ? 3 : copyLength - 2;
        final code = distanceCodes[distanceMap[distanceMapStart + context]];

        if (bitCount < 16) {
          if (inputAt + 1 < inputLength) {
            bits |= (input[inputAt] | input[inputAt + 1] << 8) << bitCount;
            inputAt += 2;
            bitCount += 16;
          } else if (inputAt < inputLength) {
            bits |= input[inputAt++] << bitCount;
            bitCount += 8;
          }
        }
        entry = tables[code + (bits & (_rootSize - 1))];
        if (entry & _linkFlag != 0) {
          final index = bits >>> _rootBits & ((1 << (entry & 0x7f)) - 1);
          entry = tables[code + (entry >> 8) + index];
        }
        codeLength = entry & 0x7f;
        if (codeLength > bitCount) _bad('truncated');
        bits >>>= codeLength;
        bitCount -= codeLength;
        distanceSymbol = entry >> 8;

        if (distanceSymbol < 16) {
          final back = _specialDistanceBack[distanceSymbol];
          distance =
              ring[(_ringNext - 1 - back) & 3] +
              _specialDistanceDelta[distanceSymbol];
          if (distance <= 0) _bad('distance out of range');
        } else if (distanceSymbol < 16 + directCodes) {
          distance = distanceSymbol - 15;
        } else {
          final code = distanceSymbol - directCodes - 16;
          extraBits = 1 + (code >> (postfixBits + 1));
          if (bitCount < extraBits) {
            while (bitCount <= 24 && inputAt < inputLength) {
              bits |= input[inputAt++] << bitCount;
              bitCount += 8;
            }
            if (bitCount < extraBits) _bad('truncated');
          }
          final offset = ((2 + (code >> postfixBits & 1)) << extraBits) - 4;
          distance =
              ((offset + (bits & ((1 << extraBits) - 1))) << postfixBits) +
              (code & postfixMask) +
              directCodes +
              1;
          bits >>>= extraBits;
          bitCount -= extraBits;
        }
      }

      final maxDistance = outputAt < window ? outputAt : window;
      if (distance > maxDistance) {
        _length = outputAt;
        final written = _copyWord(
          copyLength,
          distance - maxDistance - 1,
          remaining,
        );
        output = _output;
        outputAt += written;
        remaining -= written;
        continue;
      }
      if (distanceSymbol != 0) {
        ring[_ringNext] = distance;
        _ringNext = (_ringNext + 1) & 3;
      }
      if (copyLength > remaining) _bad('meta-block overrun');
      final end = outputAt + copyLength;
      if (end > output.length) {
        _length = outputAt;
        _reserve(end);
        output = _output;
      }
      remaining -= copyLength;
      final source = outputAt - distance;
      if (copyLength <= 16) {
        for (var from = source; outputAt < end;) {
          output[outputAt++] = output[from++];
        }
        continue;
      }
      // A copy that overlaps itself repeats the bytes it has just written,
      // so the span it can take at once grows as it goes.
      while (outputAt < end) {
        var span = outputAt - source;
        if (span > end - outputAt) span = end - outputAt;
        output.setRange(outputAt, outputAt + span, output, source);
        outputAt += span;
      }
    }

    _accumulator = bits;
    _bitCount = bitCount;
    _inputAt = inputAt;
    _length = outputAt;
  }

  // Static dictionary, Section 8.

  /// Appends word [id] of [length] bytes, transformed, and returns how many
  /// bytes that wrote, which is at most [remaining].
  int _copyWord(int length, int id, int remaining) {
    if (length < 4 || length > 24) _bad('dictionary word length');
    final bits = brotliDictionaryBits[length];
    final transform = id >> bits;
    if (transform >= _transformCount) _bad('dictionary transform');
    final transforms = _transforms;
    final field = transform * 5;
    final prefixLength = transforms[field + 1];
    final type = transforms[field + 2];
    final suffixLength = transforms[field + 4];
    var source = _dictionaryOffsets[length] + (id & ((1 << bits) - 1)) * length;
    var wordLength = length;
    if (type >= _omitLast1) {
      wordLength -= type - _omitLast1 + 1;
    } else if (type >= _omitFirst1) {
      final omitted = type - _omitFirst1 + 1;
      wordLength -= omitted;
      source += omitted;
    }
    if (wordLength < 0) wordLength = 0;
    final total = prefixLength + wordLength + suffixLength;
    if (total > remaining) _bad('meta-block overrun');
    _reserve(_length + total);

    final output = _output;
    final bytes = _transformBytes;
    var at = _length;
    var from = transforms[field];
    for (var i = 0; i < prefixLength; i++) {
      output[at++] = bytes[from++];
    }
    final word = at;
    final dictionary = _dictionary;
    for (var i = 0; i < wordLength; i++) {
      output[at++] = dictionary[source++];
    }
    if (type == _fermentFirst) {
      if (wordLength > 0) _ferment(output, word, at);
    } else if (type == _fermentAll) {
      for (var i = word; i < at;) {
        i += _ferment(output, i, at);
      }
    }
    from = transforms[field + 3];
    for (var i = 0; i < suffixLength; i++) {
      output[at++] = bytes[from++];
    }
    return total;
  }

  /// The Ferment step of Section 8 at [at] of a word ending at [end],
  /// returning how many bytes it covered.
  static int _ferment(Uint8List word, int at, int end) {
    final byte = word[at];
    if (byte < 192) {
      if (byte >= 97 && byte <= 122) word[at] = byte ^ 32;
      return 1;
    }
    if (byte < 224) {
      if (at + 1 < end) word[at + 1] ^= 32;
      return 2;
    }
    if (at + 2 < end) word[at + 2] ^= 5;
    return 3;
  }
}
