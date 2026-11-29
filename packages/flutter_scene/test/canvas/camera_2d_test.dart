// ignore_for_file: implementation_imports
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene/src/canvas/canvas_layer.dart';
import 'package:flutter_scene/src/canvas/canvas_order.dart';
import 'package:flutter_scene/src/canvas/node_2d.dart';
import 'package:flutter_scene/src/canvas/quad_records.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _Dot extends CanvasDrawable {
  @override
  void writeRecords(
    QuadRecordList records,
    Matrix4 toLayer,
    Vector4 modulate,
  ) {}
}

// The clip position (x, y) of a point through a view-projection.
Vector2 _clip(Matrix4 m, double x, double y, double z) {
  final v = m.transform(Vector4(x, y, z, 1));
  return Vector2(v.x / v.w, v.y / v.w);
}

void main() {
  late RenderScene renderScene;
  late Node root;

  setUp(() {
    renderScene = RenderScene();
    root = Node()..debugMountInto(renderScene);
  });

  // The implicit layer's 2D view of [camera] in a view of [size].
  Matrix4 view2D(Camera2D camera, ui.Size size) {
    root.add(Node2D()..addComponent(_Dot()));
    final view = renderScene.canvas.layersInDrawOrder().single;
    expect(view.camera, same(camera));
    final out = Matrix4.zero();
    canvasViewTransform(out, view, size);
    return out;
  }

  test('3D points on the plane draw where 2D content does', () {
    for (final (center, zoom, ppu, size) in [
      (Vector2(0, 0), 1.0, null, const ui.Size(400, 300)),
      (Vector2(3.5, -1.25), 1.75, 64.0, const ui.Size(390, 844)),
      (Vector2(-120, 40), 0.3, 16.0, const ui.Size(1280, 720)),
    ]) {
      renderScene = RenderScene();
      root = Node()..debugMountInto(renderScene);
      final camera2D = Camera2D(zoom: zoom, pixelsPerUnit: ppu);
      root.add(Node2D(position: center)..addComponent(camera2D));
      final flat = view2D(camera2D, size);
      final threeD = camera2D.camera.getViewTransform(size);
      for (final (x, y) in [(0.0, 0.0), (1.0, 2.0), (-7.5, 0.25)]) {
        final px = center.x + x, py = center.y + y;
        final a = _clip(flat, px, py, 0);
        final b = _clip(threeD, px, py, 0);
        expect(b.x, closeTo(a.x, 1e-5), reason: 'x at ($px, $py)');
        expect(b.y, closeTo(a.y, 1e-5), reason: 'y at ($px, $py)');
        // Off the plane, an orthographic view keeps the same spot.
        final c = _clip(threeD, px, py, 3);
        expect(c.x, closeTo(a.x, 1e-5));
        expect(c.y, closeTo(a.y, 1e-5));
      }
    }
  });

  test('looks down -z with +x right, between its eye and far', () {
    final camera2D = Camera2D(eyeDistance: 4, far: 50);
    root.add(Node2D(position: Vector2(2, 1))..addComponent(camera2D));
    final camera = camera2D.camera;
    expect(camera.position, Vector3(2, 1, 4));
    expect(camera.forward, Vector3(0, 0, -1));
    expect(camera.right.x, closeTo(1, 1e-9));
    final projection = camera.projection as OrthographicProjection;
    expect(projection.near, 0);
    expect(projection.far, 50);

    // Clip depth runs 0 at the eye to 1 at far.
    const size = ui.Size(200, 100);
    final viewProjection = camera.getViewTransform(size);
    double depth(double z) {
      final v = viewProjection.transform(Vector4(2, 1, z, 1));
      return v.z / v.w;
    }

    expect(depth(4), closeTo(0, 1e-6));
    expect(depth(0), closeTo(4 / 50, 1e-6));
    expect(depth(-46), closeTo(1, 1e-6));

    // A ray through a pixel meets the plane where that pixel's 2D content
    // sits: 100 logical pixels a unit, y up.
    final ray = camera.screenPointToRay(const ui.Offset(150, 20), size);
    final t = -ray.origin.z / ray.direction.z;
    final hit = ray.at(t);
    expect(hit.x, closeTo(2.5, 1e-6));
    expect(hit.y, closeTo(1.3, 1e-6));
  });

  test('tracks the camera node, zoom and pixels per unit live', () {
    final camera2D = Camera2D();
    final node = Node2D()..addComponent(camera2D);
    root.add(node);
    final camera = camera2D.camera;
    const size = ui.Size(100, 100);
    node.position2D = Vector2(5, 6);
    camera2D
      ..zoom = 2
      ..pixelsPerUnit = 10;
    expect(camera.position.xy, Vector2(5, 6));
    // 10 pixels a unit at zoom 2 across 100 pixels shows 5 units.
    expect(_clip(camera.getViewTransform(size), 7.5, 6, 0).x, closeTo(1, 1e-6));
    expect(identical(camera2D.camera, camera), isTrue);
  });

  test('is the scene camera when no 3D camera claims it', () {
    expect(renderScene.primaryCamera, isNull);
    final camera2D = Camera2D();
    final holder = Node2D()..addComponent(camera2D);
    root.add(holder);
    expect(renderScene.primaryCamera, same(camera2D.camera));

    camera2D.current = false;
    expect(renderScene.primaryCamera, isNull);
    camera2D.current = true;

    final component = CameraComponent();
    final cameraNode = Node()..addComponent(component);
    root.add(cameraNode);
    expect(renderScene.primaryCamera, same(component.toCamera()));
    root.remove(cameraNode);
    expect(renderScene.primaryCamera, same(camera2D.camera));

    final override = PerspectiveCamera();
    renderScene.cameraOverride = override;
    expect(renderScene.primaryCamera, same(override));
    renderScene.cameraOverride = null;

    root.remove(holder);
    expect(renderScene.primaryCamera, isNull);
  });
}
