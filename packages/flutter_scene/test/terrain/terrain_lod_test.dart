// Neighboring nodes at different levels must agree on every vertex of the edge
// they share, or the background shows through the ground.
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_lod.dart';
import 'package:vector_math/vector_math.dart';

/// Rough ground over four regions, coarsest at five levels each.
TerrainData _roughGround() {
  final data = TerrainData(regionSize: 256, resolution: 513);
  for (var z = -1; z <= 0; z++) {
    for (var x = -1; x <= 0; x++) {
      data.addRegion(TerrainRegionCoord(x, z));
    }
  }
  final random = math.Random(7);
  for (var z = -512; z <= 512; z++) {
    for (var x = -512; x <= 512; x++) {
      final hills = 30 * math.sin(x * 0.02) * math.cos(z * 0.017);
      data.setHeightSample(x, z, hills + random.nextDouble() * 3);
    }
  }
  return data;
}

typedef _Edge = ({double from, double to, int level, List<Vector3> points});

void main() {
  final data = _roughGround();

  test('levels meet without cracks, inside and between regions', () {
    final lod = TerrainLodSettings(baseRange: data.sampleSpacing * 96);
    final selections = [
      for (final region in data.regions) TerrainLodSelection(data, region, lod),
    ];
    final random = math.Random(3);
    var mixed = 0;
    for (var view = 0; view < 24; view++) {
      final camera = Vector3(
        random.nextDouble() * 500 - 250,
        random.nextDouble() * 120 - 20,
        random.nextDouble() * 500 - 250,
      );
      // Every node edge, by the line it lies on.
      final lines = <(bool alongX, double at), List<_Edge>>{};
      for (final selection in selections) {
        selection.select(camera);
        final ox = selection.region.coord.x * 512.0;
        final oz = selection.region.coord.z * 512.0;
        for (var i = 0; i < selection.selectedCount; i++) {
          final x = selection.selected[i * 4];
          final z = selection.selected[i * 4 + 1];
          final size = selection.selected[i * 4 + 2];
          final level = selection.selected[i * 4 + 3].toInt();
          void edge(bool alongX, double across) {
            final along = alongX ? x : z;
            final points = <Vector3>[
              for (var v = 0; v <= kTerrainPatchQuads; v++)
                selection.morphedVertex(
                  alongX ? along + v * size / kTerrainPatchQuads : across,
                  alongX ? across : along + v * size / kTerrainPatchQuads,
                  level,
                ),
            ];
            final origin = alongX ? ox : oz;
            lines
                .putIfAbsent((alongX, across + (alongX ? oz : ox)), () => [])
                .add((
                  from: (origin + along) * data.sampleSpacing,
                  to: (origin + along + size) * data.sampleSpacing,
                  level: level,
                  points: points,
                ));
          }

          edge(true, z);
          edge(true, z + size);
          edge(false, x);
          edge(false, x + size);
        }
      }
      lines.forEach((line, edges) {
        for (final a in edges) {
          for (final b in edges) {
            final from = math.max(a.from, b.from);
            final to = math.min(a.to, b.to);
            if (identical(a, b) || a.level > b.level || from >= to) continue;
            if (a.level != b.level) mixed++;
            List<Vector3> within(_Edge edge) {
              final kept = <Vector3>[];
              for (final point in edge.points) {
                final along = line.$1 ? point.x : point.z;
                if (along < from - 1e-6 || along > to + 1e-6) continue;
                if (kept.isEmpty || kept.last.distanceTo(point) > 1e-6) {
                  kept.add(point);
                }
              }
              return kept;
            }

            final fine = within(a);
            final coarse = within(b);
            final reason =
                'levels ${a.level} and ${b.level} on $line from $from to $to, '
                'camera $camera';
            expect(fine.length, coarse.length, reason: reason);
            for (var i = 0; i < fine.length; i++) {
              expect(
                fine[i].distanceTo(coarse[i]),
                lessThan(1e-4),
                reason: reason,
              );
            }
          }
        }
      });
    }
    expect(mixed, greaterThan(100), reason: 'the views must mix levels');
  });

  test('culling keeps every node a view can see', () {
    final region = data.regions.first;
    final selection = TerrainLodSelection(
      data,
      region,
      TerrainLodSettings(baseRange: 48),
    );
    final camera = Vector3(-128, 40, -128);
    selection.select(camera);
    final view =
        makePerspectiveMatrix(0.8, 1.5, 0.1, 1000) *
                makeViewMatrix(camera, Vector3(0, 0, -128), Vector3(0, 1, 0))
            as Matrix4;
    selection.cull(view);
    expect(
      selection.visibleCount,
      inExclusiveRange(0, selection.selectedCount),
    );
    final kept = {
      for (var i = 0; i < selection.visibleCount; i++)
        (selection.visible[i * 4], selection.visible[i * 4 + 1]),
    };
    for (var i = 0; i < selection.selectedCount; i++) {
      final x = selection.selected[i * 4];
      final z = selection.selected[i * 4 + 1];
      final size = selection.selected[i * 4 + 2];
      var seen = false;
      for (var v = 0.0; v <= 1; v += 0.25) {
        for (var u = 0.0; u <= 1; u += 0.25) {
          final c = (x + u * size).toInt(), r = (z + v * size).toInt();
          final clip = view.transform(
            Vector4(
              region.coord.x * 256 + c * 0.5,
              region.heights[r * 513 + c],
              region.coord.z * 256 + r * 0.5,
              1,
            ),
          );
          seen |= clip.x.abs() <= clip.w && clip.y.abs() <= clip.w;
        }
      }
      if (seen) expect(kept, contains((x, z)));
    }
  });
}
