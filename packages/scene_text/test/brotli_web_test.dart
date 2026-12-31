// Runs on the VM and in a browser, where integers are doubles with 32 bit
// bitwise operators.
//
//   dart test test/brotli_web_test.dart
//   dart test -p chrome test/brotli_web_test.dart
//   dart test -p chrome -c dart2wasm test/brotli_web_test.dart
import 'dart:convert';
import 'dart:typed_data';

import 'package:scene_text/src/font/brotli.dart';
import 'package:scene_text/src/font/brotli_dictionary.g.dart';
import 'package:test/test.dart';

import 'support/brotli_corpus.dart';
import 'support/brotli_streams.dart';
import 'support/brotli_vectors.g.dart';

/// Streams decoded, streams rejected and a digest of every result of the
/// corruption test.
const _corruptionOutcome = (592, 1888, 925713748);

Uint8List _vector(String name) => base64.decode(brotliVectors[name]!);

/// A window header, [history] as an uncompressed meta-block when there is
/// any, then the header of a last meta-block of [length] bytes with one
/// block type per category.
BrotliWriter _lastBlock(int length, {List<int> history = const []}) {
  final writer = BrotliWriter()..window(16);
  if (history.isNotEmpty) writer.uncompressed(history);
  return writer
    ..metaBlock(length, last: true)
    ..plainHeader();
}

/// [_lastBlock] with a literal code that only codes `x`, a command code
/// over [commands] and a distance code over [distances].
(BrotliWriter, BrotliCode, BrotliCode) _commandBlock(
  int length,
  List<int> commands,
  List<int> distances, {
  List<int> history = const [],
}) {
  final writer = _lastBlock(length, history: history)..simpleCode(256, [0x78]);
  return (
    writer,
    writer.simpleCode(704, commands),
    writer.simpleCode(64, distances),
  );
}

/// The code length code lengths of a complex prefix code, in stream order,
/// each 0 to 5.
void _codeLengthLengths(BrotliWriter writer, List<int> lengths) {
  writer.bits(0, 2);
  for (final length in lengths) {
    switch (length) {
      case 0:
        writer.bits(0, 2);
      case 1:
        writer.bits(7, 4);
      case 2:
        writer.bits(3, 3);
      case 3:
        writer.bits(2, 2);
      case 4:
        writer.bits(1, 2);
      default:
        writer.bits(15, 4);
    }
  }
}

