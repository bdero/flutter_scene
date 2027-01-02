import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_3d/src/canvas/earcut.dart';
import 'package:scene_3d/src/canvas/polygon_fill.dart';
import 'package:flutter_test/flutter_test.dart';

Float64List _rect(
  double x0,
  double y0,
  double x1,
  double y1, {
  bool ccw = true,
}) => Float64List.fromList(
  ccw ? [x0, y0, x1, y0, x1, y1, x0, y1] : [x0, y0, x0, y1, x1, y1, x1, y0],
);

double _area(List<RingPolygon> polygons) {
  var total = 0.0;
  for (final p in polygons) {
    total += signedRingArea(p.outer);
    for (final h in p.holes) {
      total += signedRingArea(h);
    }
  }
  return total;
}

double _triangulatedArea(RingPolygon p) {
  final xy = Float64List.fromList([...p.outer, for (final h in p.holes) ...h]);
  final starts = <int>[];
  var o = p.outer.length ~/ 2;
  for (final h in p.holes) {
    starts.add(o);
    o += h.length ~/ 2;
  }
  final t = triangulatePolygonWithHoles(xy, starts);
  var area = 0.0;
  for (var k = 0; k < t.length; k += 3) {
    final a = t[k] * 2, b = t[k + 1] * 2, c = t[k + 2] * 2;
    area +=
        ((xy[b] - xy[a]) * (xy[c + 1] - xy[a + 1]) -
            (xy[c] - xy[a]) * (xy[b + 1] - xy[a + 1])) /
        2;
  }
  return area;
}

void main() {
  test('unions overlapping squares wound the same way', () {
    final result = resolveFill([_rect(0, 0, 10, 10), _rect(5, 5, 15, 15)]);
    expect(result, hasLength(1));
    expect(result.single.holes, isEmpty);
    expect(_area(result), closeTo(175, 1e-9));
    expect(_triangulatedArea(result.single), closeTo(175, 1e-9));
  });

  test('cancels the overlap of squares wound opposite ways', () {
    final rings = [_rect(0, 0, 10, 10), _rect(5, 5, 15, 15, ccw: false)];
    expect(_area(resolveFill(rings)), closeTo(150, 1e-9));
    expect(_area(resolveFill(rings, evenOdd: true)), closeTo(150, 1e-9));
  });

  test('fills a pentagram by either rule', () {
    final star = Float64List(10);
    for (var i = 0; i < 5; i++) {
      final angle = math.pi / 2 + i * 4 * math.pi / 5;
      star[i * 2] = math.cos(angle) * 10;
      star[i * 2 + 1] = math.sin(angle) * 10;
    }
    final nonzero = resolveFill([star]);
    final evenOdd = resolveFill([star], evenOdd: true);
    // Nonzero fills the center pentagon; even-odd leaves it empty.
    final pentagon = _area(evenOdd) < _area(nonzero);
    expect(pentagon, isTrue);
    expect(nonzero, hasLength(1));
    expect(evenOdd, hasLength(5));
    for (final p in [...nonzero, ...evenOdd]) {
      expect(_triangulatedArea(p), closeTo(_area([p]), 1e-9));
    }
  });

  test('splits a bowtie into its two triangles', () {
    final bowtie = Float64List.fromList([0, 0, 10, 10, 10, 0, 0, 10]);
    final result = resolveFill([bowtie]);
    expect(result, hasLength(2));
    expect(_area(result), closeTo(50, 1e-9));
  });

  test('keeps squares touching at a corner apart', () {
    final result = resolveFill([_rect(0, 0, 10, 10), _rect(10, 10, 20, 20)]);
    expect(result, hasLength(2));
    expect(_area(result), closeTo(200, 1e-9));
  });

  test('merges rectangles sharing an edge', () {
    final result = resolveFill([_rect(0, 0, 10, 10), _rect(10, 0, 20, 10)]);
    expect(result, hasLength(1));
    expect(_area(result), closeTo(200, 1e-9));
  });

  test('keeps a hole that touches its outer ring', () {
    final result = resolveFill([
      _rect(0, 0, 10, 10),
      _rect(0, 3, 4, 7, ccw: false),
    ]);
    expect(_area(result), closeTo(84, 1e-9));
    for (final p in result) {
      expect(_triangulatedArea(p), closeTo(_area([p]), 1e-9));
    }
  });

  test('keeps an island inside a hole', () {
    final result = resolveFill([
      _rect(0, 0, 30, 30),
      _rect(5, 5, 25, 25, ccw: false),
      _rect(10, 10, 20, 20),
    ]);
    expect(result, hasLength(2));
    expect(_area(result), closeTo(900 - 400 + 100, 1e-9));
  });

  test('large overlapping rings resolve to their union quickly', () {
    Float64List circle(double cx, int n) {
      final xy = Float64List(n * 2);
      for (var i = 0; i < n; i++) {
        final a = i * 2 * math.pi / n;
        xy[i * 2] = cx + 100 * math.cos(a);
        xy[i * 2 + 1] = 100 * math.sin(a);
      }
      return xy;
    }

    final rings = [circle(0, 4000), circle(60, 4000)];
    // Best of three: one cold run under parallel test load (JIT warm-up, CPU
    // contention) can exceed the bound without any algorithmic regression.
    late List<RingPolygon> resolved;
    var bestMs = 1 << 30;
    for (var run = 0; run < 3; run++) {
      final watch = Stopwatch()..start();
      resolved = resolveFill(rings);
      watch.stop();
      bestMs = math.min(bestMs, watch.elapsedMilliseconds);
    }
    var area = 0.0;
    for (final p in resolved) {
      area += signedRingArea(p.outer);
      for (final h in p.holes) {
        area += signedRingArea(h);
      }
    }
    // Two circles of radius 100 sixty apart: both less their lens.
    final lens = 2 * 1e4 * math.acos(0.3) - 30 * math.sqrt(4e4 - 3600);
    expect(area, closeTo(2 * math.pi * 1e4 - lens, 0.001 * area));
    // Quadratic crossing and winding tests took seconds here.
    expect(bestMs, lessThan(500));
  });
}
