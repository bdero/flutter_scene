@TestOn('vm')
library;

import 'dart:io';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/shaping/engine/engine.dart';
import 'package:scene_text/src/shaping/engine/font_nominal.dart';
import 'package:test/test.dart';

void main() {
  final face = FontFace.parse(
    File('test/fonts/scene_text_test.ttf').readAsBytesSync(),
  );

  test('nominal cache retains misses and direct-map collisions', () {
    final font = ShapingFont(face);
    final reference = ShapingNominalMap(face);
    final codePoints = [
      0,
      0x41,
      0x141,
      0x140,
      0x41,
      0xc1,
      0x1c1,
      0x1c0,
      0xc1,
      0x1f600,
      0x1f700,
      0x1f701,
      0x1f600,
      0x10ffff,
      -1,
      0x110000,
      0xffffffff,
    ];
    for (var repeat = 0; repeat < 3; repeat++) {
      for (final codePoint in codePoints) {
        final expected = reference.glyphOf(codePoint);
        expect(font.glyphOf(codePoint), expected);
        expect(font.hasGlyph(codePoint), expected != 0);
        expect(
          font.nominalGlyph(codePoint, 123 + repeat),
          expected == 0 ? (123 + repeat, false) : (expected, true),
        );
      }
    }
  });

  test('cached advances follow scale changes on the same font', () {
    final font = ShapingFont(face);
    for (final scale in [1000, 2000, 333, 0, -777, 1000, 4294967296]) {
      font.xScale = scale;
      for (var repeat = 0; repeat < 2; repeat++) {
        for (var glyph = 0; glyph < face.glyphCount; glyph++) {
          expect(
            font.glyphHAdvance(glyph),
            font.emScaleX(face.advanceOf(glyph).round()),
          );
        }
      }
      expect(font.glyphHAdvance(-1), 0);
      expect(font.glyphHAdvance(face.glyphCount), 0);
    }
    final other = ShapingFont(face)..xScale = 2000;
    expect(other.glyphHAdvance(2), 1200);
    font.xScale = 1000;
    expect(font.glyphHAdvance(2), 600);
  });

  test('font-unit scaling retains rounding for large integer distances', () {
    final font = ShapingFont(face);
    for (final value in [
      -4294967296,
      -2147483648,
      -2147483647,
      -1,
      0,
      1,
      2147483647,
      2147483648,
      4294967296,
    ]) {
      final expected = ((value * 65536 + 32768) / 65536).floor();
      expect(font.emScaleX(value), expected);
      expect(font.emScaleY(value), expected);
    }
  });

  test('advance caches retain each variation instance', () {
    for (final (name, boldAdvance) in [
      ('scene_text_variations', 720),
      ('scene_text_variations_phantom', 690),
    ]) {
      final variable = FontFace.parse(
        File('test/fonts/$name.ttf').readAsBytesSync(),
      );
      final regular = ShapingFont(variable);
      final bold = ShapingFont(variable.instance({'wght': 900}));
      for (var repeat = 0; repeat < 3; repeat++) {
        expect(regular.glyphHAdvance(2), 600);
        expect(bold.glyphHAdvance(2), boldAdvance);
      }
      bold.xScale = 2000;
      expect(bold.glyphHAdvance(2), boldAdvance * 2);
      expect(regular.glyphHAdvance(2), 600);
    }
  });
}
