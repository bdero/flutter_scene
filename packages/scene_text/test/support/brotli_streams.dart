import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_text/src/font/brotli_dictionary.g.dart';

import 'brotli_corpus.dart';

/// Writes a Brotli stream field by field, in the layout of RFC 7932
/// Section 9.
final class BrotliWriter {
  final BytesBuilder _bytes = BytesBuilder();
  int _current = 0;
  int _used = 0;

  /// Appends the low [count] bits of [value], lowest first.
  void bits(int value, int count) {
    for (var i = 0; i < count; i++) {
      _current |= (value >> i & 1) << _used;
      if (++_used < 8) continue;
      _bytes.addByte(_current);
      _current = 0;
      _used = 0;
    }
  }

  void align() {
    if (_used != 0) bits(0, 8 - _used);
  }

  void bytes(List<int> data) {
    align();
    _bytes.add(data);
  }

  Uint8List take() {
    align();
    return _bytes.takeBytes();
  }

  /// WBITS, 10 to 24.
  void window(int size) {
    if (size == 16) return bits(0, 1);
    if (size == 17) return bits(1, 7);
    if (size > 17) return bits(1 | (size - 17) << 1, 4);
    bits(1 | (size - 8) << 4, 7);
  }

  /// ISLAST, MNIBBLES and MLEN of a meta-block that holds [length] bytes.
  void metaBlock(int length, {required bool last}) {
    bits(last ? 1 : 0, 1);
    if (last) bits(0, 1);
    final nibbles = length <= 1 << 16 ? 4 : (length <= 1 << 20 ? 5 : 6);
    bits(nibbles - 4, 2);
    bits(length - 1, nibbles * 4);
  }

  void uncompressed(List<int> data) {
    metaBlock(data.length, last: false);
    bits(1, 1);
    bytes(data);
  }

  void metadata(List<int> data, {bool last = false}) {
    bits(last ? 1 : 0, 1);
    if (last) bits(0, 1);
    bits(3, 2);
    bits(0, 1);
    final sizeBytes = data.isEmpty
        ? 0
        : (data.length <= 1 << 8 ? 1 : (data.length <= 1 << 16 ? 2 : 3));
    bits(sizeBytes, 2);
    if (sizeBytes > 0) bits(data.length - 1, sizeBytes * 8);
    bytes(data);
  }

  /// ISLAST and ISLASTEMPTY.
  void lastEmpty() => bits(3, 2);

  /// The variable length count of block types or prefix trees, 1 to 256.
  void count(int value) {
    if (value == 1) return bits(0, 1);
    final width = (value - 1).bitLength - 1;
    bits(1, 1);
    bits(width, 3);
    bits(value - 1 - (1 << width), width);
  }

  /// The header fields after MLEN, and after ISUNCOMPRESSED where there is
  /// one, for a single block type per category and a single tree per
  /// context map.
  void plainHeader({
    int postfixBits = 0,
    int directHigh = 0,
    int contextMode = 0,
  }) {
    count(1);
    count(1);
    count(1);
    bits(postfixBits, 2);
    bits(directHigh, 4);
    bits(contextMode, 2);
    count(1);
    count(1);
  }

  /// A simple prefix code over [symbols] in the order given, whose lengths
  /// follow from their number and, for four, from [skewed].
  BrotliCode simpleCode(
    int alphabetSize,
    List<int> symbols, {
    bool skewed = false,
  }) {
    bits(1, 2);
    bits(symbols.length - 1, 2);
    for (final symbol in symbols) {
      bits(symbol, (alphabetSize - 1).bitLength);
    }
    if (symbols.length == 4) bits(skewed ? 1 : 0, 1);
    final shape = switch (symbols.length) {
      1 => const [0],
      2 => const [1, 1],
      3 => const [1, 2, 2],
      _ => skewed ? const [1, 2, 3, 3] : const [2, 2, 2, 2],
    };
    final lengths = List.filled(alphabetSize, 0);
    for (var i = 0; i < symbols.length; i++) {
      lengths[symbols[i]] = shape[i];
    }
    return BrotliCode(lengths);
  }

