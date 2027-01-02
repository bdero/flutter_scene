import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/canvas_types.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:scene_core/src/base/geometry.dart' show Rgba;
import 'package:vector_math/vector_math.dart' show Vector2;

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
        const Rect2D.fromLTWH(10, 20, 30, 40),
        const Rgba.fromArgb32(0x80FF0000),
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
        const Rect2D.fromLTWH(1, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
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
      ..tint(const Rgba.fromArgb32(0x80FFFFFF))
      ..clipRect(const Rect2D.fromLTWH(0, 0, 10, 10))
      ..blendMode = BlendMode2D.plus
      ..drawRect(
        const Rect2D.fromLTWH(0, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
      )
      ..restore()
      ..drawRect(
        const Rect2D.fromLTWH(0, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
      );
    expect(list.saveCount, 1);
    expect(list.blendMode, BlendMode2D.srcOver);
    expect(list.runCount, 2);
    final first = list.records.run(0);
    expect(first.blendMode, BlendMode2D.plus);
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
    expect(second.blendMode, BlendMode2D.srcOver);
    expect(second.hasScissor, isFalse);
    expect(_record(list, 1)[4], 0);
    expect(_record(list, 1)[15], 1);
  });

  test('nested clips intersect and rotated clips take the stencil', () {
    final list = DrawList2D();
    expect(list.clipRect(const Rect2D.fromLTRB(0, 0, 100, 100)), isTrue);
    expect(list.clipRect(const Rect2D.fromLTRB(50, -10, 200, 60)), isTrue);
    list.drawRect(
      const Rect2D.fromLTWH(0, 0, 1, 1),
      const Rgba.fromArgb32(0xFFFFFFFF),
    );
    final run = list.records.run(0);
    expect(
      [run.scissorLeft, run.scissorTop, run.scissorRight, run.scissorBottom],
      [50, 0, 100, 60],
    );

    final turned = DrawList2D()..rotate(0.3);
    expect(turned.isAxisAligned, isFalse);
    expect(turned.clipRect(const Rect2D.fromLTRB(0, 0, 10, 10)), isTrue);
    expect(turned.records.needsStencil, isTrue);

    // A quarter turn keeps rects axis-aligned.
    list
      ..setTransform(0, 1, -1, 0, 0, 0)
      ..clipRect(const Rect2D.fromLTRB(0, 0, 10, 20));
    list.drawRect(
      const Rect2D.fromLTWH(0, 0, 1, 1),
      const Rgba.fromArgb32(0xFFFFFFFF),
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
        Rect2D.fromLTWH(i.toDouble(), 0, 1, 1),
        Rgba.fromArgb32(0xFF000000 | (i << 16)),
      );
    }
    expect(list.length, 100);
    expect(list.runCount, 1);
    list.blendMode = BlendMode2D.plus;
    list.drawRect(
      const Rect2D.fromLTWH(0, 0, 1, 1),
      const Rgba.fromArgb32(0xFFFFFFFF),
    );
    list.blendMode = BlendMode2D.srcOver;
    list.drawRect(
      const Rect2D.fromLTWH(0, 0, 1, 1),
      const Rgba.fromArgb32(0xFFFFFFFF),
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
        const Rect2D.fromLTWH(0, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
      );
    }
    final grown = list.records.data;
    list
      ..translate(3, 3)
      ..reset()
      ..drawRect(
        const Rect2D.fromLTWH(0, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
      );
    expect(identical(list.records.data, grown), isTrue);
    expect(list.length, 1);
    expect(_record(list, 0)[4], 0);
  });

  test('only exact fixed-function blend modes are accepted', () {
    expect(DrawList2D.supportsBlendMode(BlendMode2D.srcOver), isTrue);
    expect(DrawList2D.supportsBlendMode(BlendMode2D.plus), isTrue);
    expect(DrawList2D.supportsBlendMode(BlendMode2D.screen), isTrue);
    expect(DrawList2D.supportsBlendMode(BlendMode2D.multiply), isFalse);
    expect(DrawList2D.supportsBlendMode(BlendMode2D.darken), isFalse);
    expect(
      () => DrawList2D().blendMode = BlendMode2D.overlay,
      throwsArgumentError,
    );

    final srcOver = canvasBlendEquation(BlendMode2D.srcOver)!;
    expect(srcOver.sourceColorBlendFactor, gpu.BlendFactor.one);
    expect(
      srcOver.destinationColorBlendFactor,
      gpu.BlendFactor.oneMinusSourceAlpha,
    );
    final screen = canvasBlendEquation(BlendMode2D.screen)!;
    expect(
      screen.destinationColorBlendFactor,
      gpu.BlendFactor.oneMinusSourceColor,
    );
    expect(
      screen.destinationAlphaBlendFactor,
      gpu.BlendFactor.oneMinusSourceAlpha,
    );
    final modulate = canvasBlendEquation(BlendMode2D.modulate)!;
    expect(modulate.sourceAlphaBlendFactor, gpu.BlendFactor.destinationAlpha);
  });

  test('shapes write two-slot records with their parameters', () {
    final list = DrawList2D()
      ..drawRect(
        const Rect2D.fromLTWH(0, 0, 1, 1),
        const Rgba.fromArgb32(0xFFFFFFFF),
      )
      ..translate(10, 20)
      ..drawCircle(
        Vector2(1, 2),
        3,
        const Rgba.fromArgb32(0x80FF0000),
        strokeWidth: 2,
      );
    expect(list.length, 2);
    expect(list.records.slotCount, 3);
    expect(list.runCount, 2);
    final shapeRun = list.records.run(1);
    expect(shapeRun.kind, CanvasRecordKind.shape);
    expect(shapeRun.start, 1);
    final d = list.records.data.sublist(16, 16 + kShapeRecordFloats);
    expect(d.sublist(0, 8), [
      1, 0, 0, 1, // axes
      10, 20, 0, CanvasShapeType.circle.index.toDouble(),
    ]);
    // Straight alpha, unlike quads, since the shader gamma-corrects coverage
    // by the unpremultiplied color.
    expect(d[8], 1);
    expect(d[11], closeTo(128 / 255, 1e-6));
    expect(d.sublist(12, 16), [1, 2, 3, 3]);
    expect(d.sublist(20, 24), [2, 0, 1, 0]);
  });

  test('lines become rects along the segment', () {
    final list = DrawList2D()
      ..drawLine(
        Vector2(0, 0),
        Vector2(0, 10),
        const Rgba.fromArgb32(0xFFFFFFFF),
        width: 4,
        cap: StrokeCap2D.round,
      );
    final d = list.records.data;
    // x along the line (down), y to its right (left on screen).
    expect([d[0], d[1], d[2], d[3]], [0, 1, -1, 0]);
    expect([d[4], d[5]], [0, 5]);
    expect(d[7], CanvasShapeType.roundRect.index.toDouble());
    // Round caps extend the half length by half the width.
    expect([d[14], d[15]], [7, 2]);
    expect(d.sublist(16, 20), [2, 2, 2, 2]);
    // Butt caps on a zero-length line draw nothing.
    list.drawLine(
      Vector2(3, 3),
      Vector2(3, 3),
      const Rgba.fromArgb32(0xFFFFFFFF),
      width: 4,
    );
    expect(list.length, 1);
  });

  test('a stroked rect bevels below a square-root-of-two miter limit', () {
    final list = DrawList2D()
      ..drawRect(
        const Rect2D.fromLTWH(0, 0, 10, 10),
        const Rgba.fromArgb32(0xFFFFFFFF),
        strokeWidth: 2,
        miterLimit: 1.2,
      );
    expect(list.records.data[21], CanvasStrokeJoin.bevel.index.toDouble());
  });

  test('strips skip empty triangles and depth-test when asked', () {
    final strip = Float64List.fromList([
      0, 0, 10, 0, 0, 10, 10, 10, //
      10, 10, 20, 20, 20, 20, 30, 30, // degenerate glue
    ]);
    final list = DrawList2D()..translate(5, 0);
    expect(
      list.drawTriangleStripComponents(strip, 1, 1, 1, 1),
      2,
      reason: 'only the first two triangles have area',
    );
    expect(list.records.needsDepth, isFalse);
    final d = list.records.data;
    // Vertices are stored as positions: origin, then the x and y axes.
    expect([d[4], d[5], d[0], d[1], d[2], d[3]], [5, 0, 15, 0, 5, 10]);
    expect(d[6], (kQuadFlagSolid | kQuadFlagTriangle).toDouble());
    expect(d[7], 0);

    list
      ..drawTriangleStripComponents(strip, 1, 1, 1, 0.5, preventOverdraw: true)
      ..drawTriangleStripComponents(strip, 1, 1, 1, 0.5, preventOverdraw: true);
    expect(list.records.needsDepth, isTrue);
    expect(list.runCount, 2);
    expect(list.records.run(1).preventOverdraw, isTrue);
    // Each draw takes the next depth, shared by its triangles.
    final depths = [for (var i = 2; i < 6; i++) d[i * kQuadRecordFloats + 7]];
    expect(depths, [
      kOverdrawDepthStep,
      kOverdrawDepthStep,
      2 * kOverdrawDepthStep,
      2 * kOverdrawDepthStep,
    ]);
    list.reset();
    expect(list.records.needsDepth, isFalse);
    expect(list.canPreventOverdraw, isTrue);
  });

  test('drawEnd finds where each overdraw-prevented draw stops', () {
    final strip = Float64List.fromList([0, 0, 10, 0, 0, 10, 10, 10]);
    void stroke(DrawList2D list, {bool protect = true}) =>
        list.drawTriangleStripComponents(
          strip,
          1,
          1,
          1,
          0.5,
          preventOverdraw: protect,
        );
    // The records of each draw in every run.
    List<List<int>> draws(DrawList2D list) => [
      for (var i = 0; i < list.runCount; i++)
        () {
          final run = list.records.run(i);
          final counts = <int>[];
          for (var at = 0; at < run.count;) {
            final end = list.records.drawEnd(run, at);
            counts.add(end - at);
            at = end;
          }
          return counts;
        }(),
    ];

    final one = DrawList2D();
    stroke(one);
    expect(draws(one), [
      [2],
    ]);
    // Two in a row share a run, and an unprotected draw between them does not.
    final two = DrawList2D();
    stroke(two);
    stroke(two);
    expect(draws(two), [
      [2, 2],
    ]);
    final split = DrawList2D();
    stroke(split, protect: false);
    stroke(split, protect: false);
    stroke(split);
    stroke(split, protect: false);
    stroke(split);
    stroke(split);
    expect(draws(split), [
      [4],
      [2],
      [2],
      [2, 2],
    ]);
    // Lists joined into one layer keep their draws apart.
    final joined = DrawList2D();
    for (var i = 0; i < 2; i++) {
      joined.records.appendTransformed(
        two.records,
        a: 1,
        b: 0,
        c: 0,
        d: 1,
        tx: 5,
        ty: 0,
      );
    }
    expect(draws(joined), [
      [2, 2, 2, 2],
    ]);
  });
}
