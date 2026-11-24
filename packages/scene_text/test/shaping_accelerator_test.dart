@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/font/font_data.dart';
import 'package:scene_text/src/shaping/engine/engine.dart';
import 'package:scene_text/src/shaping/engine/ot_layout.dart';
import 'package:scene_text/src/shaping/engine/set_digest.dart';
import 'package:test/test.dart';

void main() {
  test('digest ranges retain wrapping bits and every included glyph', () {
    for (final (first, last) in [
      (0, 0),
      (31, 32),
      (495, 513),
      (1983, 2049),
      (65503, 65535),
      (0, 65535),
    ]) {
      final range = SetDigest()..addRange(first, last);
      final individual = SetDigest();
      for (var glyph = first; glyph <= last; glyph++) {
        individual.add(glyph);
        expect(range.mayHave(glyph), isTrue);
      }
      expect(range.mayIntersects(individual), isTrue);
      for (var glyph = 0; glyph <= 65535; glyph++) {
        expect(range.mayHave(glyph), individual.mayHave(glyph));
      }
      range.clear();
      expect(range.mayIntersects(individual), isFalse);
    }
  });

  test('digest unions retain inputs from disjoint filters', () {
    final first = SetDigest()..add(31);
    final second = SetDigest()..add(32);
    expect(first.mayIntersects(second), isFalse);
    first.union(second);
    expect(first.mayHave(31), isTrue);
    expect(first.mayHave(32), isTrue);
    expect(first.mayIntersects(second), isTrue);
    expect(second.mayHave(31), isFalse);
  });

  test('later lookups see glyphs substituted earlier in the stage', () {
    final font = ShapingFont(_faceWithSubstitutions([(2, 3), (3, 4)]));
    for (var repeat = 0; repeat < 3; repeat++) {
      final buffer = _buffer(2);
      applyGsub(font, buffer, [
        const OtMapLookup(0, 1),
        const OtMapLookup(1, 1),
      ]);
      expect(buffer.info.single.glyph, 4);
      expect(buffer.digest.mayHave(3), isTrue);
      expect(buffer.digest.mayHave(4), isTrue);
    }
  });

  test('skipped lookups retain the operation budget', () {
    final font = ShapingFont(_faceWithSubstitutions([(7, 3), (2, 4)]));
    final lookups = [const OtMapLookup(0, 1), const OtMapLookup(1, 1)];
    final exhausted = _buffer(2)..maxOps = 1;
    applyGsub(font, exhausted, lookups);
    expect(exhausted.info.single.glyph, 2);
    expect(exhausted.maxOps, 0);
    final allowed = _buffer(2)..maxOps = 2;
    applyGsub(font, allowed, lookups);
    expect(allowed.info.single.glyph, 4);
    expect(allowed.maxOps, 0);
  });

  test('ligature mismatches retain flags, budgets and skipped joiners', () {
    final font = ShapingFont(
      _faceWithLookups([
        [4, 0, 1, 8, 1, 8, 1, 14, 1, 1, 2, 2, 6, 12, 4, 2, 3, 5, 2, 4],
      ]),
    );
    final lookups = [const OtMapLookup(0, 1)];
    final ordinary = _buffer(2)
      ..flags = ShapingBuffer.flagProduceUnsafeToConcat
      ..maxOps = 20
      ..info.addAll([
        GlyphInfo(0x42, glyph: 7, mask: 1, cluster: 1),
        GlyphInfo(0x56, glyph: 3, mask: 1, cluster: 2),
      ]);
    applyGsub(font, ordinary, lookups);
    expect(ordinary.info.map((info) => info.glyph), [2, 7, 3]);
    expect(ordinary.info.map((info) => info.mask), [3, 3, 1]);
    expect(ordinary.maxOps, 11);

    final joiner = _buffer(2)
      ..info.addAll([
        GlyphInfo(0x200d, glyph: 7, mask: 1, cluster: 1),
        GlyphInfo(0x56, glyph: 3, mask: 1, cluster: 2),
      ]);
    applyGsub(font, joiner, lookups);
    expect(joiner.info.map((info) => info.glyph), [4, 7]);
  });

  test('positioning record fields follow current scales and direction', () {
    final font = ShapingFont(
      _faceWithLookups([
        [1, 0, 1, 8, 1, 14, 15, 0xffed, 23, 0xffb0, 45, 1, 1, 2],
        [1, 0, 1, 8, 1, 6, 0, 1, 1, 2],
      ], tableTag: 'GPOS'),
    );
    final lookups = [const OtMapLookup(0, 1), const OtMapLookup(1, 1)];
    for (final (xScale, yScale) in [
      (1000, 1000),
      (333, 2000),
      (0, 0),
      (-777, 333),
      (1000, 1000),
    ]) {
      font
        ..xScale = xScale
        ..yScale = yScale;
      for (final direction in [ShapingDirection.ltr, ShapingDirection.ttb]) {
        final buffer = _buffer(2)
          ..direction = direction
          ..pos.add(
            GlyphPosition(xAdvance: 17, yAdvance: 23, xOffset: 29, yOffset: 31),
          );
        applyGpos(font, buffer, lookups);
        final pos = buffer.pos.single;
        expect(pos.xOffset, 29 + font.emScaleX(-19));
        expect(pos.yOffset, 31 + font.emScaleY(23));
        expect(
          pos.xAdvance,
          17 + (direction.isHorizontal ? font.emScaleX(-80) : 0),
        );
        expect(
          pos.yAdvance,
          23 - (direction.isHorizontal ? 0 : font.emScaleY(45)),
        );
      }
    }
  });
}

ShapingBuffer _buffer(int glyph) =>
    ShapingBuffer()..info.add(GlyphInfo(0x41, glyph: glyph, mask: 1));

FontFace _faceWithSubstitutions(List<(int, int)> substitutions) =>
    _faceWithLookups([
      for (final (input, output) in substitutions)
        [1, 0, 1, 8, 2, 8, 1, output, 1, 1, input],
    ]);

FontFace _faceWithLookups(List<List<int>> lookups, {String tableTag = 'GSUB'}) {
  final offsets = <int>[];
  var offset = 2 + lookups.length * 2;
  for (final lookup in lookups) {
    offsets.add(offset);
    offset += lookup.length * 2;
  }
  final words = [
    1,
    0,
    0,
    0,
    10,
    lookups.length,
    ...offsets,
    for (final lookup in lookups) ...lookup,
  ];
  final original = File('test/fonts/scene_text_test.ttf').readAsBytesSync();
  final bytes = Uint8List(original.length + words.length * 2)
    ..setRange(0, original.length, original);
  final data = ByteData.sublistView(bytes);
  for (var i = 0; i < words.length; i++) {
    data.setUint16(original.length + i * 2, words[i]);
  }
  final count = data.getUint16(4);
  for (var i = 0; i < count; i++) {
    final record = 12 + i * 16;
    if (data.getUint32(record) != tagOf('GPOS')) continue;
    data.setUint32(record, tagOf(tableTag));
    data.setUint32(record + 8, original.length);
    data.setUint32(record + 12, words.length * 2);
    return FontFace.parse(bytes);
  }
  throw StateError('synthetic font has no positioning table');
}