  /// A complex prefix code with the complete [lengths], each sent as its own
  /// four bit code with no repeats.
  BrotliCode complexCode(List<int> lengths) {
    bits(0, 2);
    for (final symbol in _codeLengthOrder) {
      // Length 4 for the symbols 0 to 15, none for 16 and 17.
      bits(symbol < 16 ? 1 : 0, 2);
    }
    final last = lengths.lastIndexWhere((length) => length != 0);
    for (var symbol = 0; symbol <= last; symbol++) {
      for (var bit = 3; bit >= 0; bit--) {
        bits(lengths[symbol] >> bit & 1, 1);
      }
    }
    return BrotliCode(lengths);
  }

  void symbol(BrotliCode code, int symbol) {
    for (var bit = code.lengths[symbol] - 1; bit >= 0; bit--) {
      bits(code.codes[symbol] >> bit & 1, 1);
    }
  }

  /// A command of [insert] literals, then a copy of [copy] bytes, without
  /// the literals or the distance. [explicitDistance] picks a symbol that a
  /// distance follows.
  void command(
    BrotliCode code,
    int insert,
    int copy, {
    bool explicitDistance = true,
  }) {
    final insertCode = _codeOf(_insertBases, insert);
    final copyCode = _codeOf(_copyBases, copy);
    symbol(code, commandSymbol(insert, copy, explicitDistance));
    bits(insert - _insertBases[insertCode], _insertExtraBits[insertCode]);
    bits(copy - _copyBases[copyCode], _copyExtraBits[copyCode]);
  }

  /// A distance symbol and its extra bits for the backward [distance], under
  /// the given NPOSTFIX and NDIRECT.
  void distance(
    BrotliCode code,
    int distance, {
    int postfixBits = 0,
    int directCodes = 0,
  }) {
    if (distance <= directCodes) return symbol(code, 15 + distance);
    final (symbol_, extra, extraBits) = distanceSymbol(
      distance,
      postfixBits: postfixBits,
      directCodes: directCodes,
    );
    symbol(code, symbol_);
    bits(extra, extraBits);
  }
}

/// A canonical prefix code, RFC 7932 Section 3.2.
final class BrotliCode {
  BrotliCode(this.lengths) : codes = List.filled(lengths.length, 0) {
    var code = 0;
    for (var length = 1; length <= 15; length++) {
      for (var symbol = 0; symbol < lengths.length; symbol++) {
        if (lengths[symbol] == length) codes[symbol] = code++;
      }
      code <<= 1;
    }
  }

  final List<int> lengths;
  final List<int> codes;
}

const _codeLengthOrder = [
  1, 2, 3, 4, 0, 5, 17, 6, 16, 7, 8, 9, 10, 11, 12, 13, 14, 15, //
];
const _insertExtraBits = [
  0, 0, 0, 0, 0, 0, 1, 1, 2, 2, 3, 3, //
  4, 4, 5, 5, 6, 7, 8, 9, 10, 12, 14, 24,
];
const _copyExtraBits = [
  0, 0, 0, 0, 0, 0, 0, 0, 1, 1, 2, 2, //
  3, 3, 4, 4, 5, 5, 6, 7, 8, 9, 10, 24,
];
final List<int> _insertBases = _bases(_insertExtraBits, 0);
final List<int> _copyBases = _bases(_copyExtraBits, 2);

List<int> _bases(List<int> extraBits, int first) {
  final bases = <int>[];
  var base = first;
  for (final bits in extraBits) {
    bases.add(base);
    base += 1 << bits;
  }
  return bases;
}

int _codeOf(List<int> bases, int value) =>
    bases.lastIndexWhere((base) => base <= value);

/// The insert-and-copy symbol of RFC 7932 Section 5 for the two lengths.
int commandSymbol(int insert, int copy, bool explicitDistance) {
  final insertCode = _codeOf(_insertBases, insert);
  final copyCode = _codeOf(_copyBases, copy);
  final row = insertCode >> 3;
  final column = copyCode >> 3;
  final cell = explicitDistance || row > 0 || column > 1
      ? const [
          [2, 3, 6],
          [4, 5, 8],
          [7, 9, 10],
        ][row][column]
      : column;
  return cell << 6 | (insertCode & 7) << 3 | copyCode & 7;
}

