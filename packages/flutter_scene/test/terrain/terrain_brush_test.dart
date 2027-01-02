// The terrain brush engine. Pure edits over the region store, so brush
// behaviour is testable without a viewport or a GPU.
import 'package:scene_3d/src/terrain/terrain_brush.dart';
import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:flutter_test/flutter_test.dart';

/// A flat 33x33-sample single-region store at 1 m spacing.
TerrainData flat() => TerrainData(regionSize: 32, resolution: 33)
  ..addRegion(const TerrainRegionCoord(0, 0))
  ..consumeDirtyRects();

void main() {
  group('falloff', () {
    const brush = TerrainBrush(radius: 4, falloff: 0.5);

    test('full strength inside the falloff edge, nothing at the rim', () {
      expect(brush.weightAt(0), 1.0);
      expect(brush.weightAt(1.9), 1.0);
      expect(brush.weightAt(4), 0.0);
      expect(brush.weightAt(9), 0.0);
    });

    test('smooth eases rather than ramping linearly', () {
      expect(brush.weightAt(3), closeTo(0.5, 1e-6));
      expect(brush.weightAt(2.5), greaterThan(0.75));
      expect(brush.weightAt(3.5), lessThan(0.25));
    });

    test('linear ramps straight', () {
      const linear = TerrainBrush(
        radius: 4,
        falloff: 0.5,
        profile: TerrainFalloffProfile.linear,
      );
      expect(linear.weightAt(2.5), closeTo(0.75, 1e-6));
      expect(linear.weightAt(3.5), closeTo(0.25, 1e-6));
    });

    test('sphere holds strength late, tip drops it early', () {
      const sphere = TerrainBrush(
        radius: 4,
        falloff: 0.5,
        profile: TerrainFalloffProfile.sphere,
      );
      const tip = TerrainBrush(
        radius: 4,
        falloff: 0.5,
        profile: TerrainFalloffProfile.tip,
      );
      expect(sphere.weightAt(2.5), greaterThan(0.9));
      expect(tip.weightAt(2.5), lessThan(0.4));
      expect(sphere.weightAt(3.9), lessThan(0.4));
      expect(tip.weightAt(3.9), lessThan(0.1));
    });

    test('a falloff of one is a hard-edged disc', () {
      const hard = TerrainBrush(radius: 4, falloff: 1);
      expect(hard.weightAt(3.99), 1.0);
      expect(hard.weightAt(4.0), 0.0);
    });
  });

  group('raise', () {
    test('lifts the centre most and the rim not at all', () {
      final data = flat();
      sculptTerrain(
        data,
        brush: const TerrainBrush(radius: 4, strength: 2),
        x: 16,
        z: 16,
      );
      expect(data.heightAt(16, 16), closeTo(2, 1e-5));
      expect(data.heightAt(19, 16)!, greaterThan(0));
      expect(data.heightAt(19, 16)!, lessThan(2));
      expect(data.heightAt(25, 16), closeTo(0, 1e-6));
    });

    test('a negative strength digs, strokes accumulate, time scales', () {
      final data = flat();
      const dig = TerrainBrush(radius: 4, strength: -2);
      sculptTerrain(data, brush: dig, x: 16, z: 16);
      expect(data.heightAt(16, 16), closeTo(-2, 1e-5));
      sculptTerrain(data, brush: dig, x: 16, z: 16, deltaSeconds: 0.5);
      expect(data.heightAt(16, 16), closeTo(-3, 1e-5));
    });

    test('a dab off every region changes nothing and reports nothing', () {
      final data = flat();
      expect(
        sculptTerrain(
          data,
          brush: const TerrainBrush(radius: 2, strength: 5),
          x: 500,
          z: 500,
        ),
        isFalse,
      );
      expect(data.hasDirtyRects, isFalse);
    });

    test('a dab reports the samples it touched as dirty', () {
      final data = flat();
      sculptTerrain(
        data,
        brush: const TerrainBrush(radius: 2, strength: 1),
        x: 16,
        z: 16,
      );
      final dirty = data.consumeDirtyRects()[const TerrainRegionCoord(0, 0)]!;
      expect(dirty.minX, greaterThanOrEqualTo(13));
      expect(dirty.maxX, lessThanOrEqualTo(19));
      expect(dirty.minZ, greaterThanOrEqualTo(13));
      expect(dirty.maxZ, lessThanOrEqualTo(19));
    });
  });

  group('flatten', () {
    test('pulls toward the target and cannot overshoot', () {
      final data = flat();
      sculptTerrain(
        data,
        brush: const TerrainBrush(radius: 4, strength: 5),
        x: 16,
        z: 16,
      );
      expect(data.heightAt(16, 16)!, greaterThan(4));
      sculptTerrain(
        data,
        brush: const TerrainBrush(
          kind: TerrainBrushKind.flatten,
          radius: 4,
          strength: 50,
          targetHeight: 1,
        ),
        x: 16,
        z: 16,
      );
      expect(data.heightAt(16, 16), closeTo(1, 1e-5));
    });
  });

  group('smooth', () {
    test('takes a spike down and its neighbours up, scan-order free', () {
      TerrainData spiked() {
        final data = flat();
        data.setHeightSample(16, 16, 10);
        data.consumeDirtyRects();
        return data;
      }

      const brush = TerrainBrush(
        kind: TerrainBrushKind.smooth,
        radius: 3,
        strength: 1,
        falloff: 1,
      );
      final a = spiked();
      final b = spiked();
      sculptTerrain(a, brush: brush, x: 16, z: 16);
      sculptTerrain(b, brush: brush, x: 16, z: 16);
      expect(
        a.region(const TerrainRegionCoord(0, 0))!.heights,
        b.region(const TerrainRegionCoord(0, 0))!.heights,
      );
      // The peak becomes the mean of the nine samples around it, which it
      // cannot be if neighbours were read after being changed.
      expect(a.heightAtSample(16, 16), closeTo(10 / 9, 1e-4));
      expect(a.heightAtSample(17, 16)!, greaterThan(0));
    });
  });

  group('brush mask filters', () {
    test('an altitude band gates where the brush lands', () {
      final data = flat();
      // A step, half the region at height 10.
      for (var gz = 0; gz <= 32; gz++) {
        for (var gx = 17; gx <= 32; gx++) {
          data.setHeightSample(gx, gz, 10);
        }
      }
      data.consumeDirtyRects();
      sculptTerrain(
        data,
        brush: const TerrainBrush(
          radius: 6,
          strength: 1,
          falloff: 1,
          minAltitude: 5,
        ),
        x: 16,
        z: 16,
      );
      expect(data.heightAtSample(14, 16), 0, reason: 'below the band');
      expect(data.heightAtSample(18, 16), closeTo(11, 1e-5));
    });

    test('a slope band leaves flat ground alone', () {
      final data = flat();
      // A ramp along +X on the right half, 2 units per sample.
      for (var gz = 0; gz <= 32; gz++) {
        for (var gx = 17; gx <= 32; gx++) {
          data.setHeightSample(gx, gz, (gx - 16) * 2.0);
        }
      }
      data.consumeDirtyRects();
      sculptTerrain(
        data,
        brush: const TerrainBrush(
          radius: 6,
          strength: 1,
          falloff: 1,
          minSlopeDegrees: 30,
        ),
        x: 16,
        z: 16,
      );
      expect(data.heightAtSample(12, 16), 0, reason: 'flat ground is gated');
      expect(
        data.heightAtSample(18, 16),
        closeTo(5, 1e-5),
        reason: 'steep ground moved',
      );
    });
  });

  group('painting layers', () {
    test('painting replaces the weaker slot and leaves the autoshader', () {
      final data = flat();
      paintTerrainLayer(
        data,
        brush: const TerrainBrush(radius: 2, strength: 0.5, falloff: 1),
        layer: 5,
        x: 16,
        z: 16,
      );
      final control = data.controlAtSample(16, 16)!;
      expect(controlAutoshader(control), isFalse);
      expect(controlOverlay(control), 5);
      expect(controlBlend(control), greaterThan(0));
    });

    test('painting past full strength promotes the layer to base', () {
      final data = flat();
      const brush = TerrainBrush(radius: 2, strength: 1, falloff: 1);
      for (var i = 0; i < 4; i++) {
        paintTerrainLayer(data, brush: brush, layer: 5, x: 16, z: 16);
      }
      final control = data.controlAtSample(16, 16)!;
      expect(controlBase(control), 5);
      expect(controlLayerWeight(control, 5), greaterThan(200));
    });

    test('painting the base layer strengthens it', () {
      final data = flat();
      data.setControlSample(
        16,
        16,
        encodeControl(base: 3, overlay: 7, blend: 100),
      );
      paintTerrainLayer(
        data,
        brush: const TerrainBrush(radius: 2, strength: 0.2, falloff: 1),
        layer: 3,
        x: 16,
        z: 16,
      );
      final control = data.controlAtSample(16, 16)!;
      expect(controlBase(control), 3);
      expect(controlBlend(control), lessThan(100));
    });

    test('a third layer displaces the weaker of the two', () {
      final data = flat();
      data.setControlSample(
        16,
        16,
        encodeControl(base: 3, overlay: 7, blend: 30),
      );
      paintTerrainLayer(
        data,
        brush: const TerrainBrush(radius: 2, strength: 0.2, falloff: 1),
        layer: 9,
        x: 16,
        z: 16,
      );
      final control = data.controlAtSample(16, 16)!;
      expect(controlBase(control), 3, reason: 'the strong base survives');
      expect(controlOverlay(control), 9);
    });
  });

  group('painting bits', () {
    test('hole paint sets and clears inside the strong half of the brush', () {
      final data = flat();
      const brush = TerrainBrush(radius: 3, falloff: 1);
      paintTerrainHole(data, brush: brush, hole: true, x: 16, z: 16);
      expect(data.holeAt(16, 16), isTrue);
      expect(data.holeAt(26, 16), isFalse);
      paintTerrainHole(data, brush: brush, hole: false, x: 16, z: 16);
      expect(data.holeAt(16, 16), isFalse);
    });

    test('autoshader paint hands texels back to the rules', () {
      final data = flat();
      const brush = TerrainBrush(radius: 2, strength: 1, falloff: 1);
      paintTerrainLayer(data, brush: brush, layer: 4, x: 16, z: 16);
      expect(controlAutoshader(data.controlAtSample(16, 16)!), isFalse);
      paintTerrainAutoshader(
        data,
        brush: brush,
        autoshader: true,
        x: 16,
        z: 16,
      );
      expect(controlAutoshader(data.controlAtSample(16, 16)!), isTrue);
    });
  });
}
