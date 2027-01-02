// Covers where a world point sits in a view, hiding behind the camera and
// outside the view, and the facing fade.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene3d/src/view/view_placement.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

const _viewSize = Size2D(400, 300);

void main() {
  group('ViewPlacement.facingOpacity', () {
    test('is one facing the camera and zero facing away', () {
      expect(ViewPlacement.facingOpacity(1.0), 1.0);
      expect(ViewPlacement.facingOpacity(0.5), 1.0);
      expect(ViewPlacement.facingOpacity(-0.5), 0.0);
      expect(ViewPlacement.facingOpacity(-1.0), 0.0);
    });

    test('steps smoothly across a short band around edge-on', () {
      expect(ViewPlacement.facingBand, 0.1);
      expect(ViewPlacement.facingOpacity(0.1), 1.0);
      expect(ViewPlacement.facingOpacity(-0.1), 0.0);
      expect(ViewPlacement.facingOpacity(0.0), closeTo(0.5, 1e-12));
      // Smoothstep of three quarters and of one quarter.
      expect(ViewPlacement.facingOpacity(0.05), closeTo(0.84375, 1e-12));
      expect(ViewPlacement.facingOpacity(-0.05), closeTo(0.15625, 1e-12));
      var previous = 0.0;
      for (var facing = -0.1; facing <= 0.1; facing += 0.01) {
        final opacity = ViewPlacement.facingOpacity(facing);
        expect(opacity, greaterThanOrEqualTo(previous));
        previous = opacity;
      }
    });
  });

  group('ViewPlacement.project', () {
    // On +Z looking at the origin, as the viewer's front view does.
    final camera = PerspectiveCamera(
      position: Vector3(0, 0, 5),
      target: Vector3.zero(),
      fovRadiansY: math.pi / 3,
    );

    ViewPlacement place(Vector3 position, {Vector3? normal}) =>
        ViewPlacement.project(
          camera: camera,
          viewSize: _viewSize,
          worldPosition: position,
          worldNormal: normal,
        );

    test('puts the target at the center of the view', () {
      final placement = place(Vector3.zero());
      expect(placement.isVisible, isTrue);
      expect(placement.opacity, 1.0);
      expect(placement.position!.x, closeTo(200, 1e-3));
      expect(placement.position!.y, closeTo(150, 1e-3));
    });

    test('maps world right and up to screen right and up', () {
      final right = place(Vector3(1, 0, 0)).position!;
      final up = place(Vector3(0, 1, 0)).position!;
      // One unit at distance 5 under a 60 degree lens, in a 300 pixel view.
      final pixels = 150 / (5 * math.tan(math.pi / 6));
      expect(right.x, closeTo(200 + pixels, 1e-2));
      expect(right.y, closeTo(150, 1e-3));
      expect(up.x, closeTo(200, 1e-3));
      expect(up.y, closeTo(150 - pixels, 1e-2));
    });

    test('hides a point behind the camera', () {
      expect(place(Vector3(0, 0, 6)).isVisible, isFalse);
      expect(place(Vector3(0, 0, 6)).position, isNull);
      expect(place(Vector3(0, 0, 5)).isVisible, isFalse);
      expect(place(Vector3(0.3, 0.2, 40)), ViewPlacement.hidden);
    });

    test('hides a point outside the view', () {
      expect(place(Vector3(50, 0, 0)).isVisible, isFalse);
      expect(place(Vector3(-50, 0, 0)).isVisible, isFalse);
      expect(place(Vector3(0, 50, 0)).isVisible, isFalse);
      expect(place(Vector3(0, -50, 0)).isVisible, isFalse);
    });

    test('fades by the angle between the normal and the eye', () {
      expect(place(Vector3.zero(), normal: Vector3(0, 0, 1)).opacity, 1.0);
      // Edge-on is half way through the band.
      final edgeOn = place(Vector3.zero(), normal: Vector3(1, 0, 0));
      expect(edgeOn.opacity, closeTo(0.5, 1e-9));
      expect(edgeOn.isVisible, isTrue);
      // Turned away, it is gone.
      final away = place(Vector3.zero(), normal: Vector3(0, 0, -1));
      expect(away.isVisible, isFalse);
      // Just inside the band.
      final angle = math.acos(0.05);
      final grazing = place(
        Vector3.zero(),
        normal: Vector3(math.sin(angle), 0, math.cos(angle)),
      );
      expect(grazing.opacity, closeTo(0.84375, 1e-4));
    });

    test('the normal need not be unit length', () {
      final placement = place(Vector3.zero(), normal: Vector3(0, 0, 25));
      expect(placement.opacity, 1.0);
    });

    test('an empty view hides everything', () {
      final placement = ViewPlacement.project(
        camera: camera,
        viewSize: Size2D.zero,
        worldPosition: Vector3.zero(),
      );
      expect(placement.isVisible, isFalse);
    });
  });
}
