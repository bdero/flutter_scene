import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/canvas_gradient.dart';
import 'package:flutter_scene/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_test/flutter_test.dart';

const _red = ui.Color(0xFFFF0000);
const _green = ui.Color(0xFF00FF00);
const _blue = ui.Color(0xFF0000FF);

void _expectColor(ui.Color actual, ui.Color expected) {
  expect(actual.r, closeTo(expected.r, 1e-6));
  expect(actual.g, closeTo(expected.g, 1e-6));
  expect(actual.b, closeTo(expected.b, 1e-6));
  expect(actual.a, closeTo(expected.a, 1e-6));
}

void main() {
  test('colors spread evenly without stops', () {
    final g = CanvasGradient.linear(ui.Offset.zero, const ui.Offset(1, 0), [
      _red,
      _green,
      _blue,
    ]);
    _expectColor(g.colorAt(0), _red);
    _expectColor(g.colorAt(0.5), _green);
    _expectColor(g.colorAt(1), _blue);
    _expectColor(g.colorAt(0.25), ui.Color.lerp(_red, _green, 0.5)!);
    // Past the ends holds the end colors.
    _expectColor(g.colorAt(-1), _red);
    _expectColor(g.colorAt(2), _blue);
  });

  test('stops place the colors', () {
    final g = CanvasGradient.radial(
      ui.Offset.zero,
      10,
      [_red, _green, _blue],
      stops: [0.2, 0.4, 1],
    );
    _expectColor(g.colorAt(0.1), _red);
    _expectColor(g.colorAt(0.3), ui.Color.lerp(_red, _green, 0.5)!);
    _expectColor(g.colorAt(0.7), ui.Color.lerp(_green, _blue, 0.5)!);
  });

  test('a stop repeated makes a hard edge', () {
    final g = CanvasGradient.linear(
      ui.Offset.zero,
      const ui.Offset(1, 0),
      [_red, _red, _blue, _blue],
      stops: [0, 0.5, 0.5, 1],
    );
    _expectColor(g.colorAt(0.49), _red);
    _expectColor(g.colorAt(0.51), _blue);
  });

  test('bad colors and stops throw', () {
    expect(
      () => CanvasGradient.linear(ui.Offset.zero, ui.Offset.zero, [_red]),
      throwsArgumentError,
    );
    expect(
      () => CanvasGradient.linear(
        ui.Offset.zero,
        ui.Offset.zero,
        [_red, _blue],
        stops: [0],
      ),
      throwsArgumentError,
    );
  });

  test('gradients with the same ramp share a row', () {
    final ramps = GradientRamps.instance;
    final a = CanvasGradient.linear(ui.Offset.zero, const ui.Offset(5, 0), [
      _red,
      const ui.Color(0xFF123456),
    ]);
    final b = CanvasGradient.radial(const ui.Offset(3, 3), 7, [
      _red,
      const ui.Color(0xFF123456),
    ]);
    final c = CanvasGradient.linear(ui.Offset.zero, const ui.Offset(5, 0), [
      _red,
      const ui.Color(0xFF654321),
    ]);
    expect(ramps.rowOf(a), ramps.rowOf(b));
    expect(ramps.rowOf(a), isNot(ramps.rowOf(c)));
  });

  test('a gradient shape writes its kind, row, tile mode and points', () {
    final linear = CanvasGradient.linear(
      const ui.Offset(10, 20),
      const ui.Offset(50, 20),
      [_red, _blue],
      tileMode: ui.TileMode.mirror,
    );
    final radial = CanvasGradient.radial(const ui.Offset(30, 40), 15, [
      _green,
      _blue,
    ]);
    final list = DrawList2D()
      ..drawRect(
        const ui.Rect.fromLTWH(10, 20, 40, 30),
        const ui.Color(0x80FFFFFF),
        gradient: linear,
      )
      ..drawCircle(
        const ui.Offset(30, 40),
        15,
        const ui.Color(0xFFFFFFFF),
        gradient: radial,
      );
    expect(list.records.run(0).kind, CanvasRecordKind.shape);
    final d = list.records.data;
    final second = kShapeRecordFloats;
    expect(d.sublist(24, 32), [
      1,
      GradientRamps.instance.rowOf(linear),
      ui.TileMode.mirror.index,
      0,
      10,
      20,
      50,
      20,
    ]);
    expect(d.sublist(second + 24, second + 32), [
      2,
      GradientRamps.instance.rowOf(radial),
      ui.TileMode.clamp.index,
      0,
      30,
      40,
      15,
      0,
    ]);
  });

  test('a shape without a gradient writes none', () {
    final list = DrawList2D()
      ..drawCircle(const ui.Offset(5, 5), 3, const ui.Color(0xFFFFFFFF));
    expect(list.records.data.sublist(24, 32), List.filled(8, 0));
  });
}
