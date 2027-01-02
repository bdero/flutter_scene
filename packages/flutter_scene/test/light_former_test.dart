// Covers how a light former is oriented, and which skies a SkyEnvironment can
// bake. What the bake looks like is covered by the staging smoke scene.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  void expectFaces(LightFormer former) {
    final (right, up) = former.axes;
    expect(right.length, closeTo(1, 1e-6));
    expect(up.length, closeTo(1, 1e-6));
    expect(right.dot(up), closeTo(0, 1e-6));
    // The card's front is toward the origin.
    final front = right.cross(up);
    final toward = (-former.position).normalized();
    expect(front.distanceTo(toward), closeTo(0, 1e-5));
  }

  test('a light former faces the origin from any side', () {
    for (final position in [
      Vector3(0, 0, 3),
      Vector3(-2, 1, -4),
      Vector3(0, 5, 0),
      Vector3(0, -5, 0),
    ]) {
      expectFaces(LightFormer(position: position));
      expectFaces(LightFormer(position: position, roll: 0.7));
    }
  });

  test('a light former stands upright until it is rolled', () {
    final former = LightFormer(position: Vector3(0, 0, 3));
    expect(former.axes.$2.y, closeTo(1, 1e-6));
    former.roll = math.pi / 2;
    expect(former.axes.$2.y, closeTo(0, 1e-6));
    expect(former.axes.$1.y.abs(), closeTo(1, 1e-6));
  });

  test('a sky environment rejects a sky it cannot bake', () {
    expect(
      () => SkyEnvironment(EnvironmentSkySource()),
      throwsA(isA<AssertionError>()),
    );
    expect(
      () => SkyEnvironment(GroundedSkySource()),
      throwsA(isA<AssertionError>()),
    );
  });
}
