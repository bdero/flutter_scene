import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_world_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/base/geometry.dart' show Rect2D;
import 'package:scene_core/src/base/geometry.dart' show Rgba;

void main() {
  final square = Float64List.fromList([0, 0, 10, 0, 0, 10, 10, 10]);

  test('clip state splits runs and asks for a stencil', () {
    final list = DrawList2D();
    final records = list.records;
    list.drawRect(
      const Rect2D.fromLTWH(0, 0, 4, 4),
      const Rgba.fromArgb32(0xFFFF0000),
    );
    expect(records.needsStencil, isFalse);
    // A clip raising level 0 to 1, then content at level 1.
    records
      ..clipLevel = 0
      ..clipWrite = 1;
    list.drawTriangleStripComponents(square, 1, 1, 1, 1);
    records
      ..clipLevel = 1
      ..clipWrite = 0;
    list
      ..drawRect(
        const Rect2D.fromLTWH(1, 1, 4, 4),
        const Rgba.fromArgb32(0xFF00FF00),
      )
      ..drawRect(
        const Rect2D.fromLTWH(2, 2, 4, 4),
        const Rgba.fromArgb32(0xFF0000FF),
      );
    expect(records.needsStencil, isTrue);
    expect(records.runCount, 3);
    final runs = [for (var i = 0; i < records.runCount; i++) records.run(i)];
    expect(
      [for (final r in runs) (r.clipLevel, r.clipWrite)],
      [(0, 0), (0, 1), (1, 0)],
    );
    // Both rects at level 1 share a run.
    expect(runs.last.count, 2);
  });

  test('copies keep their clip state, and a reset clears it', () {
    final list = DrawList2D();
    final from = list.records;
    from
      ..clipLevel = 2
      ..clipWrite = -1;
    list.drawTriangleStripComponents(square, 1, 1, 1, 1);
    final to = QuadRecordList();
    to.appendTransformed(from, a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0);
    expect(to.run(0).clipLevel, 2);
    expect(to.run(0).clipWrite, -1);
    expect(to.needsStencil, isTrue);
    // The destination's own state is untouched.
    expect((to.clipLevel, to.clipWrite), (0, 0));
    from.reset();
    expect((from.clipLevel, from.clipWrite, from.needsStencil), (0, 0, false));
  });
}
