@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_text/scene_text.dart';
import 'package:test/test.dart';

import 'support/text_sink.dart';

final Uint8List _font = File(
  'test/fonts/scene_text_test.ttf',
).readAsBytesSync();

void main() {
  late FontFace face;
  setUp(() => face = FontFace.parse(_font));

  test('reads names, metrics and the character map', () {
    expect(face.familyName, 'Scene Test');
    expect(face.styleName, 'Regular');
    expect(face.unitsPerEm, 1000);
    expect(face.glyphCount, 11);
    expect(face.weight, 400);
    expect(face.italic, isFalse);
    // USE_TYPO_METRICS is clear, so the hhea values apply.
    expect(face.metrics.ascender, 800);
    expect(face.metrics.descender, -200);
    expect(face.metrics.lineGap, 100);
    expect(face.metrics.capHeight, 700);
    expect(face.glyphOf(0x41), 2);
    expect(face.glyphOf(0x2218), 9);
    expect(face.glyphOf(0x1f600), 10);
    expect(face.glyphOf(0x42), 0);
    expect(face.advanceOf(2), 600);
    expect(face.advanceOf(1), 250);
  });

  test('outlines match the reference outlines for every glyph', () {
    final golden = File(
      'test/fonts/scene_text_test_outlines.txt',
    ).readAsLinesSync().where((l) => l.isNotEmpty).toList();
    expect(golden.length, face.glyphCount);
    for (var g = 0; g < face.glyphCount; g++) {
      expect('$g ${outlineText(face.outline(g))}'.trimRight(), golden[g]);
    }
  });

  test('kerns pairs from GPOS pair formats 1 and 2', () {
    final kerning = face.kerning!;
    expect(kerning.adjust(2, 3)!.firstAdvance, -80); // A V, format 1
    expect(kerning.adjust(3, 2)!.firstAdvance, -70); // V A
    expect(kerning.adjust(4, 5)!.firstAdvance, -50); // T o, format 2
    expect(kerning.adjust(4, 2)!.firstAdvance, -50); // T A
    expect(kerning.adjust(5, 4), isNull);
  });

  test('shapes like the reference shaper with substitutions off', () {
    // tool/shape.dart prints a run in the reference shaper's format to diff.
    const text = 'AVATo TA';
    final run = const SimpleShaper().shape(text, 0, text.length, face);
    expect(run.glyphs, [2, 3, 2, 4, 5, 1, 4, 2]);
    expect(run.advances, [520, 530, 600, 550, 600, 250, 550, 600]);
    expect(run.clusters, [0, 1, 2, 3, 4, 5, 6, 7]);
  });

  test('throws only FontFormatException on corrupted fonts', () {
    final random = math.Random(7);
    var parsed = 0;
    for (var trial = 0; trial < 2000; trial++) {
      final bytes = Uint8List.fromList(_font);
      final edits = 1 + random.nextInt(8);
      for (var k = 0; k < edits; k++) {
        bytes[random.nextInt(bytes.length)] = random.nextInt(256);
      }
      final cut = random.nextInt(10) == 0
          ? Uint8List.sublistView(bytes, 0, random.nextInt(bytes.length))
          : bytes;
      try {
        final f = FontFace.parse(cut);
        for (var g = 0; g < f.glyphCount; g++) {
          f.outline(g);
          f.advanceOf(g);
        }
        for (final c in [0x20, 0x41, 0x56, 0x6f, 0x1f600, 0x10ffff]) {
          f.glyphOf(c);
        }
        f.kerning?.adjust(2, 3);
        f.kerning?.adjust(4, 5);
        parsed++;
      } on FontFormatException {
        // Expected for many corruptions.
      }
    }
    expect(parsed, greaterThan(0));
  });
}
