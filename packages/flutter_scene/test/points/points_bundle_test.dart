@TestOn('vm')
library;

// ignore: implementation_imports
import 'package:scene_3d/src/canvas/canvas_shaders.dart' show isCanvasEntryName;
// ignore: implementation_imports
import 'package:scene_3d/src/material/parallax_shaders.dart'
    show isParallaxEntryName;
// ignore: implementation_imports
import 'package:scene_3d/src/points/points_shaders.dart';
import 'package:flutter_test/flutter_test.dart';

import '../support/engine_manifest.dart';

void main() {
  // The engine finds a named shader's bundle by its name, so an entry in the
  // wrong bundle resolves to a library that does not hold it.
  test('point cloud entries live in the points bundle only', () {
    final points = engineManifest('points');
    for (final bundle in ['base', 'parallax', 'canvas', 'compute']) {
      expect(
        engineManifest(bundle).keys.where(isPointsEntryName),
        isEmpty,
        reason: 'the $bundle bundle would be routed to the points one',
      );
    }
    expect(points.keys.where((name) => !isPointsEntryName(name)), isEmpty);
    expect(points.keys.where(isParallaxEntryName), isEmpty);
    expect(points.keys.where(isCanvasEntryName), isEmpty);
    expect(
      points.keys,
      containsAll([
        pointsBundleProbeName,
        'PointsFragment',
        'PointsLinearDepthFragment',
        'PointsLinearDepthNormalFragment',
        'PointsMaskFragment',
        'SplatsMaskFragment',
        'EyeDomeLightingFragment',
      ]),
    );
  });
}
