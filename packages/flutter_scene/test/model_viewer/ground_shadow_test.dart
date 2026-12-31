// Covers the viewer's ground shadow, a plane and a light sized to the model.
// Building them needs a GPU, so that part skips without one.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/ground_shadow.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/widgets/model_viewer/model_framing.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

GroundShadowLayout _layoutFor(Aabb3 bounds) => GroundShadowLayout(
  bounds,
  ModelFraming.fit(bounds, fovRadiansY: math.pi / 6, aspectRatio: 1.5),
);

void main() {
  final hasGpu = gpuAvailable();

  group('GroundShadowLayout', () {
    final bounds = Aabb3.minMax(Vector3(1, 2, 3), Vector3(5, 4, 9));
    final framing = ModelFraming.fit(
      bounds,
      fovRadiansY: math.pi / 6,
      aspectRatio: 1.5,
    );
    final layout = GroundShadowLayout(bounds, framing);

    test('puts the plane under the middle of the model', () {
      expect(layout.planeCenter.x, 3.0);
      expect(layout.planeCenter.z, 6.0);
      // At the bottom of the bounds, a hair below so nothing lies in it.
      expect(layout.planeCenter.y, lessThan(2.0));
      expect(layout.planeCenter.y, greaterThan(2.0 - framing.radius * 0.01));
    });

    test('fades the shadow out inside the plane', () {
      expect(layout.fadeStart, greaterThan(framing.radius));
      expect(layout.fadeEnd, greaterThan(layout.fadeStart));
      expect(layout.fadeEnd, lessThanOrEqualTo(layout.planeSize / 2));
    });

    test('keeps the plane inside the far plane at every zoom', () {
      final corner = layout.planeSize / 2 * math.sqrt2;
      expect(framing.far, greaterThan(framing.maxDistance + corner));
    });

    test('reaches the shadow past the farthest zoom', () {
      expect(
        layout.shadowMaxDistance,
        greaterThan(framing.maxDistance + framing.radius),
      );
    });

    test('lights from above', () {
      final direction = GroundShadowLayout.lightDirection;
      expect(direction.length, closeTo(1.0, 1e-6));
      // Within about 25 degrees of straight down.
      expect(direction.y, lessThan(-0.9));
    });

    test('scales every length with the model', () {
      final small = _layoutFor(Aabb3.minMax(Vector3.all(-1), Vector3.all(1)));
      final large = _layoutFor(
        Aabb3.minMax(Vector3.all(-1000), Vector3.all(1000)),
      );
      double ratio(double Function(GroundShadowLayout layout) length) =>
          length(large) / length(small);
      expect(ratio((l) => l.planeSize), closeTo(1000, 1e-6));
      expect(ratio((l) => l.fadeStart), closeTo(1000, 1e-6));
      expect(ratio((l) => l.fadeEnd), closeTo(1000, 1e-6));
      expect(ratio((l) => l.catcherSoftness), closeTo(1000, 1e-6));
      expect(ratio((l) => l.shadowMaxDistance), closeTo(1000, 1e-6));
      expect(ratio((l) => l.shadowBias), closeTo(1000, 1e-6));
      expect(ratio((l) => l.shadowFadeRange), closeTo(1000, 1e-6));
    });
  });

  test('builds an upward plane and a shadow-only light', () async {
    if (!hasGpu) {
      markTestSkipped('No Impeller GPU context');
      return;
    }
    try {
      await Scene.preload();
    } catch (error) {
      markTestSkipped('Engine shaders are not available here ($error)');
      return;
    }
    final bounds = Aabb3.minMax(Vector3(-1, 0, -1), Vector3(1, 2, 1));
    final layout = _layoutFor(bounds);
    final shadow = GroundShadow(layout);

    expect(shadow.light.castsShadow, isTrue);
    expect(shadow.light.intensity, 0.0);
    expect(shadow.light.direction.y, lessThan(0.0));
    expect(shadow.plane.shadowCastingMode, ShadowCastingMode.off);
    expect(shadow.plane.globalTransform.getTranslation(), layout.planeCenter);

    final primitive = shadow.plane.mesh!.primitives.single;
    expect(primitive.geometry, isA<PlaneGeometry>());
    expect(primitive.material, isA<ShadowCatcherMaterial>());
    final plane = primitive.geometry.localBounds!;
    expect(plane.max.x - plane.min.x, closeTo(layout.planeSize, 1e-3));
    expect(plane.max.z - plane.min.z, closeTo(layout.planeSize, 1e-3));
    expect(plane.max.y - plane.min.y, closeTo(0.0, 1e-6));

    final scene = Scene();
    addTearDown(scene.dispose);
    shadow.attach(scene);
    expect(scene.directionalLight, same(shadow.light));
    expect(scene.root.children, contains(shadow.plane));
    shadow.detach(scene);
    expect(scene.directionalLight, isNull);
    expect(scene.root.children, isNot(contains(shadow.plane)));
  });
}