/// The distance symbol, extra bits value and extra bits count of RFC 7932
/// Section 4 for a [distance] past the direct codes.
(int, int, int) distanceSymbol(
  int distance, {
  int postfixBits = 0,
  int directCodes = 0,
}) {
  final rest = distance - directCodes - 1;
  final value = (rest >> postfixBits) + 4;
  final extraBits = value.bitLength - 2;
  final half = value >> extraBits & 1;
  final code = (extraBits - 1) * 2 + half;
  return (
    16 +
        directCodes +
        (code << postfixBits) +
        (rest & ((1 << postfixBits) - 1)),
    value - ((2 + half) << extraBits),
    extraBits,
  );
}

/// NDBITS of RFC 7932 Appendix A.
const List<int> dictionaryBits = brotliDictionaryBits;

/// Bytes that transform [id] of RFC 7932 Appendix B makes of a dictionary
/// word of [length] bytes.
int transformedLength(int length, int id) {
  final bytes = base64.decode(brotliTransformsBase64);
  var at = 0;
  for (var i = 0; i < id; i++) {
    at = bytes.indexOf(0, at) + 2;
    at = bytes.indexOf(0, at) + 1;
  }
  final prefixEnd = bytes.indexOf(0, at);
  final type = bytes[prefixEnd + 1];
  final suffixEnd = bytes.indexOf(0, prefixEnd + 2);
  final omitted = type < 3 ? 0 : (type < 12 ? type - 2 : type - 11);
  final kept = length > omitted ? length - omitted : 0;
  return prefixEnd - at + kept + suffixEnd - prefixEnd - 2;
}

/// Streams built by hand for what an encoder does not emit, by name. The
/// reference decoder supplies what each decodes to, see
/// tool/make_brotli_fixtures.dart.
final Map<String, Uint8List Function()> brotliStreams = {
  'transforms': _transforms,
  'contexts': _contexts,
  'distances': _distances,
  'ring words': _ringWords,
};

/// Lengths of a complete code over [size] symbols that differ by at most
/// one.
List<int> evenLengths(int size) {
  final short = size.bitLength - 1;
  final shortCount = (1 << (short + 1)) - size;
  return [
    for (var symbol = 0; symbol < size; symbol++)
      symbol < shortCount ? short : short + 1,
  ];
}

/// One meta-block per context mode, each with a literal context map over
/// four trees. Tree k codes the bytes whose low two bits are k in six bits,
/// so every literal takes six bits and its low bits show the tree chosen.
Uint8List _contexts() {
  final random = CorpusRandom(5);
  final writer = BrotliWriter()..window(16);
  for (var mode = 0; mode < 4; mode++) {
    final literals = mode == 3 ? 30000 : 2500;
    writer
      ..metaBlock(literals, last: false)
      ..bits(0, 1)
      ..count(1)
      ..count(1)
      ..count(1)
      ..bits(0, 2)
      ..bits(0, 4)
      ..bits(mode, 2)
      ..count(4);
    // Run length codes on the even modes, move to front on the last two.
    final runCodes = mode.isEven ? 3 : 0;
    writer.bits(runCodes == 0 ? 0 : 1, 1);
    if (runCodes != 0) writer.bits(runCodes - 1, 4);
    final map = runCodes == 0
        ? writer.simpleCode(4, [0, 1, 2, 3])
        : writer.complexCode(evenLengths(4 + runCodes));
    var filled = 0;
    while (filled < 64) {
      final symbol = random.below(4 + runCodes);
      if (symbol == 0 || symbol > runCodes) {
        writer.symbol(map, symbol);
        filled++;
        continue;
      }
      final extra = random.below(1 << symbol);
      final run = (1 << symbol) + extra;
      if (run > 64 - filled) continue;
      writer
        ..symbol(map, symbol)
        ..bits(extra, symbol);
      filled += run;
    }
    writer
      ..bits(mode >> 1, 1)
      ..count(1);
    for (var tree = 0; tree < 4; tree++) {
      writer.complexCode([
        for (var byte = 0; byte < 256; byte++) byte % 4 == tree ? 6 : 0,
      ]);
    }
    final commands = writer.simpleCode(704, [commandSymbol(literals, 2, true)]);
    writer
      ..simpleCode(64, [0])
      ..command(commands, literals, 2);
    for (var i = 0; i < literals; i++) {
      writer.bits(random.below(64), 6);
    }
  }
  writer.lastEmpty();
  return writer.take();
}

