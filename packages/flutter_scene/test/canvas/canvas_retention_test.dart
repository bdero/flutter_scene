// ignore_for_file: implementation_imports
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart';
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:scene_world_3d/src/canvas/node_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_types.dart';

// A drawable that writes one solid quad and counts its writes. It changes
// only when told to.
class _Counted extends CanvasDrawable {
  _Counted(this.label);

  final String label;
  int writes = 0;
  bool changed = false;

  @override
  bool get recordsChanged => changed;

  @override
  void recordsWritten() => changed = false;

  @override
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate) {
    writes++;
    records.add(
      texture: null,
      filter: CanvasFilter.linear,
      blendMode: BlendMode2D.srcOver,
      hasScissor: false,
      axX: 1,
      axY: 0,
      ayX: 0,
      ayY: 1,
      originX: toLayer.storage[12],
      originY: toLayer.storage[13],
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: 1,
      g: 1,
      b: 1,
      a: modulate.w,
      flags: kQuadFlagSolid,
    );
  }
}

void main() {
  late RenderScene renderScene;
  late Node root;

  setUp(() {
    renderScene = RenderScene();
    root = Node()..debugMountInto(renderScene);
  });

  // Starts a frame and collects the only layer's records.
  QuadRecordList frame() {
    final canvas = renderScene.canvas..beginFrame();
    final view = canvas.layersInDrawOrder().single;
    view.collectRecords();
    return view.records;
  }

  test('a layer keeps its records until something in it changes', () {
    final a = _Counted('a'), b = _Counted('b');
    final nodeA = Node2D()..addComponent(a);
    final nodeB = Node2D(position: Vector2(1, 0))..addComponent(b);
    root.addAll([nodeA, nodeB]);

    final first = frame();
    expect((a.writes, b.writes), (1, 1));
    final version = first.version;
    // Nothing changed: no writes, and the same records.
    expect(frame().version, version);
    expect((a.writes, b.writes), (1, 1));

    // Moving one node rewrites the layer.
    nodeB.position2D = Vector2(2, 0);
    expect(frame().data[kQuadRecordFloats + 4], 2);
    expect((a.writes, b.writes), (2, 2));

    // A drawable's own change does too, as does a tint.
    a.changed = true;
    frame();
    expect(a.writes, 3);
    nodeA.modulate.w = 0.5;
    expect(frame().data[15], 0.5);
    expect(a.writes, 4);

    // So does a newcomer.
    final c = _Counted('c');
    root.add(Node2D()..addComponent(c));
    expect(frame().length, 3);
    expect(c.writes, 1);
    frame();
    expect((a.writes, c.writes), (5, 1));
  });

  test('a few changed drawables rewrite only their own records', () {
    final drawables = [for (var i = 0; i < 20; i++) _Counted('$i')];
    final nodes = [
      for (var i = 0; i < 20; i++)
        Node2D(position: Vector2(i.toDouble(), 0))..addComponent(drawables[i]),
    ];
    root.addAll(nodes);
    final first = frame();
    final version = first.version;
    expect(drawables.every((d) => d.writes == 1), isTrue);

    // One of twenty moves: only it writes, in place.
    nodes[7].position2D = Vector2(70, 5);
    final moved = frame();
    expect(identical(moved, first), isTrue);
    expect(moved.version, isNot(version));
    expect(moved.length, 20);
    expect(
      moved.data.sublist(7 * kQuadRecordFloats + 4, 7 * kQuadRecordFloats + 6),
      [70, 5],
    );
    expect(moved.data[6 * kQuadRecordFloats + 4], 6);
    expect(
      [for (final d in drawables) d.writes],
      [for (var i = 0; i < 20; i++) i == 7 ? 2 : 1],
    );

    // A newcomer changes the layout, so everything writes again.
    root.add(Node2D()..addComponent(_Counted('new')));
    expect(frame().length, 21);
    expect(drawables.every((d) => d.writes >= 2), isTrue);
  });

  test('the order starts from last frame and settles to the full sort', () {
    final random = math.Random(7);
    final nodes = [
      for (var i = 0; i < 200; i++)
        Node2D(name: '$i')..addComponent(_Counted('$i')),
    ];
    root.addAll(nodes);
    final order = CanvasOrder();
    for (var round = 0; round < 6; round++) {
      // A few nodes change z each round, and on the last most of them.
      final moves = round == 5 ? 150 : 5;
      for (var i = 0; i < moves; i++) {
        nodes[random.nextInt(nodes.length)].zIndex = random.nextInt(9) - 4;
      }
      order.collect(root);
      final got = [for (final e in order.sorted) e.drawable];
      final want = [...got]
        ..sort((x, y) {
          final zx = (x.node as Node2D).zIndex, zy = (y.node as Node2D).zIndex;
          if (zx != zy) return zx.compareTo(zy);
          // Tree order, which is the order the nodes were added in.
          return nodes
              .indexOf(x.node as Node2D)
              .compareTo(nodes.indexOf(y.node as Node2D));
        });
      expect(got, want, reason: 'round $round');
    }
  });

  test('with motion tracked, records keep where they stood last frame', () {
    renderScene.canvas.trackMotion = true;
    final a = _Counted('a');
    final node = Node2D(position: Vector2(1, 2))..addComponent(a);
    root.add(node);
    var records = frame();
    // First sight: no earlier place, so it stood where it stands.
    expect(records.motionStationary, isFalse);
    expect(records.motion.sublist(4, 6), [1, 2]);

    // Moved: last frame's place comes back.
    node.position2D = Vector2(4, 6);
    records = frame();
    expect(records.data.sublist(4, 6), [4, 6]);
    expect(records.motion[4], closeTo(1, 1e-5));
    expect(records.motion[5], closeTo(2, 1e-5));
    // Its edges did not turn.
    expect(records.motion[0], closeTo(1, 1e-5));
    expect(records.motion[1], closeTo(0, 1e-5));

    // Nothing moved: the records stand where they did.
    records = frame();
    expect(records.motionStationary, isTrue);
  });
}
