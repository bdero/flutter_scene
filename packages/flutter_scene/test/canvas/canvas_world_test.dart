// ignore_for_file: implementation_imports
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/canvas/canvas_encoder.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart';
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:scene_world_3d/src/canvas/canvas_pick.dart';
import 'package:scene_world_3d/src/canvas/node_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:scene_world_3d/src/render/canvas_world_encoding.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/canvas/canvas_types.dart';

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

// A solid quad from (left, bottom) to (right, top) in its node's space.
class _Solid extends CanvasDrawable {
  _Solid(this.left, this.bottom, this.right, this.top);

  final double left, bottom, right, top;

  @override
  void writeRecords(QuadRecordList records, Matrix4 toLayer, Vector4 modulate) {
    final m = toLayer.storage;
    records.add(
      texture: null,
      filter: CanvasFilter.linear,
      blendMode: BlendMode2D.srcOver,
      hasScissor: false,
      axX: m[0] * (right - left),
      axY: m[1] * (right - left),
      ayX: m[4] * (top - bottom),
      ayY: m[5] * (top - bottom),
      originX: m[0] * left + m[4] * bottom + m[12],
      originY: m[1] * left + m[5] * bottom + m[13],
      u0: 0,
      v0: 0,
      u1: 1,
      v1: 1,
      r: 1,
      g: 1,
      b: 1,
      a: 1,
      flags: kQuadFlagSolid,
    );
  }
}

Node2D _box(String label, {double x = 0, double y = 0}) =>
    Node2D(name: label, position: Vector2(x, y))..addComponent(_Box(label));

// A node holding a world layer at [position], with one box at its origin.
Node _worldLayer(
  String label, {
  Vector3? position,
  int layer = 0,
  bool sceneReferred = false,
  AlphaMode alphaMode = AlphaMode.blend,
  bool depthTest = true,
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
          alphaMode: alphaMode,
          depthTest: depthTest,
        ),
      )
      ..add(_box(label));