/// One meta-block per NPOSTFIX and three values of NDIRECT, each a run of
/// commands whose distances are implicit, special, direct or coded, over
/// 70,000 bytes of history.
Uint8List _distances() {
  final random = CorpusRandom(77);
  final history = Uint8List(70000);
  for (var i = 0; i < history.length; i++) {
    history[i] = random.next() >>> 9 & 0xff;
  }
  final writer = BrotliWriter()
    ..window(18)
    ..uncompressed(history);
  for (var postfixBits = 0; postfixBits < 4; postfixBits++) {
    for (final directHigh in const [0, 6, 15]) {
      final directCodes = directHigh << postfixBits;
      final plan = <(int, int, int)>[];
      var total = 0;
      // A special symbol can take 3 off either of the last two distances,
      // so two coded ones follow it to keep both at 4 or more.
      var coded = 0;
      for (var i = 0; i < 150; i++) {
        final insert = random.below(4);
        final copy = 2 + random.below(60);
        final kind = coded > 0 ? 2 + random.below(2) : random.below(4);
        if (kind == 1) coded = 2;
        if (kind > 1 && coded > 0) coded--;
        plan.add((insert, copy, kind));
        total += insert + copy;
      }
      writer
        ..metaBlock(total, last: false)
        ..bits(0, 1)
        ..plainHeader(postfixBits: postfixBits, directHigh: directHigh);
      final literals = writer.complexCode(List.filled(256, 8));
      final commands = writer.complexCode([
        for (var symbol = 0; symbol < 256; symbol++) 8,
      ]);
      final distances = writer.complexCode(
        evenLengths(16 + directCodes + (48 << postfixBits)),
      );
      for (final (insert, copy, kind) in plan) {
        writer.command(commands, insert, copy, explicitDistance: kind != 0);
        for (var i = 0; i < insert; i++) {
          writer.symbol(literals, random.below(256));
        }
        if (kind == 1) {
          writer.symbol(distances, random.below(16));
        } else if (kind > 1) {
          writer.distance(
            distances,
            4 + random.below(kind == 2 ? 200 : 60000),
            postfixBits: postfixBits,
            directCodes: directCodes,
          );
        }
      }
    }
  }
  writer.lastEmpty();
  return writer.take();
}

/// Dictionary words reached through the initial past distances, which a
/// word does not push, then a copy through one of them.
Uint8List _ringWords() {
  final writer = BrotliWriter()
    ..window(16)
    ..metaBlock(5 + 6 + 7, last: true)
    ..plainHeader()
    ..simpleCode(256, [0]);
  final commands = writer.simpleCode(704, [
    commandSymbol(0, 5, false),
    commandSymbol(0, 6, true),
    commandSymbol(0, 7, true),
  ]);
  final distances = writer.simpleCode(64, [3, 1]);
  writer
    ..command(commands, 0, 5, explicitDistance: false)
    ..command(commands, 0, 6)
    ..symbol(distances, 3)
    ..command(commands, 0, 7)
    ..symbol(distances, 1);
  return writer.take();
}

/// Every transform of every dictionary word length, after 1,024 bytes that
/// fill a 1,008 byte window so the largest backward distance stays put.
Uint8List _transforms() {
  const window = 1008;
  final random = CorpusRandom(41);
  final writer = BrotliWriter()
    ..window(10)
    ..uncompressed(Uint8List(1024));
  final words = <(int, int, int)>[];
  var total = 0;
  for (var transform = 0; transform <= 120; transform++) {
    for (var length = 4; length <= 24; length++) {
      final index = random.below(1 << dictionaryBits[length]);
      words.add((length, transform, index));
      total += transformedLength(length, transform);
    }
  }
  writer
    ..metaBlock(total, last: true)
    ..plainHeader()
    ..simpleCode(256, [0]);
  // Copy lengths 4 to 24 with no insert use these eleven symbols.
  final commandLengths = List.filled(704, 0);
  for (var length = 4; length <= 24; length++) {
    final symbol = commandSymbol(0, length, true);
    commandLengths[symbol] = symbol < 135 ? 3 : 4;
  }
  final commands = writer.complexCode(commandLengths);
  final distances = writer.complexCode(List.filled(64, 6));
  for (final (length, transform, index) in words) {
    final id = transform << dictionaryBits[length] | index;
    writer
      ..command(commands, 0, length)
      ..distance(distances, window + 1 + id);
  }
  return writer.take();
}