void main() {
  group('RFC 7932 tables', () {
    void check(String name, String encoded, int length, int crc) {
      test(name, () {
        final bytes = base64.decode(encoded);
        expect(bytes, hasLength(length));
        expect(crc32(bytes), crc);
      });
    }

    check('dictionary', brotliDictionaryBase64, 122784, 0x5136cb04);
    check('transforms', brotliTransformsBase64, 648, 0x3d965f81);
    check('Lut0', brotliContextLut0Base64, 256, 0x8e91efb7);
    check('Lut1', brotliContextLut1Base64, 256, 0xd01a32f4);
    check('Lut2', brotliContextLut2Base64, 256, 0x0dd7a0d6);

    test('dictionary bit depths cover the dictionary', () {
      var size = 0;
      for (var length = 4; length <= 24; length++) {
        size += length << brotliDictionaryBits[length];
      }
      expect(brotliDictionaryBits, hasLength(25));
      expect(brotliDictionaryBits.sublist(0, 4), everyElement(0));
      expect(size, 122784);
    });
  });

  group('encoder output', () {
    for (final MapEntry(key: source, value: settings)
        in brotliWebFixtures.entries) {
      test(source, () {
        final expected = brotliSource(source);
        for (final setting in settings) {
          final name = brotliFixtureName(source, setting);
          expect(brotliDecode(_vector(name)), expected, reason: name);
        }
      });
    }
  });

  group('hand-built streams', () {
    for (final MapEntry(key: name, value: build) in brotliStreams.entries) {
      test(name, () {
        final (length, crc) = brotliStreamChecks[name]!;
        final decoded = brotliDecode(build());
        expect(decoded, hasLength(length));
        expect(crc32(decoded), crc);
      });
    }

    test('every window size', () {
      for (var size = 10; size <= 24; size++) {
        final writer = BrotliWriter()
          ..window(size)
          ..uncompressed([1, 2, 3])
          ..lastEmpty();
        expect(brotliDecode(writer.take()), [1, 2, 3], reason: '$size');
      }
    });

    test('metadata is skipped', () {
      final writer = BrotliWriter()
        ..window(16)
        ..metadata([])
        ..metadata([0xff])
        ..uncompressed('ab'.codeUnits)
        ..metadata(List.filled(300, 0xff))
        ..metadata(List.filled(70000, 0xff))
        ..uncompressed('cd'.codeUnits);
      final open = writer.take();
      expect(() => brotliDecode(open), throwsFormatException);
      for (final end in [
        BrotliWriter()..lastEmpty(),
        BrotliWriter()..metadata([], last: true),
        BrotliWriter()..metadata([1, 2, 3], last: true),
      ]) {
        expect(brotliDecode(Uint8List.fromList(open + end.take())), [
          ...'abcd'.codeUnits,
        ]);
      }
    });

    test('a code of one symbol reads no bits', () {
      final (writer, commands, _) = _commandBlock(
        1 << 24,
        [commandSymbol(1 << 24, 2, true)],
        [0],
      );
      writer.command(commands, 1 << 24, 2);
      final stream = writer.take();
      expect(stream.length, lessThan(32));
      final decoded = brotliDecode(stream, maxOutputSize: 1 << 24);
      expect(decoded, hasLength(1 << 24));
      expect(decoded.first, 0x78);
      expect(decoded.last, 0x78);
      expect(
        () => brotliDecode(stream, maxOutputSize: (1 << 24) - 1),
        throwsFormatException,
      );
    });

    test('the last command may omit its copy', () {
      final (writer, commands, _) = _commandBlock(
        3,
        [commandSymbol(3, 9, true)],
        [0],
      );
      writer.command(commands, 3, 9);
      expect(brotliDecode(writer.take()), 'xxx'.codeUnits);
    });

    test('an overlapping copy repeats what it wrote', () {
      final (writer, commands, distances) = _commandBlock(
        40,
        [commandSymbol(0, 40, true)],
        [distanceSymbol(3).$1],
        history: 'abc'.codeUnits,
      );
      writer
        ..command(commands, 0, 40)
        ..distance(distances, 3);
      expect(
        String.fromCharCodes(brotliDecode(writer.take())),
        'abc' * 14 + 'a',
      );
    });
  });

  group('malformed streams', () {
    void rejects(String name, String message, Uint8List Function() build) {
      test(name, () {
        expect(
          () => brotliDecode(build()),
          throwsA(
            isA<FormatException>().having(
              (e) => e.message,
              'message',
              'Brotli, $message',
            ),
          ),
        );
      });
    }

    rejects('empty input', 'truncated', () => Uint8List(0));
    rejects(
      'reserved window size',
      'invalid window size',
      () => Uint8List.fromList([0x11]),
    );
    rejects('data after the stream', 'data after the stream', () {
      final writer = BrotliWriter()
        ..window(16)
        ..lastEmpty();
      return Uint8List.fromList([...writer.take(), 0]);
    });
    rejects('nonzero bits after the last meta-block', 'nonzero padding', () {
      final writer = BrotliWriter()
        ..window(16)
        ..lastEmpty()
        ..bits(1, 1);
      return writer.take();
    });
    rejects('reserved metadata bit', 'reserved bit set', () {
      final writer = BrotliWriter()
        ..window(16)
        ..bits(0, 1)
        ..bits(3, 2)
        ..bits(1, 1);
      return Uint8List.fromList([...writer.take(), 3]);
    });
    rejects('padded metadata length', 'padded length', () {
      final writer = BrotliWriter()
        ..window(16)
        ..bits(0, 1)
        ..bits(3, 2)
        ..bits(0, 1)
        ..bits(2, 2)
        ..bits(5, 16)
        ..bytes(List.filled(6, 0))
        ..lastEmpty();
      return writer.take();
    });
    rejects('nonzero bits before metadata', 'nonzero padding', () {
      final writer = BrotliWriter()
        ..window(16)
        ..bits(0, 1)
        ..bits(3, 2)
        ..bits(0, 1)
        ..bits(0, 2)
        ..bits(1, 1)
        ..lastEmpty();
      return writer.take();
    });
    rejects('metadata past the end', 'truncated', () {
      final writer = BrotliWriter()
        ..window(16)
        ..metadata(List.filled(40, 0));
      return Uint8List.sublistView(writer.take(), 0, 20);
    });
    rejects('padded meta-block length', 'padded length', () {
      final writer = BrotliWriter()
        ..window(16)
        ..bits(0, 1)
        ..bits(1, 2)
        ..bits(100, 20)
        ..bits(1, 1)
        ..bytes(List.filled(101, 0))
        ..lastEmpty();
      return writer.take();
    });
    rejects('nonzero bits before uncompressed bytes', 'nonzero padding', () {
      final writer = BrotliWriter()
        ..window(16)
        ..metaBlock(1, last: false)
        ..bits(1, 1)
        ..bits(1, 1)
        ..bytes([7])
        ..lastEmpty();
      return writer.take();
    });
    rejects('uncompressed bytes past the end', 'truncated', () {
      final writer = BrotliWriter()
        ..window(16)
        ..metaBlock(9, last: false)
        ..bits(1, 1)
        ..bytes([1, 2, 3]);
      return writer.take();
    });
    rejects('simple code with a repeated symbol', 'repeated symbol', () {
      final writer = _lastBlock(1)
        ..bits(1, 2)
        ..bits(1, 2)
        ..bits(65, 8)
        ..bits(65, 8)
        ..bytes(List.filled(8, 0));
      return writer.take();
    });
    rejects(
      'simple code with a symbol past the alphabet',
      'symbol out of range',
      () {
        final writer = _lastBlock(1)
          ..simpleCode(256, [0])
          ..bits(1, 2)
          ..bits(0, 2)
          ..bits(704, 10)
          ..bytes(List.filled(8, 0));
        return writer.take();
      },
    );
    rejects(
      'oversubscribed code length code',
      'code length code not complete',
      () {
        final writer = _lastBlock(1);
        _codeLengthLengths(writer, [1, 2, 1]);
        return (writer..bytes(List.filled(8, 0))).take();
      },
    );
    rejects('code length code with no lengths', 'empty code length code', () {
      final writer = _lastBlock(1);
      _codeLengthLengths(writer, List.filled(18, 0));
      return (writer..bytes(List.filled(8, 0))).take();
    });
    rejects('incomplete prefix code', 'prefix code not complete', () {
      // Code length symbols 0 and 15 at one bit each, then every literal at
      // length zero.
      final writer = _lastBlock(1);
      _codeLengthLengths(writer, [0, 0, 0, 0, 1, ...List.filled(12, 0), 1]);
      return (writer..bytes(List.filled(40, 0))).take();
    });
    rejects('oversubscribed prefix code', 'prefix code not complete', () {
      // Code length symbols 1 and 2 at one bit each, then lengths 2, 2, 2
      // and 1.
      final writer = _lastBlock(1);
      _codeLengthLengths(writer, [1, 1]);
      writer
        ..bits(1, 1)
        ..bits(1, 1)
        ..bits(1, 1)
        ..bits(0, 1);
      return (writer..bytes(List.filled(8, 0))).take();
    });
    rejects(
      'code length repeat past the alphabet',
      'too many code lengths',
      () {
        // Code length symbols 8 and 16 at one bit each, 8 coded as 0. A
        // length of 8, then a run of 16 that grows to 6, 22, 86 and 342.
        final writer = _lastBlock(1);
        _codeLengthLengths(writer, [...List.filled(8, 0), 1, 0, 1]);
        writer.bits(0, 1);
        for (var i = 0; i < 4; i++) {
          writer
            ..bits(1, 1)
            ..bits(3, 2);
        }
        return (writer..bytes(List.filled(8, 0))).take();
      },
    );
    rejects('context map run past its end', 'context map overrun', () {
      final writer = BrotliWriter()
        ..window(16)
        ..metaBlock(1, last: true)
        ..count(1)
        ..count(1)
        ..count(1)
        ..bits(0, 2)
        ..bits(0, 4)
        ..bits(0, 2)
        ..count(2)
        ..bits(1, 1)
        ..bits(4, 4)
        ..simpleCode(7, [5])
        ..bits(31, 5)
        ..bits(0, 5)
        ..bytes(List.filled(8, 0));
      return writer.take();
    });
    rejects('insert past the meta-block', 'meta-block overrun', () {
      final (writer, commands, _) = _commandBlock(
        1,
        [commandSymbol(2, 2, true)],
        [0],
      );
      writer.command(commands, 2, 2);
      return writer.take();
    });
    rejects('copy past the meta-block', 'meta-block overrun', () {
      final (writer, commands, _) = _commandBlock(
        2,
        [commandSymbol(0, 3, false)],
        [0],
        history: List.filled(16, 1),
      );
      writer.command(commands, 0, 3, explicitDistance: false);
      return writer.take();
    });
    rejects('special distance below one', 'distance out of range', () {
      // A distance of 1, then the last distance less 3.
      final (writer, commands, distances) = _commandBlock(
        4,
        [commandSymbol(0, 2, true)],
        [distanceSymbol(1).$1, 8],
        history: List.filled(16, 1),
      );
      writer
        ..command(commands, 0, 2)
        ..distance(distances, 1)
        ..command(commands, 0, 2)
        ..symbol(distances, 8);
      return writer.take();
    });
    for (final length in [2, 3, 25]) {
      rejects(
        'dictionary word of length $length',
        'dictionary word length',
        () {
          final (writer, commands, _) = _commandBlock(
            length,
            [commandSymbol(0, length, false)],
            [0],
          );
          writer.command(commands, 0, length, explicitDistance: false);
          return writer.take();
        },
      );
    }
    rejects('dictionary transform past the last', 'dictionary transform', () {
      final id = 121 << brotliDictionaryBits[4];
      final (writer, commands, distances) = _commandBlock(
        4,
        [commandSymbol(0, 4, true)],
        [distanceSymbol(id + 1).$1],
      );
      writer
        ..command(commands, 0, 4)
        ..distance(distances, id + 1);
      return writer.take();
    });
    rejects('dictionary word past the meta-block', 'meta-block overrun', () {
      final (writer, commands, _) = _commandBlock(
        3,
        [commandSymbol(0, 4, false)],
        [0],
      );
      writer.command(commands, 0, 4, explicitDistance: false);
      return writer.take();
    });
  });

  group('hostile input', () {
    test('every truncation is rejected', () {
      final streams = [
        _vector('text.q11.w22.br'),
        _vector('text.q0.w10.br'),
        _vector('one.q5.w10.br'),
        _vector('random.q11.w16.br'),
        _vector('repeat.q5.w10.br'),
        brotliStreams['ring words']!(),
      ];
      for (final stream in streams) {
        for (var length = 0; length < stream.length; length++) {
          expect(
            () => brotliDecode(Uint8List.sublistView(stream, 0, length)),
            throwsFormatException,
            reason: '$length of ${stream.length}',
          );
        }
      }
    });

    test('corrupted streams decode or throw FormatException', () {
      final random = CorpusRandom(2024);
      final streams = {
        for (final name in [
          'text.q0.w10.br',
          'text.q5.w22.br',
          'text.q11.w22.br',
          'random.q1.w22.br',
          'repeat.q11.w16.br',
          'mixed.q11.w24.br',
        ])
          name: _vector(name),
        for (final name in ['contexts', 'ring words'])
          name: brotliStreams[name]!(),
      };
      var decoded = 0;
      var rejected = 0;
      var digest = 0;
      for (final MapEntry(key: name, value: stream) in streams.entries) {
        final trials = stream.length < 4096 ? 400 : 40;
        for (var trial = 0; trial < trials; trial++) {
          final bytes = Uint8List.fromList(stream);
          final edits = 1 + random.below(3);
          for (var edit = 0; edit < edits; edit++) {
            // Early bytes hold the headers and prefix codes.
            final at = random.below(2) == 0
                ? random.below(bytes.length)
                : random.below(bytes.length < 64 ? bytes.length : 64);
            bytes[at] ^= 1 << random.below(8);
          }
          var outcome = 0;
          try {
            final output = brotliDecode(bytes, maxOutputSize: 1 << 20);
            expect(output.length, lessThanOrEqualTo(1 << 20), reason: name);
            outcome = crc32(output);
            decoded++;
          } on FormatException catch (error) {
            outcome = crc32(error.message.codeUnits);
            rejected++;
          }
          digest = (digest * 31 + outcome) & 0xffffffff;
        }
      }
      // Every platform must accept, reject and decode these the same way.
      expect((decoded, rejected, digest), _corruptionOutcome);
    });

    test('maxOutputSize bounds the output', () {
      final stream = _vector('text.q5.w22.br');
      final size = brotliSource('text').length;
      expect(brotliDecode(stream, maxOutputSize: size), hasLength(size));
      for (final limit in [0, 1, size ~/ 2, size - 1]) {
        expect(
          () => brotliDecode(stream, maxOutputSize: limit),
          throwsFormatException,
          reason: '$limit',
        );
      }
      final empty = _vector('empty.q0.w10.br');
      expect(brotliDecode(empty, maxOutputSize: 0), isEmpty);
      final repeat = _vector('repeat.q11.w16.br');
      expect(
        () => brotliDecode(repeat, maxOutputSize: 399999),
        throwsFormatException,
      );
      expect(
        () => brotliDecode(stream, maxOutputSize: -1),
        throwsArgumentError,
      );
    });
  });
}
