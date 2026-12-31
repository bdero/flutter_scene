// Covers the viewer's framing math. The model's bounding sphere fits inside
// the frustum at any orbit angle, lens and aspect ratio, and the zoom limits
// and clip planes hold it.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_framing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import 'support.dart';

Aabb3 _box(Vector3 size, [Vector3? center]) {
  final middle = center ?? Vector3.zero();
  return Aabb3.minMax(middle - size * 0.5, middle + size * 0.5);
}

// The signed distance from [point] to each side of the view's frustum,
// positive inside, for an eye at [eye] looking at [target].
List<double> _sideClearances({
  required Vector3 eye,
  required Vector3 target,
  required Vector3 point,
  required double fovRadiansY,
  required double aspectRatio,
}) {
  final forward = (target - eye).normalized();
  final right = forward.cross(Vector3(0, 1, 0)).normalized();
  final up = right.cross(forward).normalized();
  final offset = point - eye;
  final depth = offset.dot(forward);
  final halfVertical = fovRadiansY / 2;
  final halfHorizontal = math.atan(math.tan(halfVertical) * aspectRatio);
  double clearance(double lateral, double halfAngle) =>
      depth * math.sin(halfAngle) - lateral.abs() * math.cos(halfAngle);
  return [
    clearance(offset.dot(right), halfHorizontal),
    clearance(offset.dot(up), halfVertical),
  ];
}

Vector3 _eye(Vector3 center, double azimuth, double polar, double distance) =>
    center +
    Vector3(
          math.sin(azimuth) * math.cos(polar),
          math.sin(polar),
          math.cos(azimuth) * math.cos(polar),
        ) *
        distance;

const double _fov = math.pi / 6;

