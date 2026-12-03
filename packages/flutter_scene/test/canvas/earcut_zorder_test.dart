import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_world_3d/src/canvas/earcut.dart';
import 'package:flutter_test/flutter_test.dart';

// Large rings take the z-order hashed ear test, which must still cover the
// polygon exactly once.
void main() {
  Float64List star(int points, double cx, double cy, double r0, double r1) {
    final xy = Float64List(points * 4);
    for (var i = 0; i < points * 2; i++) {
      final a = i * math.pi / points;
      final r = i.isEven ? r0 : r1;
      xy[i * 2] = cx + r * math.cos(a);
      xy[i * 2 + 1] = cy + r * math.sin(a);
    }
    return xy;
  }

  double ringArea(Float64List xy, int start, int end) {
    var sum = 0.0;
    for (var i = start; i < end; i++) {
      final j = i + 1 < end ? i + 1 : start;
      sum += xy[i * 2] * xy[j * 2 + 1] - xy[j * 2] * xy[i * 2 + 1];
    }
    return sum.abs() / 2;
  }

  double trianglesArea(Float64List xy, Int32List t) {
    var sum = 0.0;
    for (var i = 0; i < t.length; i += 3) {
      final a = t[i] * 2, b = t[i + 1] * 2, c = t[i + 2] * 2;
      sum +=
          ((xy[b] - xy[a]) * (xy[c + 1] - xy[a + 1]) -
                  (xy[b + 1] - xy[a + 1]) * (xy[c] - xy[a]))
              .abs() /
          2;
    }
    return sum;
  }

  test('a 4000-vertex star triangulates exactly once over', () {
    final xy = star(2000, 0, 0, 100, 60);
    final watch = Stopwatch()..start();
    final t = triangulatePolygonWithHoles(xy);
    watch.stop();
    expect(t.length ~/ 3, 4000 - 2);
    expect(
      trianglesArea(xy, t),
      closeTo(ringArea(xy, 0, 4000), 1e-6 * ringArea(xy, 0, 4000)),
    );
    // Without hashing this took seconds in a debug run.
    expect(watch.elapsedMilliseconds, lessThan(1000));
  });

  test('a large ring with a hole covers the ring alone', () {
    final outer = star(200, 0, 0, 100, 80);
    final hole = Float64List(64 * 2);
    for (var i = 0; i < 64; i++) {
      final a = -i * 2 * math.pi / 64;
      hole[i * 2] = 30 * math.cos(a);
      hole[i * 2 + 1] = 30 * math.sin(a);
    }
    final xy = Float64List(outer.length + hole.length)
      ..setAll(0, outer)
      ..setAll(outer.length, hole);
    final t = triangulatePolygonWithHoles(xy, [outer.length ~/ 2]);
    final expected =
        ringArea(xy, 0, outer.length ~/ 2) -
        ringArea(xy, outer.length ~/ 2, xy.length ~/ 2);
    expect(trianglesArea(xy, t), closeTo(expected, 1e-6 * expected));
  });
}
