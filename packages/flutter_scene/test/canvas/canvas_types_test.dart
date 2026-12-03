// The pure 2D enums convert to and from dart:ui's by index, so each has to
// list the same values in the same order.

import 'dart:ui' as ui;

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
}
