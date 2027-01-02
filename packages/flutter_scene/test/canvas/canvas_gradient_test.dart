import 'dart:ui' as ui;

import 'package:scene_3d/src/canvas/canvas_gradient.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/canvas_types.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:vector_math/vector_math.dart' show Vector2;

const _red = Rgba.fromArgb32(0xFFFF0000);
const _green = Rgba.fromArgb32(0xFF00FF00);
const _blue = Rgba.fromArgb32(0xFF0000FF);

void _expectColor(Rgba actual, Rgba expected) {
  expect(actual.r, closeTo(expected.r, 1e-6));
  expect(actual.g, closeTo(expected.g, 1e-6));
  expect(actual.b, closeTo(expected.b, 1e-6));
  expect(actual.a, closeTo(expected.a, 1e-6));
}

void main() {
  test('colors spread evenly without stops', () {
    final g = CanvasGradient.linear(Vector2.zero(), Vector2(1, 0), [
      _red,
      _green,
      _blue,
    ]);
    _expectColor(g.colorAt(0), _red);
    _expectColor(g.colorAt(0.5), _green);
    _expectColor(g.colorAt(1), _blue);
    _expectColor(g.colorAt(0.25), _mix(_red, _green));
    // Past the ends holds the end colors.
    _expectColor(g.colorAt(-1), _red);
    _expectColor(g.colorAt(2), _blue);
  });

  test('stops place the colors', () {
    final g = CanvasGradient.radial(
      Vector2.zero(),
      10,
      [_red, _green, _blue],
      stops: [0.2, 0.4, 1],
    );
    _expectColor(g.colorAt(0.1), _red);
    _expectColor(g.colorAt(0.3), _mix(_red, _green));
    _expectColor(g.colorAt(0.7), _mix(_green, _blue));
  });

  test('a stop repeated makes a hard edge', () {
    final g = CanvasGradient.linear(
      Vector2.zero(),
      Vector2(1, 0),
      [_red, _red, _blue, _blue],
      stops: [0, 0.5, 0.5, 1],
    );
    _expectColor(g.colorAt(0.49), _red);
    _expectColor(g.colorAt(0.51), _blue);
  });

  test('bad colors and stops throw', () {
    expect(
      () => CanvasGradient.linear(Vector2.zero(), Vector2.zero(), [_red]),
      throwsArgumentError,
    );
    expect(
      () => CanvasGradient.linear(
        Vector2.zero(),
        Vector2.zero(),
        [_red, _blue],
        stops: [0],
      ),
      throwsArgumentError,
    );
  });

  test('gradients with the same ramp share a row', () {
    final ramps = GradientRamps.instance;
    final a = CanvasGradient.linear(Vector2.zero(), Vector2(5, 0), [
      _red,
      const Rgba.fromArgb32(0xFF123456),
    ]);
    final b = CanvasGradient.radial(Vector2(3, 3), 7, [
      _red,
      const Rgba.fromArgb32(0xFF123456),
    ]);
    final c = CanvasGradient.linear(Vector2.zero(), Vector2(5, 0), [
      _red,
      const Rgba.fromArgb32(0xFF654321),
    ]);
    expect(ramps.rowOf(a), ramps.rowOf(b));
    expect(ramps.rowOf(a), isNot(ramps.rowOf(c)));
  });

  test('a gradient shape writes its kind, row, tile mode and points', () {
    final linear = CanvasGradient.linear(Vector2(10, 20), Vector2(50, 20), [
      _red,
      _blue,
    ], tileMode: TileMode2D.mirror);
    final radial = CanvasGradient.radial(Vector2(30, 40), 15, [_green, _blue]);
    final list = DrawList2D()
      ..drawRect(
        const Rect2D.fromLTWH(10, 20, 40, 30),
        const Rgba.fromArgb32(0x80FFFFFF),
        gradient: linear,
      )
      ..drawCircle(
        Vector2(30, 40),
        15,
        const Rgba.fromArgb32(0xFFFFFFFF),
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

  CanvasGradient numbered(int i) => CanvasGradient.linear(
    Vector2.zero(),
    Vector2(1, 0),
    [Rgba.fromArgb32(0xFF000000 | i), _red],
  );

  test('a full texture gives away the least recently used row', () {
    final ramps = GradientRamps.forTest();
    final first = [
      for (var i = 0; i < GradientRamps.initialRows; i++)
        ramps.rowOf(numbered(i)),
    ];
    expect(first, List.generate(GradientRamps.initialRows, (i) => i));
    for (var frame = 0; frame < 20; frame++) {
      ramps.tick();
      // Every row but the third stays in use.
      for (var i = 0; i < GradientRamps.initialRows; i++) {
        if (i != 2) ramps.rowOf(numbered(i));
      }
    }
    final fresh = numbered(1000);
    expect(ramps.rowOf(fresh), 2);
    expect(identical(ramps.ownerOf(2), fresh), isTrue);
    expect(ramps.rows, GradientRamps.initialRows);
  });

  test('a full texture in use grows rather than recolor a row', () {
    final ramps = GradientRamps.forTest();
    for (var i = 0; i < GradientRamps.initialRows; i++) {
      ramps.rowOf(numbered(i));
    }
    ramps.tick();
    expect(ramps.rowOf(numbered(5000)), GradientRamps.initialRows);
    expect(ramps.rows, GradientRamps.initialRows * 2);
    // The earlier rows keep their ramps.
    expect(ramps.rowOf(numbered(7)), 7);
  });

  test('a list re-bakes a row given away while it held still', () {
    final g = numbered(42);
    final list = DrawList2D()..drawCircle(Vector2(5, 5), 3, _red, gradient: g);
    final row = list.records.data[25];
    // As if the row went to another ramp and back to a new one.
    list.records.data[25] = row + 1;
    final version = list.records.version;
    list.records.refreshGradients();
    expect(list.records.data[25], row);
    expect(list.records.version, isNot(version));
    // Records copied into another list carry their gradient along.
    final copy = QuadRecordList()
      ..appendTransformed(list.records, a: 2, b: 0, c: 0, d: 2, tx: 0, ty: 0);
    copy.data[25] = row + 1;
    copy.refreshGradients();
    expect(copy.data[25], row);
  });

  test('a stop brighter than 1 bakes as full, not wrapped', () {
    final ramps = GradientRamps.instance;
    final hot = CanvasGradient.linear(Vector2.zero(), Vector2(5, 0), [
      const Rgba(4, 1.5, 0.25, 1),
      const Rgba(4, 1.5, 0.25, 1),
    ]);
    expect(ramps.debugTexel(ramps.rowOf(hot), 0), [255, 255, 64, 255]);
  });

  test('a shape without a gradient writes none', () {
    final list = DrawList2D()
      ..drawCircle(Vector2(5, 5), 3, const Rgba.fromArgb32(0xFFFFFFFF));
    expect(list.records.data.sublist(24, 32), List.filled(8, 0));
  });
}

// Halfway between two colors, each channel on its own.
Rgba _mix(Rgba a, Rgba b) =>
    Rgba((a.r + b.r) / 2, (a.g + b.g) / 2, (a.b + b.b) / 2, (a.a + b.a) / 2);
