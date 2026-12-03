// ignore_for_file: implementation_imports
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:scene_world_3d/src/canvas/canvas_layer.dart';
import 'package:scene_world_3d/src/canvas/canvas_order.dart';
import 'package:scene_world_3d/src/canvas/node_2d.dart';
import 'package:scene_world_3d/src/canvas/quad_records.dart';
import 'package:scene_world_3d/src/render/render_scene.dart';
import 'package:scene_world_3d/src/render/viewport_camera.dart';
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

  group('pixel snapping', () {
    // Views as (logical size, target size): device pixel ratios 2 and 3, and
    // a quarter-resolution target for pixel art.
    const views = [
      (ui.Size(400, 300), ui.Size(800, 600)),
      (ui.Size(390, 844), ui.Size(1170, 2532)),
      (ui.Size(1280, 720), ui.Size(320, 180)),
      (ui.Size(401, 299), ui.Size(401, 299)),
    ];

    test('puts the world origin on a pixel corner, in 2D and 3D alike', () {
      for (final (zoom, ppu) in [(1.0, null), (3.0, 16.0), (0.7, 64.0)]) {
        for (final (viewport, target) in views) {
          renderScene = RenderScene();
          root = Node()..debugMountInto(renderScene);
          final camera2D = Camera2D(
            zoom: zoom,
            pixelsPerUnit: ppu,
            pixelSnap: true,
          );
          final center = Vector2(3.4567, -1.2345);
          root.add(Node2D(position: center)..addComponent(camera2D));
          final snapped = camera2D.viewCenter(viewport, target);
          final perUnit = camera2D.effectivePixelsPerUnit * zoom;
          final pixelX = perUnit * target.width / viewport.width;
          final pixelY = perUnit * target.height / viewport.height;
          // Within half a pixel of where it was.
          expect((snapped.x - center.x).abs() * pixelX, lessThanOrEqualTo(0.5));
          expect((snapped.y - center.y).abs() * pixelY, lessThanOrEqualTo(0.5));

          // The 2D view and the snapped 3D view put every point in the same
          // place, with the origin on a pixel corner.
          root.add(Node2D()..addComponent(_Dot()));
          final view = renderScene.canvas.layersInDrawOrder().single;
          final flat = Matrix4.zero();
          canvasViewTransform(flat, view, viewport, targetSize: target);
          final bound = ViewportBoundCamera(
            camera2D.camera,
            viewport,
            targetSize: target,
          );
          expect(bound.snapsToPixels, isTrue);
          final threeD = bound.getViewTransform(viewport);
          for (final (x, y) in [(0.0, 0.0), (1.25, -2.0), (40.0, 7.5)]) {
            final a = _clip(flat, x, y, 0);
            final b = _clip(threeD, x, y, 0);
            expect(b.x, closeTo(a.x, 1e-5));
            expect(b.y, closeTo(a.y, 1e-5));
          }
          // Matrices store float32, so a pixel far from the center is good
          // to about 1e-5 of a pixel.
          final origin = _clip(flat, 0, 0, 0);
          final column = (origin.x * 0.5 + 0.5) * target.width;
          final row = (origin.y * 0.5 + 0.5) * target.height;
          expect(column, closeTo(column.roundToDouble(), 1e-3));
          expect(row, closeTo(row.roundToDouble(), 1e-3));
        }
      }
    });

    test('moves the view in whole pixels', () {
      const viewport = ui.Size(400, 300);
      const target = ui.Size(800, 600);
      final camera2D = Camera2D(pixelsPerUnit: 16, zoom: 2, pixelSnap: true);
      final node = Node2D()..addComponent(camera2D);
      root.add(node);
      // 64 target pixels a unit, stepped a fifth of a pixel at a time.
      Vector2? previous;
      for (var i = 0; i < 20; i++) {
        node.position2D = Vector2(i / 320, -i / 320);
        final snapped = camera2D.viewCenter(viewport, target);
        if (previous != null) {
          final step = (snapped - previous) * 64;
          expect(step.x, anyOf(closeTo(0, 1e-9), closeTo(1, 1e-9)));
          expect(step.y, anyOf(closeTo(0, 1e-9), closeTo(-1, 1e-9)));
        }
        previous = snapped;
      }
    });

    test('leaves the view alone when off or without a target', () {
      const viewport = ui.Size(400, 300);
      const target = ui.Size(800, 600);
      final camera2D = Camera2D();
      root.add(Node2D(position: Vector2(0.123, 0.456))..addComponent(camera2D));
      expect(camera2D.viewCenter(viewport, target), Vector2(0.123, 0.456));
      camera2D.pixelSnap = true;
      expect(camera2D.viewCenter(viewport, null), Vector2(0.123, 0.456));
      final bound = ViewportBoundCamera(camera2D.camera, viewport);
      expect(bound.snapsToPixels, isFalse);
      expect(bound.position, camera2D.camera.position);
      // Only a camera that snaps is snapped.
      final perspective = ViewportBoundCamera(
        PerspectiveCamera(),
        viewport,
        targetSize: target,
      );
      expect(perspective.snapsToPixels, isFalse);
    });
  });

  group('rotation', () {
    test('turns the 2D and 3D views alike, not a layer that stays put', () {
      const size = ui.Size(400, 300);
      final camera2D = Camera2D(zoom: 1.5, followsRotation: true);
      root.add(
        Node2D(position: Vector2(2, -1), rotation: 0.6)..addComponent(camera2D),
      );
      final flat = view2D(camera2D, size);
      final threeD = camera2D.camera.getViewTransform(size);
      for (final (x, y) in [(2.0, -1.0), (3.0, -1.0), (0.5, 4.0)]) {
        final a = _clip(flat, x, y, 0);
        final b = _clip(threeD, x, y, 0);
        expect(b.x, closeTo(a.x, 1e-5), reason: '($x, $y)');
        expect(b.y, closeTo(a.y, 1e-5), reason: '($x, $y)');
      }
      // A step along the camera's own x axis goes straight right on screen.
      final right = _clip(flat, 2 + math.cos(0.6), -1 + math.sin(0.6), 0);
      expect(right.y, closeTo(0, 1e-5));
      expect(right.x, greaterThan(0));
      expect(camera2D.viewRotation, closeTo(0.6, 1e-6));

      // A heads-up layer does not turn.
      final hud = CanvasLayer(followFactor: 0);
      root.add(
        Node2D()
          ..addComponent(hud)
          ..add(Node2D()..addComponent(_Dot())),
      );
      final view = renderScene.canvas.layersInDrawOrder().firstWhere(
        (v) => v.layer == hud,
      );
      final out = Matrix4.zero();
      canvasViewTransform(out, view, size);
      expect(_clip(out, 1, 0, 0).y, closeTo(0, 1e-9));
    });

    test('is ignored unless asked for, and stops snapping', () {
      final camera2D = Camera2D(pixelSnap: true);
      final node = Node2D(position: Vector2(0.123, 0.456), rotation: 0.3)
        ..addComponent(camera2D);
      root.add(node);
      expect(camera2D.viewRotation, 0);
      expect(camera2D.camera.up, Vector3(0, 1, 0));
      const size = ui.Size(400, 300);
      expect(camera2D.viewCenter(size, size), isNot(camera2D.center));
      camera2D.followsRotation = true;
      expect(camera2D.viewCenter(size, size), camera2D.center);
    });
  });

  test('a subpixel-scrolling camera reports what its snap took off', () {
    const viewport = ui.Size(402, 302);
    const target = ui.Size(102, 77);
    final camera2D = Camera2D(pixelSnap: true, pixelsPerUnit: 16, zoom: 1.3);
    final node = Node2D(position: Vector2(0.37, -1.91))..addComponent(camera2D);
    root.add(node);
    expect(subpixelScrollOf(camera2D.camera, viewport, target), isNull);
    camera2D.subpixelScroll = true;
    for (final x in [0.37, 0.41, 0.52, 3.333]) {
      node.position2D = Vector2(x, -1.91);
      final offset = subpixelScrollOf(camera2D.camera, viewport, target)!;
      expect(offset.dx.abs(), lessThanOrEqualTo(0.5 + 1e-9));
      expect(offset.dy.abs(), lessThanOrEqualTo(0.5 + 1e-9));
      // The snapped center plus the offset is the camera's own.
      final snapped = camera2D.viewCenter(viewport, target);
      final scale = 16 * 1.3 * target.width / viewport.width;
      expect(snapped.x + offset.dx / scale, closeTo(x, 1e-5));
    }
    // Not for a camera that is no Camera2D.
    expect(subpixelScrollOf(PerspectiveCamera(), viewport, target), isNull);
  });
}