// The unit vector octahedral encoding [e] stands for.
Vector3 _octDecode(double x, double y) {
  final n = Vector3(x, y, 1 - x.abs() - y.abs());
  if (n.z < 0) {
    n.setValues(
      (1 - y.abs()) * (x >= 0 ? 1 : -1),
      (1 - x.abs()) * (y >= 0 ? 1 : -1),
      n.z,
    );
  }
  return n..normalize();
}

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
    const size = Size2D(400, 300);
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
    const size = Size2D(400, 300);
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
    Vector2 screenOf(double x, double y) {
      final clip = _clip(
        camera.getViewTransform(size) * layer.globalTransform,
        x,
        y,
      );
      return Vector2(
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
        x: (overlayPoint.x - 200) / 100,
        y: (150 - overlayPoint.y) / 100,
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

  test('cut out world layers are told apart from blended ones', () {
    final canvas = renderScene.canvas;
    root.addAll([
      _worldLayer('blend', position: Vector3(0, 0, -1)),
      _worldLayer('mask', alphaMode: AlphaMode.mask),
      _worldLayer(
        'opaque',
        position: Vector3(0, 0, -3),
        alphaMode: AlphaMode.opaque,
      ),
      _worldLayer('scene', sceneReferred: true, alphaMode: AlphaMode.mask),
      Node()
        ..addComponent(CanvasLayer(alphaMode: AlphaMode.mask))
        ..add(_box('overlay')),
    ]);
    expect(canvas.hasWorldContent(sceneReferred: false, cutout: true), isTrue);
    expect(canvas.hasWorldContent(sceneReferred: false, cutout: false), isTrue);
    expect(canvas.hasWorldContent(sceneReferred: true, cutout: true), isTrue);
    expect(canvas.hasWorldContent(sceneReferred: true, cutout: false), isFalse);

    List<String> order({required bool cutout}) => [
      for (final view in canvas.worldLayersInDrawOrder(
        sceneReferred: false,
        cutout: cutout,
        eye: Vector3(0, 0, 10),
        forward: Vector3(0, 0, -1),
      ))
        '${view.root.name} ${view.alphaCutoff}',
    ];
    expect(order(cutout: false), ['blend null']);
    expect(order(cutout: true), ['opaque 0.0', 'mask 0.5']);
    // An overlay layer blends whatever its alpha mode.
    expect(
      canvas.layersInDrawOrder().where((v) => v.space == CanvasSpace.overlay),
      everyElement(
        isA<CanvasLayerView>().having((v) => v.alphaCutoff, 'cutoff', isNull),
      ),
    );
  });

  test('the depth plane maps a layer point to planar view depth and faces '
      'the eye', () {
    final eye = Vector3(1, 2, 6);
    final forward = (Vector3(0, 0, -1) - eye)..normalize();
    final right = forward.cross(Vector3(0, 1, 0))..normalize();
    final up = right.cross(forward)..normalize();
    final draw = CanvasWorldDraw();
    for (final turn in [0.6, 2.9, -1.2]) {
      final layerToWorld = Matrix4.translation(Vector3(0.2, -0.1, -1))
        ..rotateY(turn)
        ..rotateX(0.3)
        ..scaleByDouble(2, 0.5, 1, 1);
      for (final orthographic in [false, true]) {
        canvasWorldDepthPlane(
          draw,
          layerToWorld,
          eye: eye,
          forward: forward,
          right: right,
          up: up,
          orthographic: orthographic,
        );
        for (final (x, y) in [(0.0, 0.0), (1.5, -2.0), (-3.0, 0.7)]) {
          final world = layerToWorld.transform3(Vector3(x, y, 0));
          expect(
            draw.depthRow.dot(Vector4(x, y, 0, 1)),
            closeTo((world - eye).dot(forward), 1e-5),
            reason: 'depth at ($x, $y), turn $turn',
          );
        }
        expect(draw.depthNormal.z, 1.0);
        final n = _octDecode(draw.depthNormal.x, draw.depthNormal.y);
        final plane =
            layerToWorld.getColumn(0).xyz.cross(layerToWorld.getColumn(1).xyz)
              ..normalize();
        final viewPlane = Vector3(
          plane.dot(right),
          plane.dot(up),
          plane.dot(forward),
        );
        expect(n.dot(viewPlane).abs(), closeTo(1, 1e-5), reason: '$turn');
        final toEye = orthographic
            ? -forward
            : eye - layerToWorld.getTranslation();
        final worldNormal = right * n.x + up * n.y + forward * n.z;
        expect(worldNormal.dot(toEye), greaterThan(0), reason: '$turn');
      }
    }
  });

  test('a cut out layer picks before blended layers behind it', () {
    const size = Size2D(400, 300);
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 10),
      target: Vector3(0, 0, 0),
    );
    root.addAll([
      _worldLayer('far', position: Vector3(0, 0, -5)),
      _worldLayer(
        'cut',
        position: Vector3(0, 0, -2),
        alphaMode: AlphaMode.mask,
      ),
      _worldLayer('near', position: Vector3(0, 0, 0)),
      _worldLayer(
        'cut nearest',
        position: Vector3(0, 0, 1),
        alphaMode: AlphaMode.mask,
        sceneReferred: true,
      ),
      _worldLayer('through', position: Vector3(0, 0, -8), depthTest: false),
    ]);
    expect(
      [
        for (final hit in pickCanvas(
          renderScene,
          Vector2(200, 150),
          size,
          camera: camera,
        ))
          (hit.drawable as _Box).label,
      ],
      ['through', 'cut nearest', 'near', 'cut', 'far'],
    );
  });

  test('world canvas content bounds the near plane', () {
    final eye = Vector3(0, 0, 10);
    final forward = Vector3(0, 0, -1);
    ({double depth, Node? node}) nearest() => nearestCanvasWorldDepth(
      renderScene,
      eye: eye,
      forward: forward,
      viewportSize: const Size2D(400, 300),
    );
    expect(nearest().depth, double.infinity);

    // A quad two units tall, its plane tipped back by 30 degrees about x,
    // so its bottom edge leans toward the eye.
    final tipped =
        Node(
            localTransform: Matrix4.translation(Vector3(1, 0, -2))
              ..rotateX(-0.5236),
          )
          ..addComponent(CanvasLayer(space: CanvasSpace.world))
          ..add(Node2D()..addComponent(_Solid(-1, -1, 3, 1)));
    root.add(tipped);
    // Overlay content does not count.
    root.add(Node2D()..addComponent(_Solid(-1, -1, 1, 1)));
    final found = nearest();
    expect(found.node, same(tipped));
    // The bottom edge sits sin(30 degrees) nearer than the layer's origin.
    expect(found.depth, closeTo(12 - 0.5, 1e-4));
  });

  test('a billboard layer turns to the camera, keeping its place and size', () {
    const size = Size2D(400, 300);
    final camera = PerspectiveCamera(
      position: Vector3(3, 2, 6),
      target: Vector3(0, 0.5, 0),
    );
    final layerNode = Node(
      localTransform: Matrix4.translation(Vector3(0.5, 0.5, -1))
        ..rotateY(1.1)
        ..scaleByDouble(2, 2, 2, 1),
    );
    final layer = CanvasLayer(
      space: CanvasSpace.world,
      billboard: CanvasBillboard.view,
    );
    root.add(
      layerNode
        ..addComponent(layer)
        ..add(_box('b')),
    );
    CanvasLayerView view() => renderScene.canvas.layersInDrawOrder().firstWhere(
      (v) => v.layer == layer,
    );
    final out = Matrix4.zero();
    final viewProjection = camera.getViewTransform(size);
    canvasWorldTransform(
      out,
      view(),
      viewProjection,
      viewportSize: size,
      camera: camera,
    );
    // Facing the view square on: a step along the layer's x goes straight
    // right on screen, a step along y straight up, both 2 units long.
    final origin = _clip(out, 0, 0);
    final right = _clip(out, 1, 0);
    final upward = _clip(out, 0, 1);
    expect(right.y, closeTo(origin.y, 1e-5));
    expect(right.x, greaterThan(origin.x));
    expect(upward.x, closeTo(origin.x, 1e-5));
    expect(upward.y, greaterThan(origin.y));
    final world = Matrix4.zero();
    canvasLayerToWorld(world, view(), viewportSize: size, camera: camera);
    expect(world.getTranslation(), Vector3(0.5, 0.5, -1));
    expect(world.getColumn(0).xyz.length, closeTo(2, 1e-5));
    expect(world.getColumn(1).xyz.dot(camera.forward), closeTo(0, 1e-5));

    // Upright, y stays world up and the face turns toward the eye.
    layer.billboard = CanvasBillboard.upright;
    canvasLayerToWorld(world, view(), viewportSize: size, camera: camera);
    final y = world.getColumn(1).xyz..normalize();
    final z = world.getColumn(2).xyz..normalize();
    expect(y, Vector3(0, 1, 0));
    final toEye = camera.position - world.getTranslation()
      ..y = 0
      ..normalize();
    expect(z.dot(toEye), closeTo(1, 1e-5));

    // Without a camera, it keeps its node's own placement.
    canvasLayerToWorld(world, view(), viewportSize: size);
    expect(world, layerNode.globalTransform);
  });
}
