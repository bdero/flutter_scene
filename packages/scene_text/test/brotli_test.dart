@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_text/src/font/brotli.dart';
import 'package:test/test.dart';

import 'support/brotli_corpus.dart';

// Fixtures come from tool/make_brotli_fixtures.dart. The checks that also
// run in a browser are in brotli_web_test.dart.
const _fixtures = 'test/brotli';
const _font = 'test/fonts/scene_text_layout.ttf';

Uint8List _read(String name) => File('$_fixtures/$name').readAsBytesSync();

Uint8List _source(String name) =>
    name == 'font' ? File(_font).readAsBytesSync() : brotliSource(name);

void main() {
  test('the fixture directory matches the fixture list', () {
    final expected = [
      for (final MapEntry(key: source, value: settings)
          in brotliFixtures.entries)
        for (final setting in settings) brotliFixtureName(source, setting),
    ]..sort();
    final files = Directory(_fixtures).listSync().whereType<File>().toList();
    final names = [for (final file in files) file.uri.pathSegments.last]
      ..sort();
    expect(names, expected);
    final size = files.fold(0, (sum, file) => sum + file.lengthSync());
    expect(size, lessThan(300 * 1024));
  });

  for (final MapEntry(key: source, value: settings) in brotliFixtures.entries) {
    test('$source decodes at every setting', () {
      final expected = _source(source);
      for (final setting in settings) {
        final name = brotliFixtureName(source, setting);
        final decoded = brotliDecode(_read(name));
        expect(decoded.length, expected.length, reason: name);
        expect(decoded, expected, reason: name);
        expect(
          brotliDecode(_read(name), maxOutputSize: expected.length),
          hasLength(expected.length),
          reason: name,
        );
        if (expected.isEmpty) continue;
        expect(
          () => brotliDecode(_read(name), maxOutputSize: expected.length - 1),
          throwsFormatException,
          reason: name,
        );
      }
    });
  }

  test('every truncation of the font streams is rejected', () {
    for (final quality in [0, 5, 11]) {
      final stream = _read(
        brotliFixtureName('font', (quality: quality, window: 10)),
      );
      for (var length = 0; length < stream.length; length++) {
        expect(
          () => brotliDecode(Uint8List.sublistView(stream, 0, length)),
          throwsFormatException,
          reason: 'quality $quality, $length of ${stream.length}',
        );
      }
    }
  });

  test('corrupted fixtures decode or throw FormatException', () {
    final random = CorpusRandom(31337);
    var decoded = 0;
    var rejected = 0;
    for (final MapEntry(key: source, value: settings)
        in brotliFixtures.entries) {
      for (final setting in settings) {
        final stream = _read(brotliFixtureName(source, setting));
        if (stream.isEmpty) continue;
        final trials = stream.length < 8192 ? 300 : 30;
        for (var trial = 0; trial < trials; trial++) {
          final bytes = Uint8List.fromList(stream);
          final edits = 1 + random.below(4);
          for (var edit = 0; edit < edits; edit++) {
            final at = random.below(2) == 0
                ? random.below(bytes.length)
                : random.below(bytes.length < 96 ? bytes.length : 96);
            if (random.below(2) == 0) {
              bytes[at] ^= 1 << random.below(8);
            } else {
              bytes[at] = random.below(256);
            }
          }
          final corrupted = random.below(8) == 0
              ? Uint8List.sublistView(bytes, 0, random.below(bytes.length))
              : bytes;
          try {
            final output = brotliDecode(corrupted, maxOutputSize: 1 << 20);
            expect(output.length, lessThanOrEqualTo(1 << 20));
            decoded++;
          } on FormatException {
            rejected++;
          }
        }
      }
    }
    expect(decoded, greaterThan(0));
    expect(rejected, greaterThan(0));
    stdout.writeln('$decoded corrupted streams decoded, $rejected rejected');
  });

  test('random bytes decode or throw FormatException', () {
    final random = CorpusRandom(4242);
    for (var trial = 0; trial < 20000; trial++) {
      final bytes = Uint8List(1 + random.below(200));
      for (var i = 0; i < bytes.length; i++) {
        bytes[i] = random.next() >>> 7 & 0xff;
      }
      try {
        brotliDecode(bytes, maxOutputSize: 1 << 16);
      } on FormatException {
        // Nearly all of them.
      }
    }
  });
}
