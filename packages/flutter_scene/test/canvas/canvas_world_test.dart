// ignore_for_file: implementation_imports
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/canvas/canvas_pick.dart';
import 'package:flutter_scene/src/canvas/node_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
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

Node2D _box(String label, {double x = 0, double y = 0}) =>
    Node2D(name: label, position: Vector2(x, y))..addComponent(_Box(label));

// A node holding a world layer at [position], with one box at its origin.
Node _worldLayer(
  String label, {
  Vector3? position,
  int layer = 0,
  bool sceneReferred = false,
}) =>
    Node(
        name: label,
        localTransform: Matrix4.translation(position ?? Vector3.zero()),
      )
      ..addComponent(
        CanvasLayer(
          layer: layer,
          space: CanvasSpace.world,
          sceneReferred: sceneReferred,
        ),
      )
      ..add(_box(label));

// [m] applied to (x, y, 0, 1), divided through.
Vector2 _clip(Matrix4 m, double x, double y) {
  final v = m.transform(Vector4(x, y, 0, 1));
  return Vector2(v.x / v.w, v.y / v.w);
}

void main() {
  late RenderScene renderScene;
  late Node root;

  setUp(() {
    renderScene = RenderScene();
    root = Node()..debugMountInto(renderScene);
  });

  test('world and overlay content are told apart', () {
    final canvas = renderScene.canvas;
    expect(canvas.hasOverlayContent, isFalse);
    expect(canvas.hasWorldContent(sceneReferred: false), isFalse);

    final display = _worldLayer('display');
    root.add(display);
    expect(canvas.hasOverlayContent, isFalse);
    expect(canvas.hasWorldContent(sceneReferred: false), isTrue);
    expect(canvas.hasWorldContent(sceneReferred: true), isFalse);

    root.add(_worldLayer('scene', sceneReferred: true));
    expect(canvas.hasWorldContent(sceneReferred: true), isTrue);

    // Content under no layer joins the implicit overlay layer.
    root.add(_box('loose'));
    expect(canvas.hasOverlayContent, isTrue);

    // A hidden layer's content does not count.
    display.visible = false;
    expect(canvas.hasWorldContent(sceneReferred: false), isFalse);
  });

  test('world layers draw by layer, then farthest first, then mount order', () {
    root.addAll([
      _worldLayer('a', position: Vector3(0, 0, -5)),
      _worldLayer('b', position: Vector3(0, 0, -1)),
      _worldLayer('c', position: Vector3(3, 0, -5)),
      _worldLayer('d', position: Vector3(0, 0, 0), layer: -1),
      _worldLayer('e', position: Vector3(0, 0, -20), layer: 1),
      _worldLayer('f', position: Vector3(0, 0, -50), sceneReferred: true),
      Node()
        ..addComponent(CanvasLayer())
        ..add(_box('overlay')),
    ]);
    List<String> order({required bool sceneReferred}) => [
      for (final view in renderScene.canvas.worldLayersInDrawOrder(
        sceneReferred: sceneReferred,
        eye: Vector3(0, 0, 10),
        forward: Vector3(0, 0, -1),
      ))
        view.root.name,
    ];
    expect(order(sceneReferred: false), ['d', 'a', 'c', 'b', 'e']);
    expect(order(sceneReferred: true), ['f']);
  });

  test("through the 2D camera's 3D view a world layer lands where an "
      'overlay layer does', () {
    const size = ui.Size(400, 300);
    for (final follow in [1.0, 0.5, 0.0]) {
      renderScene = RenderScene();
      root = Node()..debugMountInto(renderScene);
      final camera2D = Camera2D(zoom: 1.25);
      final overlay = CanvasLayer(followFactor: follow);
      final world = CanvasLayer(followFactor: follow, space: CanvasSpace.world);
      root.addAll([
        Node2D(position: Vector2(1.5, -0.5))..addComponent(camera2D),
        Node2D(position: Vector2(0.3, 0.7), rotation: 0.4)
          ..addComponent(overlay)
          ..add(_box('overlay')),
        Node2D(position: Vector2(0.3, 0.7), rotation: 0.4)
          ..addComponent(world)
          ..add(_box('world')),
      ]);
      final views = renderScene.canvas.layersInDrawOrder();
      final flat = Matrix4.zero();
      final placed = Matrix4.zero();
      canvasViewTransform(
        flat,
        views.firstWhere((v) => v.layer == overlay),
        size,
      );
      canvasWorldTransform(
        placed,
        views.firstWhere((v) => v.layer == world),
        camera2D.camera.getViewTransform(size),
        viewportSize: size,
      );
      for (final (x, y) in [(0.0, 0.0), (1.0, -2.0), (-3.5, 0.25)]) {
        final a = _clip(flat, x, y);
        final b = _clip(placed, x, y);
        expect(b.x, closeTo(a.x, 1e-5), reason: 'x at ($x, $y), $follow');
        expect(b.y, closeTo(a.y, 1e-5), reason: 'y at ($x, $y), $follow');
      }
    }
  });

  test('a world layer picks through a perspective camera', () {
    const size = ui.Size(400, 300);
    final camera = PerspectiveCamera(
      position: Vector3(1, 2, 6),
      target: Vector3(0, 0, 0),
    );
    // A layer plane turned away from the camera, its box off center.
    final layer =
        Node(
            localTransform: Matrix4.translation(Vector3(0.2, -0.1, -1))
              ..rotateY(0.6),
          )
          ..addComponent(CanvasLayer(space: CanvasSpace.world))
          ..add(_box('world', x: 0.5, y: 0.2));
    root.add(layer);

    // Where a point of the layer's plane lands on screen.
    ui.Offset screenOf(double x, double y) {
      final clip = _clip(
        camera.getViewTransform(size) * layer.globalTransform,
        x,
        y,
      );
      return ui.Offset(
        (clip.x + 1) / 2 * size.width,
        (1 - clip.y) / 2 * size.height,
      );
    }

    final hits = pickCanvas(
      renderScene,
      screenOf(0.6, 0.1),
      size,
      camera: camera,
    );
    expect(hits, hasLength(1));
    expect(hits.single.localPosition.x, closeTo(0.1, 1e-6));
    expect(hits.single.localPosition.y, closeTo(-0.1, 1e-6));
    expect(hits.single.layerPosition.x, closeTo(0.6, 1e-6));
    expect(
      pickCanvas(renderScene, screenOf(1.2, 0.2), size, camera: camera),
      isEmpty,
    );
    // Without a camera there is nothing to see a world layer through.
    expect(pickCanvas(renderScene, screenOf(0.6, 0.1), size), isEmpty);

    // An overlay box over the same pixel is on top.
    final overlayPoint = screenOf(0.6, 0.1);
    root.add(
      _box(
        'overlay',
        x: (overlayPoint.dx - 200) / 100,
        y: (150 - overlayPoint.dy) / 100,
      ),
    );
    expect(
      [
        for (final hit in pickCanvas(
          renderScene,
          overlayPoint,
          size,
          camera: camera,
        ))
          (hit.drawable as _Box).label,
      ],
      ['overlay', 'world'],
    );
  });
}
