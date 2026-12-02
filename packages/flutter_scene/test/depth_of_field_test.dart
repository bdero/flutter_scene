import 'dart:math' as math;

import 'package:flutter_scene/gpu.dart' as gpu;
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/dof_pass.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('DepthOfField CoC math', () {
    test('focal length derives from the FOV and sensor height', () {
      final dof = DepthOfField()..sensorHeight = 0.024;
      final fov = math.pi / 3; // 60 degrees
      final f = dof.resolveFocalLength(fov);
      expect(f, closeTo(0.5 * 0.024 / math.tan(fov / 2), 1e-12));
      dof.focalLength = 0.05;
      expect(dof.resolveFocalLength(fov), 0.05);
    });

    test('cocScale matches the thin-lens formula', () {
      final dof = DepthOfField()
        ..focusDistance = 10.0
        ..fStop = 2.8
        ..focalLength = 0.05
        ..sensorHeight = 0.024;
      const heightPx = 540.0;
      final k = dof.cocScale(math.pi / 3, heightPx);
      // Radius in pixels at depth d: k * (1 - S/d). Cross-check against the
      // raw formula c = A*f*|d-S| / (d*(S-f)) scaled to pixels.
      const d = 25.0;
      const s = 10.0;
      const f = 0.05;
      const a = f / 2.8;
      final sensorDiameter = a * f * (d - s) / (d * (s - f));
      final expectedRadiusPx = sensorDiameter / 0.024 * heightPx / 2;
      expect(k * (1 - s / d), closeTo(expectedRadiusPx, 1e-9));
    });

    test('blur scales with aperture', () {
      final wide = DepthOfField()
        ..fStop = 1.4
        ..focalLength = 0.05;
      final narrow = DepthOfField()
        ..fStop = 5.6
        ..focalLength = 0.05;
      expect(
        wide.cocScale(math.pi / 3, 540),
        closeTo(narrow.cocScale(math.pi / 3, 540) * 4, 1e-9),
      );
    });
  });

  group('DepthOfField gather kernel', () {
    test('taps stay within the unit disc and match the quality tier', () {
      for (final quality in DepthOfFieldQuality.values) {
        final dof = DepthOfField()..quality = quality;
        final taps = dof.buildKernel();
        expect(taps.length, dof.tapCount * 2);
        for (var i = 0; i < taps.length; i += 2) {
          final r = math.sqrt(taps[i] * taps[i] + taps[i + 1] * taps[i + 1]);
          expect(r, lessThanOrEqualTo(1.0 + 1e-6));
        }
      }
    });

    test('a polygonal aperture pulls taps inside the circle', () {
      final circle = (DepthOfField()..bladeCount = 0).buildKernel();
      final hex =
          (DepthOfField()
                ..bladeCount = 6
                ..bladeCurvature = 0.0)
              .buildKernel();
      double meanRadius(List<double> taps) {
        var sum = 0.0;
        for (var i = 0; i < taps.length; i += 2) {
          sum += math.sqrt(taps[i] * taps[i] + taps[i + 1] * taps[i + 1]);
        }
        return sum / (taps.length / 2);
      }

      expect(meanRadius(hex), lessThan(meanRadius(circle)));
      // Full curvature rounds the polygon back into the circle.
      final rounded =
          (DepthOfField()
                ..bladeCount = 6
                ..bladeCurvature = 1.0)
              .buildKernel();
      expect(meanRadius(rounded), closeTo(meanRadius(circle), 1e-9));
    });

    test('the packed gather block is memoized until parameters change', () {
      final dof = DepthOfField();
      final a = dof.gatherInfoBlock(960, 540);
      expect(identical(a, dof.gatherInfoBlock(960, 540)), isTrue);
      dof.bladeCount = 6;
      expect(identical(a, dof.gatherInfoBlock(960, 540)), isFalse);
      dof.backgroundOnly = true;
      final bg = dof.gatherInfoBlock(960, 540);
      expect(bg[3], 1.0);
      expect(bg[4], 0.0);
      expect(bg[5], 1.0);

      dof.highlightBoost = 2.5;
      dof.highlightThreshold = 0.8;
      final boosted = dof.gatherInfoBlock(960, 540);
      expect(identical(bg, boosted), isFalse);
      expect(boosted[4], 2.5);
      expect(boosted[5], closeTo(0.8, 1e-6));

      // Negative values clamp to zero.
      dof.highlightBoost = -1.0;
      dof.highlightThreshold = -0.5;
      final clamped = dof.gatherInfoBlock(960, 540);
      expect(clamped[4], 0.0);
      expect(clamped[5], 0.0);
    });

    test(
      'resolveFocusRange computes symmetric and explicit focus plateaus',
      () {
        final dof = DepthOfField()..focusDistance = 10.0;
        expect(dof.resolveFocusRange(), (10.0, 10.0));

        dof.focusRange = 4.0;
        expect(dof.resolveFocusRange(), (8.0, 12.0));

        dof.focusNear = 5.0;
        dof.focusFar = 15.0;
        expect(dof.resolveFocusRange(), (5.0, 15.0));

        // Inverted explicit bounds clamp far >= near.
        dof.focusNear = 12.0;
        dof.focusFar = 9.0;
        expect(dof.resolveFocusRange(), (12.0, 12.0));
      },
    );
  });

  group('DofPass', () {
    test('uses a nearest clamp-to-edge sampler for linear depth', () {
      final sampler = DofPass.depthSampler;
      expect(sampler.minFilter, gpu.MinMagFilter.nearest);
      expect(sampler.magFilter, gpu.MinMagFilter.nearest);
      expect(sampler.widthAddressMode, gpu.SamplerAddressMode.clampToEdge);
      expect(sampler.heightAddressMode, gpu.SamplerAddressMode.clampToEdge);
    });
  });
}
