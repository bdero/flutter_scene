// Covers the viewer's logic with no widget over it, as the page's viewer
// element drives it.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/viewer/model_viewer_binding.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support.dart';

ModelViewerBinding _framed([ModelView view = const ModelView()]) {
  final viewer = ModelViewerBinding()
    ..resize(const Size2D(400, 300))
    ..model = buildFakeModel(size: Vector3.all(2));
  return viewer..frame(view);
}

void main() {
  test('frames the model at the view given', () {
    final viewer = _framed(const ModelView(azimuth: 0.5, polar: 0.2));
    expect(viewer.view.azimuth, 0.5);
    expect(viewer.view.polar, 0.2);
    expect(viewer.view.distance, viewer.framing!.distance);
    expect(viewer.view.target, Vector3.zero());
    expect(viewer.projection.near, viewer.framing!.near);
  });

  test('a resize keeps the zoom as a share of the framed distance', () {
    final viewer = _framed();
    final framed = viewer.framing!.distance;
    viewer.orbit.jumpTo(distance: framed * 1.5);
    expect(viewer.resize(const Size2D(100, 300)), isTrue);
    expect(viewer.framing!.distance, greaterThan(framed));
    expect(
      viewer.orbit.distance,
      closeTo(viewer.framing!.distance * 1.5, 1e-9),
    );
    expect(viewer.resize(const Size2D(100, 300)), isFalse);
  });

  test('a view with its own lens eases to it', () {
    final viewer = _framed();
    viewer.animateTo(const ModelView(fovRadiansY: math.pi / 3));
    expect(viewer.isLensSettled, isFalse);
    var ticks = 0;
    while (viewer.tick(1 / 60)) {
      expect(++ticks, lessThan(600));
    }
    expect(viewer.projection.fovRadiansY, math.pi / 3);
  });

  test('places a point on the model in the view', () {
    final viewer = _framed(const ModelView(azimuth: 0, polar: 0));
    viewer.cameraNode.lookAtFrom(
      Vector3(0, 0, viewer.orbit.distance),
      Vector3.zero(),
    );
    final front = viewer.place(Vector3(0, 0, 1), normal: Vector3(0, 0, 1));
    expect(front.position!.x, closeTo(200, 1e-3));
    expect(front.position!.y, closeTo(150, 1e-3));
    final back = viewer.place(Vector3(0, 0, -1), normal: Vector3(0, 0, -1));
    expect(back.isVisible, isFalse);
  });

  test('a new model drops the old framing', () {
    final viewer = _framed()..model = buildFakeModel(size: Vector3.all(4));
    expect(viewer.framing, isNull);
    viewer.frame(const ModelView());
    expect(viewer.framing!.radius, closeTo(math.sqrt(12), 1e-6));
  });
}
