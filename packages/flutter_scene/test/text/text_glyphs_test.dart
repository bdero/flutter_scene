@TestOn('vm')
library;

import 'dart:io';
import 'dart:math' as math;

import 'package:scene_world_3d/src/text/text_glyphs.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

// The synthetic layout font: boxes inset 40 to 50 units from their advance,
// 0 to 700 units tall, at 1000 units per em. "a" advances 400, "b" 440, a
// space 250, so at size 10 they are 4, 4.4 and 2.5 layout units.
final _fonts = FontCollection()
  ..add(
    File('../scene_text/test/fonts/scene_text_layout.ttf').readAsBytesSync(),
  );

TextLayout _layout(String text, {int color = 0xff000000}) => TextLayout(
  _fonts,
  [StyledText(text, TextRunStyle(size: 10, color: color))],
);

void main() {
  test('records place glyphs on the local plane, y up', () {
    final layout = _layout('ab a');
    final glyphs = TextGlyphs.pack(layout, scale: 0.5, anchorX: 0, anchorY: 0);
    expect(glyphs.pages, hasLength(1));
    final r = glyphs.pages.values.single;
    // The space has no curves and takes no record.
    expect(r.length, 3 * kTextGlyphFloats);
    final baseline = layout.lines.single.baseline;
    final xs = [for (var g = 0; g < 3; g++) r[g * kTextGlyphFloats + 4]];
    expect(xs, [0, 2, closeTo((4 + 4.4 + 2.5) * 0.5, 1e-6)]);
    for (var g = 0; g < 3; g++) {
      final o = g * kTextGlyphFloats;
      // One font unit is size / units per em layout units, times the scale.
      expect(r[o], closeTo(0.005, 1e-9));
      expect(r[o + 3], closeTo(0.005, 1e-9));
      expect([r[o + 1], r[o + 2]], [0, 0]);
      expect(r[o + 5], closeTo(-baseline * 0.5, 1e-6));
      expect(r[o + 17], 1000);
    }
  });

  test('the anchor puts that point of the box at the origin', () {
    final layout = _layout('ab');
    final glyphs = TextGlyphs.pack(layout, scale: 1);
    final r = glyphs.pages.values.single;
    expect(r[4], closeTo(-layout.width / 2, 1e-6));
    expect(
      r[5],
      closeTo(layout.height / 2 - layout.lines.single.baseline, 1e-6),
    );
    // Texture coordinates map the box's top left to 0 and its far corner
    // to 1.
    final box = glyphs.uvBox;
    expect(box[0], closeTo(-layout.width / 2, 1e-6));
    expect(box[1], closeTo(layout.height / 2, 1e-6));
    expect(box[2], closeTo(1 / layout.width, 1e-6));
    expect(box[3], closeTo(1 / layout.height, 1e-6));
  });

  test('bounds cover every glyph extent', () {
    final layout = _layout('ab');
    final glyphs = TextGlyphs.pack(layout, scale: 1, anchorX: 0, anchorY: 0);
    final r = glyphs.pages.values.single;
    final b = glyphs.bounds!;
    final units = r[0];
    expect(b.min.x, closeTo(r[4] + r[12] * units, 1e-6));
    expect(
      b.max.x,
      closeTo(r[kTextGlyphFloats + 4] + r[kTextGlyphFloats + 14] * units, 1e-6),
    );
    expect(b.min.y, closeTo(r[5] + r[13] * units, 1e-6));
    expect(b.max.y, closeTo(r[5] + r[15] * units, 1e-6));
    expect(b.min.z, 0);
    expect(b.max.z, 0);
    expect(TextGlyphs.pack(_layout('   '), scale: 1).bounds, isNull);
  });

  test('run colors arrive linear with straight alpha', () {
    final r = TextGlyphs.pack(
      _layout('a', color: 0x80ff8000),
      scale: 1,
    ).pages.values.single;
    double linear(double c) => c <= 0.04045
        ? c / 12.92
        : math.pow((c + 0.055) / 1.055, 2.4).toDouble();
    expect(r[8], closeTo(1, 1e-6));
    expect(r[9], closeTo(linear(128 / 255), 1e-6));
    expect(r[10], 0);
    expect(r[11], closeTo(128 / 255, 1e-6));
  });
  test('decorations are solid boxes from the font metrics', () {
    final layout = TextLayout(_fonts, [
      const StyledText(
        'ab',
        TextRunStyle(size: 10, color: 0xffffffff, underline: true),
      ),
    ]);
    final glyphs = TextGlyphs.pack(layout, scale: 1, anchorX: 0, anchorY: 0);
    final r = glyphs.pages.values.single;
    expect(r.length, 3 * kTextGlyphFloats);
    // Glyphs first, then the line.
    final o = 2 * kTextGlyphFloats;
    final run = layout.runs.single;
    final metrics = run.face.metrics;
    final width = run.right - run.left;
    final thickness = metrics.underlineThickness * run.scale;
    // One layout unit per axis step, the box from its bottom left.
    expect([r[o], r[o + 1], r[o + 2], r[o + 3]], [1, 0, 0, 1]);
    expect(r[o + 4], closeTo(run.left, 1e-6));
    final top = run.baseline - metrics.underlinePosition * run.scale;
    expect(r[o + 5], closeTo(-(top + thickness), 1e-5));
    expect(r[o + 14], closeTo(width, 1e-5));
    expect(r[o + 15], closeTo(thickness, 1e-5));
    // A negative glyph marks the solid box, its size beside it.
    expect(r[o + 16], -1);
    expect(r[o + 18], closeTo(width, 1e-5));
    expect(r[o + 19], closeTo(thickness, 1e-5));
    expect(glyphs.bounds!.min.y, lessThanOrEqualTo(r[o + 5] + 1e-6));
  });
  test('color glyphs pack as paint programs with the run color', () {
    final fonts = FontCollection()
      ..add(
        File(
          '../scene_text/test/fonts/scene_text_color_colrv0.ttf',
        ).readAsBytesSync(),
      );
    // An outline glyph, then a layered color glyph.
    final layout = TextLayout(fonts, [
      const StyledText(
        '\uE000\uE001',
        TextRunStyle(size: 10, color: 0x80336699),
      ),
    ]);
    final glyphs = TextGlyphs.pack(layout, scale: 1);
    expect(glyphs.pages.values.single.length, kTextGlyphFloats);
    final r = glyphs.colorPages.values.single;
    expect(r.length, kTextGlyphFloats);
    // A white tint; the run's sRGB color is the foreground.
    expect(r.sublist(8, 12), [1, 1, 1, 1]);
    expect(r[18], 0x336699);
    expect(r[19], closeTo(0x80 / 255, 1e-6));
    expect(r[16], greaterThanOrEqualTo(0));
  });
  test('effects pack in local units with linear premultiplied colors', () {
    final packed = packTextEffects(
      const TextOutline(width: 2, color: 0xffffffff),
      const TextShadow(dx: 3, dy: 4, blur: 1, spread: 0.5, color: 0x80000000),
      0.1,
    );
    final info = packed.info;
    expect(info.sublist(0, 4), [1, 1, 1, 1]);
    expect(info.sublist(4, 8), [0, 0, 0, closeTo(0x80 / 255, 1e-6)]);
    expect(info[8], closeTo(0.2, 1e-6));
    expect(info[9], closeTo(0.05, 1e-6));
    expect(info[10], closeTo(0.1, 1e-6));
    expect(info[11], 1);
    // Layout y runs down, the local plane's up.
    expect([info[12], info[13]], [closeTo(0.3, 1e-6), closeTo(-0.4, 1e-6)]);
    // The shadow reaches past the outline: its offset, spread and blur.
    expect(packed.reach, closeTo((5 + 0.5 + 1) * 0.1, 1e-9));
    final none = packTextEffects(null, null, 1);
    expect(none.reach, 0);
    expect(none.info[11], 0);
  });

  test('effects for display-referred text pack display values', () {
    const outline = TextOutline(width: 1, color: 0x80808080);
    final linear = packTextEffects(outline, null, 1).info;
    final display = packTextEffects(
      outline,
      null,
      1,
      displayReferred: true,
    ).info;
    final alpha = 0x80 / 255;
    expect(display[0], closeTo(0x80 / 255 * alpha, 1e-6));
    expect(display[3], closeTo(alpha, 1e-6));
    // 0x80 decodes to about 0.216 in linear light.
    expect(linear[0], closeTo(0.2159 * alpha, 1e-3));
  });
}
