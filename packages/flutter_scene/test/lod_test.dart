// The level-of-detail selection core: the projected-screen-size metric and
// the threshold selection with its cull floor and hysteresis dead-band.
// Pure logic, so these run without a Flutter GPU context.

import 'dart:math' as math;

import 'package:flutter_scene/scene.dart';
import 'package:scene_3d/src/render/lod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

class _StubGeometry extends Geometry {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

class _StubMaterial extends Material {
  @override
  dynamic noSuchMethod(Invocation invocation) => null;
}

void main() {
  group('lodScreenSize', () {
    const fov = math.pi / 2; // 90 degrees, tan(fov/2) == 1

    test('halves as the object moves twice as far', () {
      double sizeAt(double distance) => lodScreenSize(
        center: Vector3(0, 0, -distance),
        radius: 1,
        cameraPosition: Vector3.zero(),
        fovRadiansY: fov,
      );
      // With tan(fov/2) == 1, size == radius / distance.
      expect(sizeAt(2), closeTo(0.5, 1e-9));
      expect(sizeAt(4), closeTo(0.25, 1e-9));
    });

    test('a wider field of view shrinks the projected size', () {
      double sizeAt(double f) => lodScreenSize(
        center: Vector3(0, 0, -4),
        radius: 1,
        cameraPosition: Vector3.zero(),
        fovRadiansY: f,
      );
      expect(sizeAt(math.pi / 3), greaterThan(sizeAt(math.pi / 2)));
    });

    test('the camera inside the sphere yields infinity', () {
      expect(
        lodScreenSize(
          center: Vector3.zero(),
          radius: 2,
          cameraPosition: Vector3(0, 0, 1),
          fovRadiansY: fov,
        ),
        double.infinity,
      );
    });
  });

  group('selectLodLevel', () {
    final thresholds = [0.5, 0.25, 0.1]; // three levels, cull below 0.1

    test('picks the highest detail whose threshold is met', () {
      expect(selectLodLevel(0.8, thresholds), 0);
      expect(selectLodLevel(0.5, thresholds), 0);
      expect(selectLodLevel(0.3, thresholds), 1);
      expect(selectLodLevel(0.1, thresholds), 2);
    });

    test('culls below the smallest threshold', () {
      expect(selectLodLevel(0.05, thresholds), -1);
    });

    test('a zero last threshold never culls', () {
      expect(selectLodLevel(0.0, [0.5, 0.0]), 1);
    });

    test('hysteresis holds the current level inside the dead-band', () {
      // The 1<->2 boundary is 0.25; with a 20% margin level 1 holds down to
      // 0.20 and level 2 holds up to 0.30.
      expect(
        selectLodLevel(0.22, thresholds, hysteresis: 0.2, currentLevel: 1),
        1, // would be 2 without hysteresis, but stays 1
      );
      expect(
        selectLodLevel(0.28, thresholds, hysteresis: 0.2, currentLevel: 2),
        2, // would be 1 without hysteresis, but stays 2
      );
    });

    test('hysteresis still switches once clearly past the boundary', () {
      expect(
        selectLodLevel(0.18, thresholds, hysteresis: 0.2, currentLevel: 1),
        2, // below 0.25 * 0.8, so it drops
      );
      expect(
        selectLodLevel(0.32, thresholds, hysteresis: 0.2, currentLevel: 2),
        1, // above 0.25 * 1.2, so it rises
      );
    });

    test('hysteresis brackets the cull floor too', () {
      // Holding level 2 just under the floor, and staying culled just over it.
      expect(
        selectLodLevel(0.095, thresholds, hysteresis: 0.2, currentLevel: 2),
        2,
      );
      expect(
        selectLodLevel(0.105, thresholds, hysteresis: 0.2, currentLevel: -1),
        -1,
      );
      // Clearly past in each direction.
      expect(
        selectLodLevel(0.07, thresholds, hysteresis: 0.2, currentLevel: 2),
        -1,
      );
      expect(
        selectLodLevel(0.13, thresholds, hysteresis: 0.2, currentLevel: -1),
        2,
      );
    });

    test('a non-adjacent jump switches immediately despite hysteresis', () {
      expect(
        selectLodLevel(0.9, thresholds, hysteresis: 0.5, currentLevel: 2),
        0,
      );
    });
  });

  group('blendLodLevels', () {
    final thresholds = [0.5, 0.25, 0.1];

    test('draws a single level at full fade away from any boundary', () {
      final r = blendLodLevels(0.35, thresholds, blendRange: 0.1);
      expect(r, hasLength(1));
      expect(r.single.level, 1);
      expect(r.single.fade, 1.0);
    });

    test('blends both adjacent levels inside a band', () {
      // The 1<->2 boundary is 0.25; a +-10% band is [0.225, 0.275]. At the
      // midpoint the two levels split evenly.
      final mid = blendLodLevels(0.25, thresholds, blendRange: 0.1);
      expect(mid.map((e) => e.level), [1, 2]);
      expect(mid[0].fade, closeTo(0.5, 1e-9));
      expect(mid[1].fade, closeTo(0.5, 1e-9));
      // Fades always complement to 1.
      expect(mid[0].fade + mid[1].fade, closeTo(1.0, 1e-9));
      // Near the top of the band the finer level dominates.
      final high = blendLodLevels(0.27, thresholds, blendRange: 0.1);
      expect(high[0].level, 1);
      expect(high[0].fade, greaterThan(0.5));
    });

    test('the last level fades out alone across the cull band', () {
      // Cull boundary is 0.1; band [0.09, 0.11]. Inside it only level 2 draws,
      // dissolving as the size drops.
      final r = blendLodLevels(0.095, thresholds, blendRange: 0.1);
      expect(r, hasLength(1));
      expect(r.single.level, 2);
      expect(r.single.fade, lessThan(0.5));
    });

    test('culls below the cull band', () {
      expect(blendLodLevels(0.05, thresholds, blendRange: 0.1), isEmpty);
    });

    test('a zero blend range reduces to a hard switch', () {
      final r = blendLodLevels(0.25, thresholds, blendRange: 0);
      expect(r, hasLength(1));
      expect(r.single.level, 1);
      expect(r.single.fade, 1.0);
    });
  });

  group('LodSelection.shadowLevel', () {
    LodSelection selection({double blendRange = 0}) => LodSelection([
      for (final size in [0.4, 0.2, 0.1])
        LodLevel(
          geometry: _StubGeometry(),
          material: _StubMaterial(),
          screenSize: size,
        ),
    ], blendRange: blendRange);

    test('is the level the camera is about to draw, dead-band included', () {
      final lod = selection();
      for (final size in [0.5, 0.39, 0.3, 0.41, 0.5, 0.19, 0.12, 0.21]) {
        final shadow = lod.shadowLevel(size);
        expect(shadow, lod.resolve(size).single.level, reason: '$size');
      }
    });

    test('leaves the dead-band memory alone', () {
      final lod = selection()..resolve(0.5);
      lod.shadowLevel(0.15);
      // 0.39 holds level 0 only while level 0 is remembered.
      expect(lod.resolve(0.39).single.level, 0);
    });

    test('is the last level below the cull floor', () {
      expect(selection().shadowLevel(0.01), 2);
      expect(selection(blendRange: 0.1).shadowLevel(0.01), 2);
    });

    test('is the stronger of two cross-fading levels', () {
      final lod = selection(blendRange: 0.1);
      expect(lod.shadowLevel(0.41), 0);
      expect(lod.shadowLevel(0.39), 1);
    });
  });
}
