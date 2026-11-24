import 'dart:convert';

import 'package:scene_text/scene_text.dart';
import 'package:scene_text/src/color/bitmap.dart';
import 'package:test/test.dart';

import 'support/color_fixtures.dart';

void main() {
  FontFace face(String table) => FontFace.parse(
    base64Decode(colorFontBase64['scene_text_color_$table.ttf']!),
  );

  test('sbix strike selection chooses the next larger ppem', () {
    final tables = BitmapTables(face('sbix'));
    for (final (requested, selected) in [
      (0, 109),
      (1, 16),
      (16, 16),
      (17, 20),
      (20, 20),
      (21, 64),
      (64, 64),
      (65, 109),
      (109, 109),
      (160, 109),
    ]) {
      final image = tables.sbixImage(1, requested)!;
      expect(image.width, 2 + selected % 3);
      expect(image.height, 3);
      expect(image.extents.xBearing, (-2000 / selected + 0.5).floorToDouble());
      expect(image.extents.yBearing, (6000 / selected + 0.5).floorToDouble());
      expect(image.extents.height, (-3000 / selected + 0.5).floorToDouble());
    }
  });

  test('sbix duplicate uses the referenced glyph image and placement', () {
    final tables = BitmapTables(face('sbix'));
    final first = tables.sbixImage(1, 20)!;
    final duplicate = tables.sbixImage(2, 20)!;
    expect(duplicate.bytes, first.bytes);
    expect(duplicate.extents, first.extents);
    expect(tables.sbixImage(3, 20), isNull);
    expect(tables.hasGlyph(3), isFalse);
  });

  test('CBLC recognizes every index format and external image metrics', () {
    final tables = BitmapTables(face('cbdt'));
    for (var glyph = 1; glyph <= 5; glyph++) {
      expect(tables.hasGlyph(glyph), isTrue, reason: 'glyph $glyph');
    }
    expect(tables.hasGlyph(6), isFalse);
    expect(tables.hasGlyph(7), isFalse);
    expect(tables.hasGlyph(-1), isFalse);
    expect(tables.hasGlyph(100), isFalse);
    expect(tables.cbdtImage(1, 20), isNotNull);
    expect(tables.cbdtImage(3, 20), isNotNull);
    for (final glyph in [2, 4, 5, 6]) {
      expect(tables.cbdtImage(glyph, 20), isNull);
    }
  });
}
