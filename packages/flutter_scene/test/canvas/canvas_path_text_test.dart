@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_text/scene_text.dart';

FontCollection _font(String name) =>
    FontCollection()
      ..add(File('../scene_text/test/fonts/$name').readAsBytesSync());

TextLayout _layout(
  String font,
  String text, {
  double size = 40,
  double maxWidth = double.infinity,
  Map<String, double> variations = const {},
}) => TextLayout(_font(font), [
  StyledText(text, TextRunStyle(size: size, variations: variations)),
], maxWidth: maxWidth);

// The bounds of [layout]'s placed outlines.
Rect2D _bounds(TextLayout layout, double x, double y) {
  Rect2D? all;
  for (final outline in layout.outlines()) {
    if (outline.isEmpty) continue;
    // Placed outlines are y down, so bottom is the lesser.
    final b = outline.controlBounds;
    final r = Rect2D.fromLTRB(x + b.left, y + b.bottom, x + b.right, y + b.top);
    all = all == null
        ? r
        : Rect2D.fromLTRB(
            r.left < all.left ? r.left : all.left,
            r.top < all.top ? r.top : all.top,
            r.right > all.right ? r.right : all.right,
            r.bottom > all.bottom ? r.bottom : all.bottom,
          );
  }
  return all!;
}

void _expectClose(Rect2D a, Rect2D b, double by) {
  expect(a.left, closeTo(b.left, by));
  expect(a.top, closeTo(b.top, by));
  expect(a.right, closeTo(b.right, by));
  expect(a.bottom, closeTo(b.bottom, by));
}

void main() {
  test('text lands on its glyphs, over every line', () {
    // Boxes of one contour each, and a space with none.
    final layout = _layout('scene_text_layout.ttf', 'ab ab', maxWidth: 45);
    expect(layout.lines, hasLength(2));
    final path = CanvasPath()..addText(layout, x: 7, y: 11);
    expect(path.contourCount, 4);
    expect(path.contours.every((c) => c.closed), isTrue);
    _expectClose(path.getBounds(), _bounds(layout, 7, 11), 1e-9);
    // "a" is 700 of 1000 units tall, standing on the baseline.
    final first = CanvasPath()..addGlyph(layout.runs.first, 0, x: 7, y: 11);
    final box = first.getBounds();
    final baseline = 11 + layout.lines.first.baseline;
    expect(box.bottom, closeTo(baseline, 1e-9));
    expect(box.top, closeTo(baseline - 28, 1e-9));
  });

  test('a filled outline covers what drawText covers', () {
    for (final font in ['scene_text_test.ttf', 'scene_text_cff.otf']) {
      final layout = _layout(font, 'ABC abc', size: 60);
      final path = CanvasPath()..addText(layout, x: 5, y: 9);
      expect(path.isEmpty, isFalse);
      final text = DrawList2D()
        ..drawText(layout, x: 5, y: 9, lane: TextLane.curves);
      final fill = DrawList2D();
      expect(
        fill.drawCanvasPath(path, const Rgba.fromArgb32(0xFFFFFFFF)),
        isTrue,
      );
      final a = text.records.layerBounds()!, b = fill.records.layerBounds()!;
      _expectClose(
        Rect2D.fromLTRB(a.$1, a.$2, a.$3, a.$4),
        Rect2D.fromLTRB(b.$1, b.$2, b.$3, b.$4),
        1,
      );
    }
  });

  test('glyphs one at a time add up to the text', () {
    final layout = _layout('scene_text_layout.ttf', 'ab a');
    final whole = CanvasPath()..addText(layout, x: 3, y: 4);
    final parts = CanvasPath();
    final added = <bool>[];
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        added.add(parts.addGlyph(run, i, x: 3, y: 4));
      }
    }
    expect(added, [true, true, false, true]);
    expect(
      [for (final c in parts.contours) c.points],
      [for (final c in whole.contours) c.points],
    );
  });

  test('a variable font follows its instance', () {
    final base = _layout('scene_text_variations.ttf', 'ABC');
    final axes = base.fonts.faces.first.axes;
    final heavy = _layout(
      'scene_text_variations.ttf',
      'ABC',
      variations: {for (final axis in axes) axis.tag: axis.maxValue},
    );
    final a = CanvasPath()..addText(base), b = CanvasPath()..addText(heavy);
    expect(b.contourCount, a.contourCount);
    expect(b.length, isNot(closeTo(a.length, 0.01)));
    _expectClose(b.getBounds(), _bounds(heavy, 0, 0), 1e-9);
  });

  test('color glyphs are left out', () {
    // An outline glyph, then a layered color glyph.
    final layout = _layout('scene_text_color_colrv0.ttf', '\uE000\uE001');
    final path = CanvasPath();
    expect(
      [
        for (final run in layout.runs)
          for (var i = 0; i < run.length; i++) path.addGlyph(run, i),
      ],
      [true, false],
    );
    expect(path.isEmpty, isFalse);
  });
}
