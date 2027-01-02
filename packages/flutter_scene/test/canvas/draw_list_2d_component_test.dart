// ignore_for_file: implementation_imports
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:scene_core/src/base/host.dart';
import 'package:scene_3d/src/canvas/draw_list_2d.dart';
import 'package:scene_3d/src/canvas/draw_list_2d_component.dart';
import 'package:scene_3d/src/canvas/node_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// The floats of record slot [slot] in [records].
List<double> _slot(QuadRecordList records, int slot) => records.data.sublist(
  slot * kQuadRecordFloats,
  (slot + 1) * kQuadRecordFloats,
);

void main() {
  test('appended records map through the transform and modulate', () {
    final list = DrawList2D()
      ..drawRect(
        const Rect2D.fromLTWH(10, 20, 30, 40),
        const Rgba.fromArgb32(0xFF336699),
      )
      ..drawCircle(Vector2(5, 6), 2, const Rgba.fromArgb32(0x80FF0000))
      ..drawTrianglesComponents(
        Float64List.fromList([0, 0, 4, 0, 0, 2]),
        Int32List.fromList([0, 1, 2]),
        0,
        1,
        0,
        1,
      );
    // A quarter turn, then a shift.
    final out = QuadRecordList();
    out.appendTransformed(
      list.records,
      a: 0,
      b: 1,
      c: -1,
      d: 0,
      tx: 100,
      ty: 200,
      mr: 0.5,
      ma: 0.5,
    );
    expect(out.length, 3);
    expect(out.runCount, list.runCount);

    // The rect: (x, y) goes to (100 - y, 200 + x).
    final quad = _slot(out, 0);
    expect(quad.sublist(0, 6), [0, 30, -40, 0, 80, 210]);
    final rgba = _slot(list.records, 0).sublist(12);
    expect(quad[12], closeTo(rgba[0] * 0.25, 1e-6));
    expect(quad[13], closeTo(rgba[1] * 0.5, 1e-6));
    expect(quad[15], closeTo(rgba[3] * 0.5, 1e-6));

    // The circle's local frame turns with it, and its straight color takes
    // the modulate as is.
    final shape = _slot(out, 1);
    final source = _slot(list.records, 1);
    expect(shape[0], closeTo(-source[1], 1e-6));
    expect(shape[1], closeTo(source[0], 1e-6));
    expect(shape[4], closeTo(100 - source[5], 1e-6));
    expect(shape[5], closeTo(200 + source[4], 1e-6));
    expect(shape[8], closeTo(source[8] * 0.5, 1e-6));
    expect(shape[11], closeTo(source[11] * 0.5, 1e-6));

    // A triangle's three vertices all move as points.
    final triangle = _slot(out, 3);
    expect(triangle.sublist(0, 6), [100, 204, 98, 200, 100, 200]);
  });

  test('overdraw depths stay above the records already there', () {
    QuadRecordList stroke() {
      final list = DrawList2D();
      list.drawTriangleStripComponents(
        Float64List.fromList([0, 0, 1, 0, 0, 1, 1, 1]),
        1,
        1,
        1,
        0.5,
        preventOverdraw: true,
      );
      return list.records;
    }

    final out = QuadRecordList();
    final first = stroke();
    out.appendTransformed(first, a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0);
    out.appendTransformed(stroke(), a: 1, b: 0, c: 0, d: 1, tx: 0, ty: 0);
    final depths = [for (var i = 0; i < out.slotCount; i++) _slot(out, i)[7]];
    expect(depths.first, greaterThan(0));
    expect(depths.last, greaterThan(depths.first));
    expect(out.needsDepth, isTrue);
  });

  group('DrawList2DComponent', () {
    late RenderScene renderScene;
    late Node root;

    setUp(() {
      renderScene = RenderScene();
      root = Node()..debugMountInto(renderScene);
    });

    // The view of the only layer, with its records collected.
    QuadRecordList collect() {
      final view = renderScene.canvas.layersInDrawOrder().single;
      view.collectRecords();
      return view.records;
    }

    test('draws in pixels with y down at its node', () {
      final component = DrawList2DComponent(
        onDraw: (list) => list.drawRect(
          const Rect2D.fromLTWH(0, 0, 50, 100),
          const Rgba.fromArgb32(0xFFFFFFFF),
        ),
      );
      root.add(
        Node2D(position: Vector2(2, 3))
          ..modulate.setValues(1, 1, 1, 0.5)
          ..addComponent(component),
      );
      final records = collect();
      expect(records.length, 1);
      // 50 by 100 pixels is half a unit by one unit, extending down from
      // the node.
      expect(_slot(records, 0).sublist(0, 6), [0.5, 0, 0, -1, 2, 3]);
      expect(_slot(records, 0)[15], closeTo(0.5, 1e-6));
    });

    test('records once when retained, until invalidated', () {
      var draws = 0;
      final component = DrawList2DComponent(
        retained: true,
        onDraw: (list) {
          draws++;
          list.drawRect(
            const Rect2D.fromLTWH(0, 0, 10, 10),
            const Rgba.fromArgb32(0xFFFFFFFF),
          );
        },
      );
      final node = Node2D()..addComponent(component);
      root.add(node);
      collect();
      node.position2D = Vector2(1, 0);
      final moved = collect();
      expect(draws, 1);
      // Replayed records still follow the node.
      expect(_slot(moved, 0)[4], 1);
      component.invalidate();
      collect();
      expect(draws, 2);

      // Without retaining, every frame draws.
      component.retained = false;
      collect();
      collect();
      expect(draws, 4);
    });

    test('records for the display\'s pixel ratio, and again when it '
        'changes', () {
      final previous = isSceneHostInstalled ? sceneHost : null;
      addTearDown(() {
        if (previous != null) installSceneHost(previous);
      });
      final host = _DenseHost()..devicePixelRatio = 2.5;
      installSceneHost(host);
      final scales = <(double, double?)>[];
      root.add(
        Node2D()..addComponent(
          DrawList2DComponent(
            retained: true,
            onDraw: (list) {
              scales.add((list.curveScale, list.layerPixelRatio));
              list.drawRect(
                const Rect2D.fromLTWH(0, 0, 10, 10),
                const Rgba.fromArgb32(0xFFFFFFFF),
              );
            },
          ),
        ),
      );
      collect();
      collect();
      expect(scales, [(2.5, 2.5)]);
      host.devicePixelRatio = 1;
      collect();
      expect(scales, [(2.5, 2.5), (1.0, 1.0)]);
    });
  });
}

class _DenseHost extends SceneHost {
  @override
  double devicePixelRatio = 1;

  @override
  AssetSource get assets => throw UnimplementedError();

  @override
  Future<Object> decodeImage(
    Uint8List encoded, {
    int? maxWidth,
    int? maxSize,
  }) => throw UnimplementedError();
}
