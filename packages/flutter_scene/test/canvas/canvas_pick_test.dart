// ignore_for_file: implementation_imports
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart';
import 'package:scene_world_3d/src/canvas/canvas_pick.dart';
import 'package:scene_world_3d/src/canvas/node_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// A unit square centered on its node.
class _Box extends CanvasDrawable {
  _Box(this.label);

  final String label;

  @override
  void writeRecords(
    QuadRecordList records,
    Matrix4 toLayer,
    Vector4 modulate,
  ) {}

  @override
  bool hitTest(Vector2 p) => p.x.abs() <= 0.5 && p.y.abs() <= 0.5;
}

Node2D _box(String label, double x, double y, {int z = 0}) =>
    Node2D(name: label, position: Vector2(x, y))
      ..zIndex = z
      ..addComponent(_Box(label));

const _view = ui.Size(400, 400);

// Where a point at (x, y) units lands with the default view: 100 logical
// pixels a unit, the origin at the center, y up.
ui.Offset _screen(double x, double y) =>
    ui.Offset(200 + 100 * x, 200 - 100 * y);

List<String> _labels(List<CanvasHit> hits) => [
  for (final hit in hits) (hit.drawable as _Box).label,
];

void main() {
  late RenderScene renderScene;
  late Node root;

  setUp(() {
    renderScene = RenderScene();
    root = Node()..debugMountInto(renderScene);
  });

  List<String> pick(ui.Offset at, {bool Function(Node)? where}) =>
      _labels(pickCanvas(renderScene, at, _view, where: where));

  test('hits come topmost first, by z then tree order', () {
    root.addAll([
      _box('back', 0, 0, z: 2),
      _box('front', 0.3, 0, z: 3),
      _box('late', 0.2, 0.1),
    ]);
    expect(pick(_screen(0.2, 0)), ['front', 'back', 'late']);
    expect(pick(_screen(-0.4, 0)), ['back']);
    expect(pick(_screen(3, 3)), isEmpty);
    expect(
      (pickCanvas(renderScene, _screen(0.2, 0), _view, limit: 1)).length,
      1,
    );
  });

  test('layers pick in reverse draw order around the implicit layer', () {
    root.addAll([
      _box('implicit', 0, 0),
      Node2D()
        ..addComponent(CanvasLayer(layer: -1))
        ..add(_box('below', 0, 0)),
      Node2D()
        ..addComponent(CanvasLayer(layer: 1))
        ..add(_box('above', 0, 0)),
      Node2D()
        ..addComponent(CanvasLayer())
        ..add(_box('zero', 0, 0)),
    ]);
    expect(pick(_screen(0, 0)), ['above', 'zero', 'implicit', 'below']);
  });

  test('the point maps through the camera, follow factor and node', () {
    root.add(Node2D(position: Vector2(1, 0))..addComponent(Camera2D(zoom: 2)));
    // Turned a quarter, scaled by 2: covers x in [2, 4], y in [-1, 1].
    root.add(
      Node2D(position: Vector2(3, 0), rotation: math.pi / 2)
        ..scale2D = Vector2(2, 2)
        ..addComponent(_Box('turned')),
    );
    // A heads-up layer ignores the camera's position but not its zoom.
    root.add(
      Node2D()
        ..addComponent(CanvasLayer(followFactor: 0))
        ..add(_box('hud', -1, 0)),
    );
    // 200 logical pixels a unit around the camera at x = 1.
    ui.Offset at(double x, double y, {double follow = 1}) =>
        ui.Offset(200 + 200 * (x - follow), 200 - 200 * y);
    expect(pick(at(3.9, 0.9)), ['turned']);
    expect(pick(at(1.9, 0)), isEmpty);
    expect(pick(at(-1, 0, follow: 0)), ['hud']);
    final hit = pickCanvas(renderScene, at(3.5, 0), _view).single;
    // A quarter turn maps world +x to local -y.
    expect(hit.localPosition.x, closeTo(0, 1e-6));
    expect(hit.localPosition.y, closeTo(-0.25, 1e-6));
  });

  test('hidden, unraycastable and filtered nodes are skipped', () {
    root.addAll([
      _box('hidden', 0, 0, z: 3)..visible = false,
      _box('opaque', 0, 0, z: 2)..raycastable = false,
      _box('filtered', 0, 0, z: 1),
      _box('kept', 0, 0),
    ]);
    expect(pick(_screen(0, 0), where: (node) => node.name != 'filtered'), [
      'kept',
    ]);
  });
}
