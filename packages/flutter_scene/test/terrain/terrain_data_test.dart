// The terrain region store. Pure data, so seams, queries, and dirty
// tracking are testable without a GPU.
import 'dart:typed_data';

import 'package:scene_3d/src/terrain/terrain_control.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

/// A small store, 16 m regions of 17x17 samples (1 m spacing).
TerrainData smallStore() => TerrainData(regionSize: 16, resolution: 17);

void main() {
  group('the region grid', () {
    test('regions are sparse and addressable by coordinate', () {
      final data = smallStore();
      expect(data.regions, isEmpty);
      final region = data.addRegion(const TerrainRegionCoord(2, -1));
      expect(data.region(const TerrainRegionCoord(2, -1)), same(region));
      expect(data.region(const TerrainRegionCoord(0, 0)), isNull);
      data.removeRegion(const TerrainRegionCoord(2, -1));
      expect(data.regions, isEmpty);
    });

    test('a fresh region is flat with autoshaded control', () {
      final region = smallStore().addRegion(const TerrainRegionCoord(0, 0));
      expect(region.heights.every((h) => h == 0), isTrue);
      expect(region.control.every((c) => c == kDefaultControl), isTrue);
      expect(controlAutoshader(region.control.first), isTrue);
      expect(controlHole(region.control.first), isFalse);
    });

    test('the resolution must be a power of two plus one', () {
      expect(() => TerrainData(resolution: 16), throwsAssertionError);
      expect(TerrainData(resolution: 129).resolution, 129);
    });

    test('sample writes land in every region sharing the seam', () {
      final data = smallStore();
      final a = data.addRegion(const TerrainRegionCoord(0, 0));
      final b = data.addRegion(const TerrainRegionCoord(1, 0));
      // Global sample 16 is region (0,0)'s last column and (1,0)'s first.
      data.setHeightSample(16, 3, 5.0);
      expect(a.heights[3 * 17 + 16], 5.0);
      expect(b.heights[3 * 17 + 0], 5.0);
    });

    test('a corner sample lands in all four regions', () {
      final data = smallStore();
      final regions = [
        for (var z = -1; z <= 0; z++)
          for (var x = -1; x <= 0; x++)
            data.addRegion(TerrainRegionCoord(x, z)),
      ];
      data.setHeightSample(0, 0, 2.0);
      expect(regions[0].heights[16 * 17 + 16], 2.0);
      expect(regions[1].heights[16 * 17 + 0], 2.0);
      expect(regions[2].heights[0 * 17 + 16], 2.0);
      expect(regions[3].heights[0 * 17 + 0], 2.0);
    });

    test('region height bounds follow edits', () {
      final data = smallStore();
      final region = data.addRegion(const TerrainRegionCoord(0, 0));
      expect(region.minHeight, 0);
      expect(region.maxHeight, 0);
      data.setHeightSample(4, 4, 7.0);
      data.setHeightSample(8, 8, -3.0);
      expect(region.minHeight, -3.0);
      expect(region.maxHeight, 7.0);
    });
  });

  group('queries', () {
    test('heightAt is bilinear between samples', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.setHeightSample(4, 4, 1.0);
      data.setHeightSample(5, 4, 3.0);
      expect(data.heightAt(4.5, 4.0), closeTo(2.0, 1e-6));
      expect(data.heightAt(4.25, 4.0), closeTo(1.5, 1e-6));
    });

    test('outside every region is null, not zero ground', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      expect(data.heightAt(8, 8), isNotNull);
      expect(data.heightAt(100, 8), isNull);
      expect(data.heightAt(-1, 8), isNull);
    });

    test('a query straddling a seam reads both regions', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.addRegion(const TerrainRegionCoord(1, 0));
      data.setHeightSample(16, 8, 2.0);
      data.setHeightSample(17, 8, 4.0);
      expect(data.heightAt(16.5, 8.0), closeTo(3.0, 1e-6));
    });

    test('a hole reads as null ground', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.setControlSample(8, 8, controlWithHole(kDefaultControl, true));
      expect(data.holeAt(8, 8), isTrue);
      expect(data.heightAt(8, 8), isNull);
      expect(data.heightAt(12, 12), isNotNull);
    });

    test('normalAt leans away from a slope', () {
      final data = TerrainData(regionSize: 16, resolution: 17);
      data.addRegion(const TerrainRegionCoord(0, 0));
      // A ramp rising along +X, one unit per sample.
      for (var gz = 0; gz <= 16; gz++) {
        for (var gx = 0; gx <= 16; gx++) {
          data.setHeightSample(gx, gz, gx.toDouble());
        }
      }
      final normal = data.normalAt(8, 8)!;
      expect(normal.x, lessThan(0));
      expect(normal.y, greaterThan(0));
      expect(normal.z, closeTo(0, 1e-6));
      expect(normal.length, closeTo(1, 1e-6));
    });

    test('layerAt reports the dominant layer', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.setControlSample(
        8,
        8,
        encodeControl(base: 3, overlay: 7, blend: 40),
      );
      expect(data.layerAt(8, 8), 3);
      data.setControlSample(
        8,
        8,
        encodeControl(base: 3, overlay: 7, blend: 200),
      );
      expect(data.layerAt(8, 8), 7);
    });
  });

  group('raycasting', () {
    TerrainData flat() =>
        smallStore()..addRegion(const TerrainRegionCoord(0, 0));

    test('a ray straight down lands on the ground under it', () {
      final hit = flat().raycast(Vector3(3, 10, 4), Vector3(0, -1, 0))!;
      expect(hit.position.x, closeTo(3, 1e-3));
      expect(hit.position.y, closeTo(0, 1e-3));
      expect(hit.position.z, closeTo(4, 1e-3));
      expect(hit.distance, closeTo(10, 1e-3));
    });

    test('it finds raised ground, not the old level', () {
      final data = flat();
      for (var gz = 6; gz <= 10; gz++) {
        for (var gx = 6; gx <= 10; gx++) {
          data.setHeightSample(gx, gz, 2.0);
        }
      }
      final hit = data.raycast(Vector3(8, 10, 8), Vector3(0, -1, 0))!;
      expect(hit.position.y, closeTo(2, 1e-3));
    });

    test('an angled ray lands where it should', () {
      final hit = flat().raycast(Vector3(2, 6, 8), Vector3(1, -1, 0))!;
      expect(hit.position.y, closeTo(0, 1e-3));
      expect(hit.position.x, closeTo(8, 1e-2));
    });

    test('a ray pointing away misses', () {
      expect(flat().raycast(Vector3(8, 5, 8), Vector3(0, 1, 0)), isNull);
    });

    test('a ray over missing regions misses', () {
      expect(
        flat().raycast(
          Vector3(100, 5, 100),
          Vector3(0, -1, 0),
          maxDistance: 20,
        ),
        isNull,
      );
    });

    test('a ray starting underground reports where it started', () {
      final hit = flat().raycast(Vector3(8, -2, 8), Vector3(0, -1, 0))!;
      expect(hit.position.y, closeTo(-2, 1e-9));
      expect(hit.distance, 0);
    });
  });

  group('dirty tracking', () {
    test('edits accumulate rects per region and consume clears them', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.consumeDirtyRects();
      expect(data.hasDirtyRects, isFalse);

      data.setHeightSample(2, 3, 1.0);
      data.setHeightSample(5, 7, 1.0);
      final dirty = data.consumeDirtyRects();
      expect(dirty, hasLength(1));
      expect(
        dirty[const TerrainRegionCoord(0, 0)],
        const TerrainRect(2, 3, 5, 7),
      );
      expect(data.hasDirtyRects, isFalse);
    });

    test('a seam write dirties both regions', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.addRegion(const TerrainRegionCoord(1, 0));
      data.consumeDirtyRects();
      data.setHeightSample(16, 5, 1.0);
      final dirty = data.consumeDirtyRects();
      expect(
        dirty[const TerrainRegionCoord(0, 0)],
        const TerrainRect(16, 5, 16, 5),
      );
      expect(
        dirty[const TerrainRegionCoord(1, 0)],
        const TerrainRect(0, 5, 0, 5),
      );
    });

    test('every edit bumps the revision', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      final before = data.revision;
      data.setHeightSample(1, 1, 1.0);
      expect(data.revision, greaterThan(before));
    });
  });

  group('stored bytes', () {
    test('a region survives the byte round trip exactly', () {
      final data = smallStore();
      final region = data.addRegion(const TerrainRegionCoord(0, 0));
      data.setHeightSample(3, 4, 1.5);
      data.setControlSample(5, 6, encodeControl(base: 9, blend: 33));

      final restored = smallStore().addRegionFromBytes(
        const TerrainRegionCoord(0, 0),
        heights: region.heightsToBytes(),
        control: region.controlToBytes(),
      )!;
      expect(restored.heights, region.heights);
      expect(restored.control, region.control);
      expect(restored.maxHeight, 1.5);
    });

    test('mismatched byte counts are refused, not stretched', () {
      final data = smallStore();
      expect(
        data.addRegionFromBytes(
          const TerrainRegionCoord(0, 0),
          heights: Uint8List(8),
          control: Uint8List(17 * 17 * 4),
        ),
        isNull,
      );
    });

    test('the samples are copied, not aliased onto the payload buffer', () {
      final data = smallStore();
      final region = data.addRegion(const TerrainRegionCoord(0, 0));
      final bytes = region.heightsToBytes();
      final restored = smallStore().addRegionFromBytes(
        const TerrainRegionCoord(0, 0),
        heights: bytes,
        control: region.controlToBytes(),
      )!;
      restored.heights[0] = 99;
      expect(bytes.buffer.asFloat32List()[0], 0);
    });
  });

  group('rect edits', () {
    test('set and get round trip over a rect spanning regions', () {
      final data = smallStore();
      data.addRegion(const TerrainRegionCoord(0, 0));
      data.addRegion(const TerrainRegionCoord(1, 0));
      final values = Float32List.fromList([1, 2, 3, 4, 5, 6]);
      data.setHeightsRect(15, 4, 3, 2, values);
      expect(data.getHeightsRect(15, 4, 3, 2), values);
      // The seam column reads the same from the neighbour's side.
      expect(data.heightAtSample(16, 4), 2);
      expect(
        data.region(const TerrainRegionCoord(1, 0))!.heights[4 * 17 + 0],
        2,
      );
    });
  });

  group('node heights', () {
    test('cover exactly the samples under each node, edges included', () {
      final data = TerrainData(regionSize: 128, resolution: 129);
      final region = data.addRegion(const TerrainRegionCoord(0, 0));
      data
        ..setHeightSample(32, 5, 7)
        ..setHeightSample(100, 100, -3);
      expect(terrainLevelCount(129), 3);
      // The sample on the seam belongs to both finest nodes beside it.
      expect(region.nodeHeights(0, 0, 0), (0.0, 7.0));
      expect(region.nodeHeights(0, 1, 0), (0.0, 7.0));
      expect(region.nodeHeights(0, 2, 0), (0.0, 0.0));
      expect(region.nodeHeights(0, 3, 3), (-3.0, 0.0));
      expect(region.nodeHeights(1, 1, 1), (-3.0, 0.0));
      expect(region.nodeHeights(2, 0, 0), (-3.0, 7.0));
      expect((region.minHeight, region.maxHeight), (-3.0, 7.0));
    });

    test('a region smaller than one patch is one node', () {
      final region = smallStore().addRegion(const TerrainRegionCoord(0, 0));
      expect(terrainLevelCount(17), 1);
      expect(region.nodeHeights(0, 0, 0), (0.0, 0.0));
    });
  });

  test('a region knows whether it has holes', () {
    final data = smallStore();
    final region = data.addRegion(const TerrainRegionCoord(0, 0));
    expect(region.hasHoles, isFalse);
    data.setControlSample(3, 3, controlWithHole(kDefaultControl, true));
    expect(region.hasHoles, isTrue);
    data.setControlSample(3, 3, kDefaultControl);
    expect(region.hasHoles, isFalse);
  });
}
