// The pure 2D enums convert to and from dart:ui's by index, so each has to
// list the same values in the same order, and the pure shapes have to scale
// their radii as dart:ui's do.

import 'dart:ui' as ui;

import 'package:flutter/painting.dart' show EdgeInsets;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  List<String> names(List<Enum> values) => [for (final v in values) v.name];

  test('the 2D enums list their values in the order dart:ui does', () {
    expect(names(BlendMode2D.values), names(ui.BlendMode.values));
    expect(names(StrokeCap2D.values), names(ui.StrokeCap.values));
    expect(names(StrokeJoin2D.values), names(ui.StrokeJoin.values));
    expect(names(PathFillType2D.values), names(ui.PathFillType.values));
    expect(names(TileMode2D.values), names(ui.TileMode.values));
  });

  test('a rounded rect scales overlapping radii as dart:ui does', () {
    final cases = [
      ui.RRect.fromLTRBR(0, 0, 100, 40, const ui.Radius.circular(30)),
      ui.RRect.fromLTRBAndCorners(
        10,
        20,
        60,
        50,
        topLeft: const ui.Radius.elliptical(40, 10),
        topRight: const ui.Radius.elliptical(30, 25),
        bottomLeft: const ui.Radius.circular(12),
      ),
      ui.RRect.fromLTRBR(0, 0, 100, 40, const ui.Radius.circular(8)),
    ];
    for (final rrect in cases) {
      final expected = rrect.scaleRadii();
      final actual = rrect.toRRect2D().scaleRadii();
      expect(actual, expected.toRRect2D());
      expect(actual.centerX, expected.center.dx);
      expect(actual.centerY, expected.center.dy);
    }
  });

  test('insets convert edge for edge', () {
    expect(
      const EdgeInsets.fromLTRB(1, 2, 3, 4).toEdgeInsets2D(),
      const EdgeInsets2D.fromLTRB(1, 2, 3, 4),
    );
    expect(const EdgeInsets2D.all(0), EdgeInsets2D.zero);
  });
}
