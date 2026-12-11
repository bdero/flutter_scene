// Covers SunLight: deriving and updating a DirectionalLight from a sky's sun.

import 'dart:math' as math;

import 'package:scene_world_3d/src/skybox.dart';
import 'package:scene_world_3d/src/sun_light.dart';
import 'package:scene_world_3d/src/light.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// A bare SunSky so the binding can be tested without GPU-backed sky sources.
class _FakeSun implements SunSky {
  _FakeSun(this.sunDirection, this.sunLightColor, this.sunLightIntensity);
  @override
  Vector3 sunDirection;
  @override
  Vector3 sunLightColor;
  @override
  double sunLightIntensity;
}

void main() {
  test('aims the light opposite the sun and follows its color/intensity', () {
    final sun = _FakeSun(Vector3(0, 1, 0), Vector3(1, 0.9, 0.8), 4.0);
    final binding = SunLight(sun, castsShadow: true, intensityScale: 0.5);

    final light = binding.resolve();
    expect(light.direction, Vector3(0, -1, 0));
    expect(light.color, Vector3(1, 0.9, 0.8));
    expect(light.intensity, 2.0); // 4.0 * 0.5
    expect(light.castsShadow, isTrue);

    // resolve mutates one light object in place, so the scene graph keeps the
    // same registered light as the sun moves.
    expect(identical(binding.resolve(), light), isTrue);
    sun.sunDirection = Vector3(1, 0, 0);
    binding.resolve();
    expect(light.direction, Vector3(-1, 0, 0));
  });

  test('explicit color/intensity overrides win over the sky', () {
    final sun = _FakeSun(Vector3(0, 1, 0), Vector3(1, 1, 1), 3.0);
    final binding = SunLight(
      sun,
      color: Vector3(0.2, 0.4, 0.6),
      intensity: 1.0,
    );

    final light = binding.resolve();
    expect(light.color, Vector3(0.2, 0.4, 0.6));
    expect(light.intensity, 1.0);
  });

  test('the light follows the sun the environment transform draws', () {
    final sun = _FakeSun(Vector3(0, 0.6, 0.8), Vector3(1, 1, 1), 3.0);
    final binding = SunLight(sun);

    // A Z mirror draws the sun at (0, 0.6, -0.8), so light travels toward +Z.
    final mirror = Matrix3.identity()..setEntry(2, 2, -1);
    var light = binding.resolve(environmentTransform: mirror);
    expect(light.direction.x, closeTo(0, 1e-6));
    expect(light.direction.y, closeTo(-0.6, 1e-6));
    expect(light.direction.z, closeTo(0.8, 1e-6));

    // A quarter turn about Y samples world +X at sky +Z, so the sun draws at
    // world +X.
    final turn = Matrix3.rotationY(-math.pi / 2);
    expect(turn.transformed(Vector3(1, 0, 0)).z, closeTo(1, 1e-6));
    light = binding.resolve(environmentTransform: turn);
    expect(light.direction.x, closeTo(-0.8, 1e-6));
    expect(light.direction.y, closeTo(-0.6, 1e-6));
    expect(light.direction.z, closeTo(0, 1e-6));
  });

  test('shadow knobs pass through to the managed light', () {
    final sun = _FakeSun(Vector3(0, 1, 0), Vector3(1, 1, 1), 3.0);
    final binding = SunLight(
      sun,
      priority: 5,
      cacheStaticShadows: false,
      staticShadowSlack: 1.6,
      shadowFilter: DirectionalShadowFilter.fixedPcf,
      shadowMaxDistance: 80.0,
      shadowCascadeCount: 2,
      shadowSoftness: 0.2,
      shadowStrength: 0.4,
    );

    final light = binding.resolve();
    expect(light.priority, 5);
    expect(light.shadowStrength, 0.4);
    expect(light.cacheStaticShadows, isFalse);
    expect(light.staticShadowSlack, 1.6);
    expect(light.shadowFilter, DirectionalShadowFilter.fixedPcf);
    expect(light.shadowMaxDistance, 80.0);
    expect(light.shadowCascadeCount, 2);
    expect(light.shadowSoftness, 0.2);
  });
}
