@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:scene_world_3d/src/text/bitmap_glyphs.dart';
import 'package:scene_world_3d/src/text/curve_glyph_cache.dart';
import 'package:scene_world_3d/src/text/glyph_curves.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

// scene_text's sbix test font: three glyphs at U+E000 to U+E002, one em
// square, in strikes of 40 and 160 pixels per em.
final FontFace _face = FontFace.parse(
  File(
    '../scene_text/test/fonts/scene_text_color_bitmap.ttf',
  ).readAsBytesSync(),
);

void main() {
  test('levels premultiply and halve by averaging covered pixels', () {
    // 3 by 1: opaque red, half-transparent white, transparent.
    final pixels = GlyphPixels(
      3,
      1,
      Uint8List.fromList([255, 0, 0, 255, 255, 255, 255, 128, 0, 0, 0, 0]),
    );
    final (w0, h0, base) = bitmapLevel(pixels, 0);
    expect([w0, h0], [3, 1]);
    expect(base.sublist(4, 8), [128, 128, 128, 128]);
    // The first output pixel averages two, the odd edge keeps its own.
    final (w1, h1, half) = bitmapLevel(pixels, 1);
    expect([w1, h1], [2, 1]);
    expect(half, [192, 64, 64, 192, 0, 0, 0, 0]);
  });

  test('a draw takes the strike for its size and the level just above it', () {
    final glyph = _face.glyphOf(0xE000);
    for (final (ppem, width, level) in [
      (40.0, 40, 0),
      (30.0, 40, 0),
      (20.0, 40, 1),
      (68.0, 160, 1),
      (160.0, 160, 0),
      (300.0, 160, 0),
    ]) {
      final image = bitmapImageOf(_face, glyph, ppem)!;
      expect(image.width, width, reason: '$ppem');
      expect(bitmapLevelFor(image, _face.unitsPerEm, ppem), level);
    }
  });

  test('the cache packs entries with a transparent border', () {
    final a = BitmapGlyphCache.instance.glyph(
      _face,
      _face.glyphOf(0xE000),
      40,
    )!;
    final b = BitmapGlyphCache.instance.glyph(
      _face,
      _face.glyphOf(0xE001),
      40,
    )!;
    expect([a.width, a.height], [40, 40]);
    expect(identical(a.page, b.page), isTrue);
    // A texel of border on every side of each entry.
    final ra = (a.x - 1, a.y - 1, a.x + a.width + 1, a.y + a.height + 1);
    final rb = (b.x - 1, b.y - 1, b.x + b.width + 1, b.y + b.height + 1);
    final overlap =
        ra.$1 < rb.$3 && rb.$1 < ra.$3 && ra.$2 < rb.$4 && rb.$2 < ra.$4;
    expect(overlap, isFalse);
    expect(a.x >= 1 && a.y >= 1, isTrue);
    // The same glyph at the same size is the same entry.
    expect(
      identical(
        BitmapGlyphCache.instance.glyph(_face, _face.glyphOf(0xE000), 39),
        a,
      ),
      isTrue,
    );
  });

  test('glyph data opens a new page when one is full', () {
    final cache = CurveGlyphCache.instance;
    final pages = cache.pages.length;
    final block = Float32List(kGlyphDataWidth * kGlyphDataPageRows * 4 ~/ 2);
    final first = cache.append(block)!;
    final second = cache.append(block)!;
    final third = cache.append(block)!;
    expect(identical(first.$1, second.$1) || second.$2 == 0, isTrue);
    expect(identical(second.$1, third.$1), isFalse);
    expect(third.$2, 0);
    expect(cache.pages.length, greaterThan(pages));
    // Larger than a page is refused.
    expect(
      cache.append(Float32List(kGlyphDataWidth * kGlyphDataPageRows * 4 + 4)),
      isNull,
    );
  });
}