void main() {
  final models = <String, Aabb3>{
    'a cube': _box(Vector3.all(2)),
    'a wide model': _box(Vector3(12, 1, 1.5)),
    'a tall model': _box(Vector3(0.6, 9, 0.8)),
    'a deep model': _box(Vector3(1, 1, 14)),
    'a tiny model': _box(Vector3(2e-3, 1e-3, 3e-3)),
    'a huge model off the origin': _box(
      Vector3(4000, 900, 2500),
      Vector3(1e4, -300, 7e3),
    ),
  };
  const aspectRatios = [0.25, 0.5, 1.0, 16 / 9, 3.5];
  const lenses = [0.3, math.pi / 6, math.pi / 3, 1.5];
  const orbits = [
    (0.0, 0.0),
    (math.pi / 4, math.pi / 9),
    (math.pi / 2, -0.6),
    (2.4, 1.2),
    (-1.1, 1.5),
  ];

  for (final entry in models.entries) {
    test('${entry.key} fits the frustum at every aspect ratio', () {
      final bounds = entry.value;
      for (final aspectRatio in aspectRatios) {
        for (final fov in lenses) {
          final framing = ModelFraming.fit(
            bounds,
            fovRadiansY: fov,
            aspectRatio: aspectRatio,
          );
          final reason = 'aspect $aspectRatio, fov $fov';
          expect(framing.center, bounds.center, reason: reason);
          expect(
            framing.radius,
            closeTo((bounds.max - bounds.min).length / 2, 1e-9),
            reason: reason,
          );
          var tightest = double.infinity;
          for (final (azimuth, polar) in orbits) {
            final clearances = _sideClearances(
              eye: _eye(framing.center, azimuth, polar, framing.distance),
              target: framing.center,
              point: framing.center,
              fovRadiansY: fov,
              aspectRatio: aspectRatio,
            );
            for (final clearance in clearances) {
              // The center clears every side by more than the radius, so
              // the whole sphere is inside.
              expect(clearance, greaterThan(framing.radius), reason: reason);
              tightest = math.min(tightest, clearance);
            }
          }
          // And by no more than the margin, so the model fills the view.
          expect(
            tightest,
            closeTo(
              framing.radius * ModelFraming.margin,
              framing.radius * 1e-6,
            ),
            reason: reason,
          );
        }
      }
    });
  }

  test('every corner of the box projects inside the view', () {
    for (final bounds in models.values) {
      for (final aspectRatio in aspectRatios) {
        final framing = ModelFraming.fit(
          bounds,
          fovRadiansY: _fov,
          aspectRatio: aspectRatio,
        );
        final size = Size2D(aspectRatio * 400, 400);
        for (final (azimuth, polar) in orbits) {
          final camera = PerspectiveCamera(
            fovRadiansY: _fov,
            position: _eye(framing.center, azimuth, polar, framing.distance),
            target: framing.center,
            fovNear: framing.near,
            fovFar: framing.far,
          );
          for (var corner = 0; corner < 8; corner++) {
            final point = Vector3(
              corner & 1 == 0 ? bounds.min.x : bounds.max.x,
              corner & 2 == 0 ? bounds.min.y : bounds.max.y,
              corner & 4 == 0 ? bounds.min.z : bounds.max.z,
            );
            final screen = camera.worldToScreen(point, size)!;
            expect(screen.x, inInclusiveRange(0.0, size.width));
            expect(screen.y, inInclusiveRange(0.0, size.height));
          }
        }
      }
    }
  });

  test('a narrow view frames from farther than a wide one', () {
    final bounds = _box(Vector3(12, 1, 1.5));
    double distance(double aspectRatio) => ModelFraming.fit(
      bounds,
      fovRadiansY: math.pi / 6,
      aspectRatio: aspectRatio,
    ).distance;
    // Wider than square, the vertical field of view decides.
    expect(distance(1.0), distance(2.5));
    expect(distance(0.5), greaterThan(distance(1.0) * 1.8));
    expect(distance(0.25), greaterThan(distance(0.5) * 1.8));
  });

  test('the zoom limits and clip planes hold the sphere', () {
    for (final bounds in models.values) {
      for (final aspectRatio in aspectRatios) {
        for (final fov in lenses) {
          final framing = ModelFraming.fit(
            bounds,
            fovRadiansY: fov,
            aspectRatio: aspectRatio,
          );
          final radius = framing.radius;
          expect(framing.minDistance, greaterThan(radius));
          expect(framing.minDistance, lessThanOrEqualTo(framing.distance));
          expect(framing.maxDistance, greaterThan(framing.distance));
          expect(framing.near, greaterThan(0.0));
          // In front of the sphere at the closest zoom, behind it at the
          // farthest.
          expect(framing.near, lessThan(framing.minDistance - radius));
          expect(framing.far, greaterThan(framing.maxDistance + radius));
          // A near plane that is not needlessly small keeps depth precise.
          expect(framing.far / framing.near, lessThan(1e5));
        }
      }
    }
  });

  test('a point has a framing', () {
    final framing = ModelFraming.fit(
      Aabb3.minMax(Vector3.all(1), Vector3.all(1)),
      fovRadiansY: math.pi / 6,
      aspectRatio: 1.0,
    );
    expect(framing.radius, greaterThan(0.0));
    expect(framing.distance.isFinite, isTrue);
    expect(framing.near, greaterThan(0.0));
    expect(framing.far, greaterThan(framing.near));
  });

  group('ModelFraming.boundsOf', () {
    test('covers every mesh and skips nodes that draw nothing', () {
      final model = buildFakeModel(
        size: Vector3(2, 4, 6),
        center: Vector3(1, 0, 0),
      );
      final bounds = ModelFraming.boundsOf(model)!;
      expect(bounds.min, Vector3(0, -2, -3));
      expect(bounds.max, Vector3(2, 2, 3));
    });

    test('places each mesh by its world transform', () {
      final model = buildFakeModel(size: Vector3.all(2));
      final second = buildFakeModel(size: Vector3.all(2))
        ..localTransform = Matrix4.translation(Vector3(10, 0, 0));
      final root = Node()
        ..localTransform = Matrix4.translation(Vector3(0, 5, 0))
        ..add(model)
        ..add(second);
      final bounds = ModelFraming.boundsOf(root)!;
      expect(bounds.min, Vector3(-1, 4, -1));
      expect(bounds.max, Vector3(11, 6, 1));
    });

    test('is null for a model with no meshes', () {
      expect(ModelFraming.boundsOf(Node()..add(Node())), isNull);
    });
  });
}
