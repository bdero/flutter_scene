// ignore_for_file: implementation_imports

import 'package:flutter_scene/scene.dart';
import 'package:scene_3d/src/canvas/canvas_layer.dart';
import 'package:scene_3d/src/canvas/canvas_order.dart';
import 'package:scene_3d/src/canvas/node_2d.dart';
import 'package:scene_3d/src/canvas/quad_records.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:scene_3d/src/canvas/canvas_types.dart';

class _Mark extends CanvasDrawable {
  _Mark(this.label);

  final String label;

  @override
  void writeRecords(
    QuadRecordList records,
    Matrix4 toLayer,
    Vector4 modulate,
  ) {}
}

Node2D _node(
  String label, {
  int z = 0,
  bool relative = true,
  double y = 0,
  List<Node> children = const [],
}) {
  final node = Node2D(name: label, position: Vector2(0, y))
    ..zIndex = z
    ..zAsRelative = relative
    ..addComponent(_Mark(label));
  node.addAll(children);
  return node;
}

List<String> _order(Node root) {
  final renderScene = RenderScene();
  root.debugMountInto(renderScene);
  final order = CanvasOrder()..collect(root);
  return [for (final e in order.sorted) (e.drawable as _Mark).label];
}

void main() {
  test('tree order, with children after their parent', () {
    final root = _node(
      'root',
      children: [
        _node('a', children: [_node('a1')]),
        _node('b'),
      ],
    );
    expect(_order(root), ['root', 'a', 'a1', 'b']);
  });

  test(
    'z compares across the layer and adds to the parent unless absolute',
    () {
      final root = Node2D(name: 'root')
        ..addAll([
          _node('a', z: 2, children: [_node('a1', z: -3)]),
          _node('b', z: 1),
          _node('c', z: 5, children: [_node('c1', z: -10, relative: false)]),
        ]);
      // Effective z: a 2, a1 -1, b 1, c 5, c1 -10.
      expect(_order(root), ['c1', 'a1', 'b', 'a', 'c']);
    },
  );

  test('a y-sorting node draws higher children first', () {
    final root = Node2D(name: 'root')
      ..ySort = true
      ..addAll([
        _node('low', y: -1, children: [_node('low-hat')]),
        _node('high', y: 3),
        _node('mid', y: 1),
        _node('mid-twin', y: 1),
      ]);
    expect(_order(root), ['high', 'mid', 'mid-twin', 'low', 'low-hat']);
  });

  test('the y-sort point moves with ySortOrigin', () {
    final tall = _node('tall', y: 0)..ySortOrigin.y = -2;
    final root = Node2D(name: 'root')
      ..ySort = true
      ..addAll([tall, _node('short', y: -1)]);
    expect(_order(root), ['short', 'tall']);
  });

  test('a sort group keeps its parts together at its own place', () {
    final hero = _node(
      'hero',
      z: 1,
      children: [_node('sword', z: 5), _node('shield', z: -5)],
    )..sortGroup = true;
    final root = Node2D(name: 'root')
      ..addAll([_node('rock', z: 2), hero, _node('grass', z: 1)]);
    // Without the group the sword (z 6) would land past the rock (z 2).
    expect(_order(root), ['shield', 'hero', 'sword', 'grass', 'rock']);
  });

  test('equal z keeps tree order when most of a layer reorders', () {
    // Enough moves at once that the order is sorted afresh.
    final nodes = [for (var i = 0; i < 200; i++) _node('$i', z: i % 2)];
    final root = Node2D(name: 'root')..addAll(nodes);
    root.debugMountInto(RenderScene());
    final order = CanvasOrder()..collect(root);
    for (var i = 0; i < nodes.length; i++) {
      nodes[i].zIndex = i < 100 ? 5 : 0;
    }
    order.collect(root);
    expect(
      [for (final e in order.sorted) (e.drawable as _Mark).label],
      [
        for (var i = 100; i < 200; i++) '$i',
        for (var i = 0; i < 100; i++) '$i',
      ],
    );
  });

  test('hidden subtrees and nested layers are skipped', () {
    final nested = _node('nested')..addComponent(CanvasLayer(layer: 1));
    final root = Node2D(name: 'root')
      ..addAll([
        _node('shown'),
        _node('hidden', children: [_node('hidden-child')])..visible = false,
        nested,
      ]);
    expect(_order(root), ['shown']);
  });

  test('a layer under a hidden node does not draw', () {
    final renderScene = RenderScene();
    final layer = _node('layer', children: [_node('inside')])
      ..addComponent(CanvasLayer(layer: 1));
    final parent = Node(name: 'parent')..add(layer);
    parent.debugMountInto(renderScene);
    bool draws() => renderScene.canvas.layersInDrawOrder().any(
      (view) => view.layer != null,
    );

    expect(draws(), isTrue);
    parent.visible = false;
    expect(draws(), isFalse);
    parent.visible = true;
    layer.visible = false;
    expect(draws(), isFalse);
  });

  test('modulate multiplies down the tree', () {
    final child = _node('child')..modulate.setValues(1, 0.5, 1, 1);
    final root = Node2D(name: 'root')
      ..modulate.setValues(0.5, 1, 1, 0.5)
      ..add(child);
    root.debugMountInto(RenderScene());
    final order = CanvasOrder()..collect(root);
    expect(order.sorted.single.modulate, Vector4(0.5, 0.5, 1, 0.5));
  });

  test('a record with another blending starts its own run', () {
    final records = QuadRecordList();
    void add(MaterialBlending? blending) => records.add(
      texture: null,
      filter: CanvasFilter.linear,
      blendMode: BlendMode2D.srcOver,
      hasScissor: false,
      axX: 1,
      axY: 0,
      ayX: 0,
      ayY: 1,
      originX: 0,
      originY: 0,
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: 1,
      g: 1,
      b: 1,
      a: 1,
      flags: kQuadFlagSolid,
      blending: blending,
    );
    add(null);
    add(null);
    add(MaterialBlending.additive);
    add(MaterialBlending.additive);
    add(MaterialBlending.multiply);
    expect(records.runCount, 3);
    expect([for (var i = 0; i < 3; i++) records.run(i).count], [2, 2, 1]);
    expect(records.run(1).blending, MaterialBlending.additive);
  });
}
