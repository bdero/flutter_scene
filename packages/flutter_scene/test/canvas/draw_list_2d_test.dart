import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/canvas_encoder.dart';
import 'package:flutter_scene/src/canvas/draw_list_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';

List<double> _record(DrawList2D list, int index) => list.records.data
    .sublist(index * kQuadRecordFloats, (index + 1) * kQuadRecordFloats)
    .toList();

// The four corners a record covers, in order (0,0) (1,0) (0,1) (1,1).
List<ui.Offset> _corners(DrawList2D list, int index) {
  final r = _record(list, index);
  ui.Offset at(double s, double t) =>
      ui.Offset(r[4] + r[0] * s + r[2] * t, r[5] + r[1] * s + r[3] * t);
  return [at(0, 0), at(1, 0), at(0, 1), at(1, 1)];
}

void _expectOffset(ui.Offset actual, ui.Offset expected) {
  expect(actual.dx, closeTo(expected.dx, 1e-4));
  expect(actual.dy, closeTo(expected.dy, 1e-4));
}

void main() {
  test('a rect writes one premultiplied solid record', () {
    final list = DrawList2D()
      ..drawRect(
        const ui.Rect.fromLTWH(10, 20, 30, 40),
        const ui.Color.fromARGB(128, 255, 0, 0),
      );
    expect(list.length, 1);
    expect(list.runCount, 1);
    final alpha = 128 / 255;
    expect(_record(list, 0), [
      30, 0, 0, 40, // edges
      10, 20, kQuadFlagSolid.toDouble(), 0, // origin, flags
      0, 0, 1, 1, // uv
      closeTo(alpha, 1e-6), 0, 0, closeTo(alpha, 1e-6), // color
    ]);
  });

  test('transforms compose like Canvas', () {
    final list = DrawList2D()
      ..translate(100, 50)
      ..rotate(math.pi / 2)
      ..scale(2)
      ..drawRect(
        const ui.Rect.fromLTWH(1, 0, 1, 1),
        const ui.Color(0xFFFFFFFF),
      );
    // Canvas semantics: the point is scaled, then rotated, then translated.
    // (1, 0) scales to (2, 0), rotates a quarter turn (y down, clockwise on
    // screen) to (0, 2), then lands at (100, 52).
    final corners = _corners(list, 0);
    _expectOffset(corners[0], const ui.Offset(100, 52));
    _expectOffset(corners[1], const ui.Offset(100, 54));
    _expectOffset(corners[2], const ui.Offset(98, 52));
    _expectOffset(corners[3], const ui.Offset(98, 54));
  });

  test('save and restore cover transform, tint, clip and blend mode', () {
    final list = DrawList2D()
      ..save()
      ..translate(5, 5)
      ..tint(const ui.Color(0x80FFFFFF))
      ..clipRect(const ui.Rect.fromLTWH(0, 0, 10, 10))
      ..blendMode = ui.BlendMode.plus
      ..drawRect(const ui.Rect.fromLTWH(0, 0, 1, 1), const ui.Color(0xFFFFFFFF))
      ..restore()
      ..drawRect(
        const ui.Rect.fromLTWH(0, 0, 1, 1),
        const ui.Color(0xFFFFFFFF),
      );
    expect(list.saveCount, 1);
    expect(list.blendMode, ui.BlendMode.srcOver);
    expect(list.runCount, 2);
    final first = list.records.run(0);
    expect(first.blendMode, ui.BlendMode.plus);
    expect(first.hasScissor, isTrue);
    expect(
      [
        first.scissorLeft,
        first.scissorTop,
        first.scissorRight,
        first.scissorBottom,
      ],
      [5, 5, 15, 15],
    );
    expect(_record(list, 0)[15], closeTo(128 / 255, 1e-6));
    final second = list.records.run(1);
    expect(second.blendMode, ui.BlendMode.srcOver);
    expect(second.hasScissor, isFalse);
    expect(_record(list, 1)[4], 0);
    expect(_record(list, 1)[15], 1);
  });

  test('nested clips intersect and rotated clips are refused', () {
    final list = DrawList2D();
    expect(list.clipRect(const ui.Rect.fromLTRB(0, 0, 100, 100)), isTrue);
    expect(list.clipRect(const ui.Rect.fromLTRB(50, -10, 200, 60)), isTrue);
    list.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      const ui.Color(0xFFFFFFFF),
    );
    final run = list.records.run(0);
    expect(
      [run.scissorLeft, run.scissorTop, run.scissorRight, run.scissorBottom],
      [50, 0, 100, 60],
    );

    list.rotate(0.3);
    expect(list.isAxisAligned, isFalse);
    expect(list.clipRect(const ui.Rect.fromLTRB(0, 0, 10, 10)), isFalse);

    // A quarter turn keeps rects axis-aligned.
    list
      ..setTransform(0, 1, -1, 0, 0, 0)
      ..clipRect(const ui.Rect.fromLTRB(0, 0, 10, 20));
    list.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      const ui.Color(0xFFFFFFFF),
    );
    final rotated = list.records.run(1);
    expect(
      [
        rotated.scissorLeft,
        rotated.scissorTop,
        rotated.scissorRight,
        rotated.scissorBottom,
      ],
      // (0..10, 0..20) maps to x in [-20, 0], y in [0, 10], then intersects
      // the earlier clip.
      [50, 0, 50, 10],
    );
  });

  test('consecutive compatible records share a run', () {
    final list = DrawList2D();
    for (var i = 0; i < 100; i++) {
      list.drawRect(
        ui.Rect.fromLTWH(i.toDouble(), 0, 1, 1),
        ui.Color.fromARGB(255, i, 0, 0),
      );
    }
    expect(list.length, 100);
    expect(list.runCount, 1);
    list.blendMode = ui.BlendMode.plus;
    list.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      const ui.Color(0xFFFFFFFF),
    );
    list.blendMode = ui.BlendMode.srcOver;
    list.drawRect(
      const ui.Rect.fromLTWH(0, 0, 1, 1),
      const ui.Color(0xFFFFFFFF),
    );
    expect(list.runCount, 3);
    expect(
      [for (var i = 0; i < 3; i++) list.records.run(i).count],
      [100, 1, 1],
    );
  });

  test('reset keeps storage and clears state', () {
    final list = DrawList2D(initialCapacity: 1);
    for (var i = 0; i < 10; i++) {
      list.drawRect(
        const ui.Rect.fromLTWH(0, 0, 1, 1),
        const ui.Color(0xFFFFFFFF),
      );
    }
    final grown = list.records.data;
    list
      ..translate(3, 3)
      ..reset()
      ..drawRect(
        const ui.Rect.fromLTWH(0, 0, 1, 1),
        const ui.Color(0xFFFFFFFF),
      );
    expect(identical(list.records.data, grown), isTrue);
    expect(list.length, 1);
    expect(_record(list, 0)[4], 0);
  });

  test('only exact fixed-function blend modes are accepted', () {
    expect(DrawList2D.supportsBlendMode(ui.BlendMode.srcOver), isTrue);
    expect(DrawList2D.supportsBlendMode(ui.BlendMode.plus), isTrue);
    expect(DrawList2D.supportsBlendMode(ui.BlendMode.screen), isTrue);
    expect(DrawList2D.supportsBlendMode(ui.BlendMode.multiply), isFalse);
    expect(DrawList2D.supportsBlendMode(ui.BlendMode.darken), isFalse);
    expect(
      () => DrawList2D().blendMode = ui.BlendMode.overlay,
      throwsArgumentError,
    );

    final srcOver = canvasBlendEquation(ui.BlendMode.srcOver)!;
    expect(srcOver.sourceColorBlendFactor, gpu.BlendFactor.one);
    expect(
      srcOver.destinationColorBlendFactor,
      gpu.BlendFactor.oneMinusSourceAlpha,
    );
    final screen = canvasBlendEquation(ui.BlendMode.screen)!;
    expect(
      screen.destinationColorBlendFactor,
      gpu.BlendFactor.oneMinusSourceColor,
    );
    expect(
      screen.destinationAlphaBlendFactor,
      gpu.BlendFactor.oneMinusSourceAlpha,
    );
    final modulate = canvasBlendEquation(ui.BlendMode.modulate)!;
    expect(modulate.sourceAlphaBlendFactor, gpu.BlendFactor.destinationAlpha);
  });
}
