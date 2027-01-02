import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:scene_3d/src/canvas/polygons.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_scene/src/canvas/path_recovery.dart';

// A segment as built, with its verb, points after its start, and conic
// weight.
typedef _Segment = (PathVerb, List<double>, double);

_Segment _line(double x, double y) => (PathVerb.line, [x, y], 1);
_Segment _quad(double cx, double cy, double x, double y) =>
    (PathVerb.quad, [cx, cy, x, y], 1);
_Segment _conic(double cx, double cy, double x, double y, double w) =>
    (PathVerb.conic, [cx, cy, x, y], w);
_Segment _cubic(
  double c1x,
  double c1y,
  double c2x,
  double c2y,
  double x,
  double y,
) => (PathVerb.cubic, [c1x, c1y, c2x, c2y, x, y], 1);

ui.Path _build(
  double x,
  double y,
  List<_Segment> segments, {
  bool close = false,
  double scale = 1,
}) {
  final path = ui.Path()..moveTo(x * scale, y * scale);
  for (final (verb, p, w) in segments) {
    final s = [for (final v in p) v * scale];
    switch (verb) {
      case PathVerb.line:
        path.lineTo(s[0], s[1]);
      case PathVerb.quad:
        path.quadraticBezierTo(s[0], s[1], s[2], s[3]);
      case PathVerb.conic:
        path.conicTo(s[0], s[1], s[2], s[3], w);
      case PathVerb.cubic:
        path.cubicTo(s[0], s[1], s[2], s[3], s[4], s[5]);
    }
  }
  if (close) path.close();
  return path;
}

// Expects [path] to recover as the segments it was built from, to a
// relative precision of [tolerance].
void _expectRecovers(
  double x,
  double y,
  List<_Segment> segments, {
  bool close = false,
  double scale = 1,
  double dx = 0,
  double dy = 0,
  double tolerance = 2e-5,
}) {
  var path = _build(x, y, segments, close: close, scale: scale);
  if (dx != 0 || dy != 0) path = path.shift(ui.Offset(dx, dy));
  final contours = contoursOfPath(path);
  expect(contours, isNotNull, reason: 'recovered');
  final c = contours!.single;
  expect(c.closed, close);
  expect(c.verbs, [for (final s in segments) s.$1], reason: 'verbs');
  final expected = <double>[
    x * scale + dx,
    y * scale + dy,
    for (final s in segments)
      for (var i = 0; i < s.$2.length; i++)
        s.$2[i] * scale + (i.isEven ? dx : dy),
  ];
  var unit = 0.0;
  for (final v in expected) {
    unit = math.max(unit, v.abs());
  }
  expect(c.points.length, expected.length);
  for (var i = 0; i < expected.length; i++) {
    expect(
      c.points[i],
      closeTo(expected[i], unit * tolerance),
      reason: 'point value $i',
    );
  }
  final weights = [
    for (final s in segments)
      if (s.$1 == PathVerb.conic) s.$3,
  ];
  expect(c.weights.length, weights.length);
  for (var i = 0; i < weights.length; i++) {
    expect(c.weights[i], closeTo(weights[i], tolerance * 10));
  }
}

final _head = <_Segment>[
  _cubic(-0.5, -0.3, -0.7, -0.6, -0.7, -1),
  _cubic(-0.7, -1.3, -0.3, -2, 0, -2),
  _cubic(0.3, -2, 0.7, -1.3, 0.7, -1),
  _cubic(0.7, -0.6, 0.5, -0.3, 0, -0.3),
];

final _body = <_Segment>[
  _cubic(0.2, -0.3, 0.4, -0.2, 0.4, 0.2),
  _cubic(0.4, 0.4, 0.25, 1, 0, 1),
  _cubic(0.6, 1, 0.9, 1.4, 0.9, 1.8),
  _cubic(0.9, 2.6, 0.35, 3.1, 0, 3.1),
  _cubic(-0.35, 3.1, -0.9, 2.6, -0.9, 1.8),
  _cubic(-0.9, 1.4, -0.6, 1, 0, 1),
  _cubic(-0.25, 1, -0.4, 0.4, -0.4, 0.2),
  _cubic(-0.4, -0.2, -0.2, -0.3, 0, -0.3),
];

void main() {
  group('contoursOfPath', () {
    for (final (scale, dx, dy) in [
      (1.0, 0.0, 0.0),
      (14.0, 80.0, 12.0),
      (22.0, 30.0, 50.0),
      (40.0, 0.0, 0.0),
      (400.0, 0.0, 0.0),
    ]) {
      test('recovers smoothly joined cubics at scale $scale', () {
        _expectRecovers(
          0,
          -0.3,
          _head,
          close: true,
          scale: scale,
          dx: dx,
          dy: dy,
        );
      });
      test('recovers cubics with cusps at scale $scale', () {
        _expectRecovers(
          0,
          -0.3,
          _body,
          close: true,
          scale: scale,
          dx: dx,
          dy: dy,
        );
      });
    }

    test('finds the corners of random polylines', () {
      final random = math.Random(3);
      for (var i = 0; i < 300; i++) {
        final scale = [1.0, 40.0, 300.0][i % 3];
        final n = 2 * (3 + random.nextInt(5));
        final xy = <double>[
          for (var k = 0; k < n; k++) (random.nextDouble() - 0.5) * scale,
        ];
        final path = ui.Path()..moveTo(xy[0], xy[1]);
        for (var k = 2; k < xy.length; k += 2) {
          path.lineTo(xy[k], xy[k + 1]);
        }
        final c = contoursOfPath(path)!.single;
        expect(c.verbs, everyElement(PathVerb.line));
        expect(c.points.length, xy.length, reason: 'polyline $i');
        for (var k = 0; k < xy.length; k++) {
          expect(c.points[k], closeTo(xy[k], scale * 1e-5), reason: 'value $k');
        }
      }
    });

    test('a contour through one point twice pinches there exactly', () {
      final c = contoursOfPath(_build(0, -0.3, _body, close: true))!.single;
      // The waist, where the second and sixth cubics end.
      expect(c.points.sublist(36, 38), c.points.sublist(12, 14));
      // Its fill splits there into two loops.
      for (final scale in [1.0, 20.0]) {
        expect(triangulateSimplePolygon(flattenContour(c, scale)), isNotNull);
      }
      // An open contour that returns to its start meets it exactly.
      final loop = contoursOfPath(
        _build(-0.5, -1.1, [
          _cubic(-0.95, -1.1, -0.6, -1.8, -0.3, -1.8),
          _cubic(0, -1.8, 0, -1.1, -0.5, -1.1),
        ]),
      )!.single;
      expect(
        loop.points.sublist(loop.points.length - 2),
        loop.points.sublist(0, 2),
      );
    });

    test('recovers quads, conics and lines together', () {
      _expectRecovers(10, 10, [
        _line(60, 10),
        _quad(90, 10, 90, 40),
        _conic(90, 80, 50, 80, 0.6),
        _line(20, 70),
        _cubic(0, 60, 0, 30, 10, 10),
      ], close: true);
    });

    test('recovers smoothly joined quads', () {
      _expectRecovers(0, 0, [
        _quad(50, 0, 50, 50),
        _quad(50, 100, 100, 100),
        _quad(150, 100, 150, 150),
      ]);
    });

    test('recovers an open conic arc', () {
      _expectRecovers(100, 0, [_conic(100, 100, 0, 100, math.sqrt1_2)]);
    });

    test('recovers a pie slice of arcs', () {
      // A quarter arc then the rest of the sweep, as Skia builds arcs, and
      // the closing line back to the center.
      final path = ui.Path()
        ..moveTo(200, 40)
        ..arcTo(const ui.Rect.fromLTWH(165, 5, 70, 70), -0.4, 2.1, false)
        ..close();
      final c = contoursOfPath(path)!.single;
      expect(c.verbs, [PathVerb.line, PathVerb.conic, PathVerb.conic]);
      expect(c.closed, isTrue);
      expect(c.weights[0], closeTo(math.sqrt1_2, 1e-5));
      expect(c.weights[1], closeTo(math.cos((2.1 - math.pi / 2) / 2), 1e-5));
      for (final (i, angle) in [(7, -0.4 + math.pi / 2), (11, -0.4 + 2.1)]) {
        expect(c.points[i - 1], closeTo(200 + 35 * math.cos(angle), 1e-3));
        expect(c.points[i], closeTo(40 + 35 * math.sin(angle), 1e-3));
      }
    });

    test('recovers a conic of many pieces with a low weight', () {
      _expectRecovers(0, 0, [_conic(150, 0, 150, 150, 0.32)]);
    });

    test('recovers a curve smaller than a unit in two pieces', () {
      _expectRecovers(0.2970457430690864, -0.17732425736823998, [
        _cubic(
          0.05475622384701351,
          -0.27556390006468723,
          -0.36508535713642387,
          0.4495564375900931,
          -0.31191232843505945,
          -0.18460972295364586,
        ),
      ]);
    });

    test('recovers a long cubic of nearly even pieces', () {
      // Thirty-two pieces whose rates barely differ, so a window across
      // several of them still fits one piece within the noise.
      _expectRecovers(0, 1240, [_cubic(-140, 1240, -360, 1040, -360, 720)]);
    });

    test('recovers a tiny curve between longer ones', () {
      // Even samples across a window from the tiny curve's start can all
      // land on the next curve and fit it.
      for (final (length, amplitude) in [(0.03, 0.005), (0.05, 0.004)]) {
        _expectRecovers(-48, 30, [
          _cubic(-47.3, 30.1, -46.6, 30.6, -46, 31),
          _cubic(
            -46 + length / 3,
            31 + amplitude,
            -46 + length * 2 / 3,
            31 - amplitude,
            -46 + length,
            31,
          ),
          _cubic(
            -46 + length + 0.6,
            31.2,
            -46 + length + 1.4,
            32,
            -46 + length + 2,
            33,
          ),
          _line(-48, 36),
        ], close: true);
      }
    });

    test('ends a curve of several pieces at the corner after it', () {
      // Sliding the end along its tangent barely moves the samples, so
      // the corner places it.
      _expectRecovers(0, 0, [
        _cubic(60, 0, 100, 30, 120, 80),
        _cubic(125, 70, 136, 62, 150, 60),
        _line(150, 120),
      ], close: true);
    });

    test('keeps a short segment closing a contour after a curve', () {
      _expectRecovers(-40, 10, [
        _line(-40, -20),
        _cubic(-20, -40, 10, -30, 25, 9.2),
        _cubic(20, 20, 0, 15, -40, 10.002),
      ], close: true);
    });

    test('keeps control points that sit on a curve end', () {
      // Spikes whose cubics have a control point on the tip, as SVG shapes
      // often do. The engine strokes each tip along the other control point,
      // so one a little off the tip would turn the join.
      for (final scale in [1.0, 0.2, 3.0]) {
        final path = _build(
          319.816,
          613.75,
          [
            _cubic(319.816, 613.75, 286.963, 527.452, 282.937, 458.246),
            _cubic(244.744, 516.178, 173.033, 574.644, 173.033, 574.644),
            _cubic(173.033, 574.644, 187.838, 483.47, 219.087, 421.527),
            _cubic(156.955, 452.681, 65.5148, 467.425, 65.5148, 467.425),
            _line(200, 300),
            _line(320, 400),
          ],
          close: true,
          scale: scale,
        );
        final c = contoursOfPath(path)!.single;
        final p = c.points;
        var onEnd = 0;
        var at = 0;
        for (final verb in c.verbs) {
          final n = verbPoints(verb) * 2;
          if (verb == PathVerb.cubic) {
            for (final (control, end) in [(at + 2, at), (at + 4, at + 6)]) {
              final dx = (p[control] - p[end]).abs();
              final dy = (p[control + 1] - p[end + 1]).abs();
              if (dx == 0 && dy == 0) {
                onEnd++;
              } else {
                expect(math.max(dx, dy), greaterThan(scale * 1e-2));
              }
            }
          }
          at += n;
        }
        expect(onEnd, 4, reason: 'scale $scale');
      }
    });

    test('recovers long spikes leaving their start at rest', () {
      // Each cubic's first control point sits on its start, and at this
      // size Skia splits it into many pieces, so its guess doubles from a
      // small first piece several times.
      for (final (x, y, c2x, c2y, ex, ey) in const [
        (-519.79937, 301.12284, -400.14621, 155.02108, -281.44938, 77.24884),
        (-0.38, 600.0, -67.48, 423.73, -75.7, 282.37),
        (-600.0, 2.25, -374.08, -83.32, -228.23, -72.75),
      ]) {
        _expectRecovers(x, y, [_cubic(x, y, c2x, c2y, ex, ey)]);
      }
    });

    test('ends a closed contour at a closing line shorter than a float', () {
      // Long enough that a float step near its end is 2.4e-4, more than
      // the closing line, which meets the last curve at a corner.
      final path = _build(0, -600, [
        _cubic(331, -600, 600, -331, 600, 0),
        _cubic(600, 331, 331, 600, 0, 600),
        _cubic(-331, 600, -600, 331, -600, 0),
        _cubic(-600, -331, -331, -600.0001, 0, -600.0001),
      ], close: true);
      final contour = contoursOfPath(path)!.single;
      expect(contour.verbs, List.filled(4, PathVerb.cubic));
    });

    test('recovers arcs added by addArc', () {
      final path = ui.Path()
        ..addArc(const ui.Rect.fromLTWH(0, 0, 200, 120), 0.3, 1.2);
      final c = contoursOfPath(path)!.single;
      expect(c.verbs, [PathVerb.conic]);
      expect(c.weights.single, closeTo(math.cos(0.6), 1e-4));
    });

    test('gives a rounded rect built with equal radii equal radii', () {
      // The engine draws a rounded rect with unequal corners another way.
      for (final (size, radius) in [
        (600.0, 150.0),
        (100.0, 25.0),
        (37.0, 5.5),
      ]) {
        final path =
            (ui.Path()..addRRect(
                  ui.RRect.fromRectAndRadius(
                    ui.Rect.fromLTWH(0, 0, size, size),
                    ui.Radius.circular(radius),
                  ),
                ))
                .shift(ui.Offset(-size / 2, -size / 2));
        final r = roundRectOfContours(contoursOfPath(path)!)!;
        final radii = [
          r.tlRadiusX, r.tlRadiusY, r.trRadiusX, r.trRadiusY, //
          r.brRadiusX, r.brRadiusY, r.blRadiusX, r.blRadiusY,
        ];
        expect(radii.toSet(), hasLength(1), reason: 'size $size');
        expect(radii.first, closeTo(radius, size * 1e-5));
      }
    });

    test('finds ovals and rounded rects, axis-aligned only', () {
      const rect = ui.Rect.fromLTRB(10, 20, 110, 80);
      final oval = contoursOfPath(ui.Path()..addOval(rect))!;
      expect(oval.single.verbs, List.filled(4, PathVerb.conic));
      final found = ovalOfContours(oval)!;
      for (final (a, b) in [
        (found.left, rect.left),
        (found.top, rect.top),
        (found.right, rect.right),
        (found.bottom, rect.bottom),
      ]) {
        expect(a, closeTo(b, 1e-3));
      }

      final rrect = ui.RRect.fromRectAndCorners(
        rect,
        topLeft: const ui.Radius.circular(8),
        topRight: const ui.Radius.elliptical(20, 10),
        bottomRight: const ui.Radius.circular(4),
        bottomLeft: const ui.Radius.elliptical(6, 12),
      );
      final rounded = contoursOfPath(ui.Path()..addRRect(rrect))!;
      expect(ovalOfContours(rounded), isNull);
      final r = roundRectOfContours(rounded)!;
      for (final (a, b) in [
        (r.left, rrect.left),
        (r.top, rrect.top),
        (r.right, rrect.right),
        (r.bottom, rrect.bottom),
        (r.tlRadiusX, 8.0),
        (r.tlRadiusY, 8.0),
        (r.trRadiusX, 20.0),
        (r.trRadiusY, 10.0),
        (r.brRadiusX, 4.0),
        (r.blRadiusX, 6.0),
        (r.blRadiusY, 12.0),
      ]) {
        expect(a, closeTo(b, 1e-3));
      }

      final rotation = Float64List.fromList([
        math.cos(0.4), math.sin(0.4), 0, 0, //
        -math.sin(0.4), math.cos(0.4), 0, 0, //
        0, 0, 1, 0, //
        0, 0, 0, 1,
      ]);
      final turned = contoursOfPath(
        (ui.Path()..addRRect(rrect)).transform(rotation),
      )!;
      expect(roundRectOfContours(turned), isNull);
      expect(
        ovalOfContours(
          contoursOfPath((ui.Path()..addOval(rect)).transform(rotation))!,
        ),
        isNull,
      );
    });
  });

  group('PathRecovery', () {
    test('recovers a segment at a time as it does at once', () {
      final path =
          _build(0, 0, [
              _line(40, 0),
              _cubic(60, 0, 100, 30, 120, 80),
              _quad(90, 120, 40, 100),
              _conic(10, 90, 0, 50, 0.7),
            ], close: true)
            ..addOval(const ui.Rect.fromLTWH(150, 10, 40, 30))
            ..moveTo(200, 0)
            ..lineTo(240, 10)
            ..cubicTo(250, 40, 220, 60, 200, 80);
      final whole = contoursOfPath(path)!;
      final recovery = PathRecovery(path);
      // A watch past its limit leaves one segment a call.
      final watch = Stopwatch()..start();
      var calls = 1;
      while (!recovery.resume(watch, -1)) {
        expect(recovery.contours, isNull);
        calls++;
      }
      final sliced = recovery.contours!;
      expect(
        calls,
        greaterThanOrEqualTo(whole.fold<int>(0, (n, c) => n + c.verbs.length)),
      );
      expect(sliced, hasLength(whole.length));
      for (var i = 0; i < whole.length; i++) {
        expect(sliced[i].points, whole[i].points);
        expect(sliced[i].verbs, whole[i].verbs);
        expect(sliced[i].weights, whole[i].weights);
        expect(sliced[i].closed, whole[i].closed);
      }
    });
  });

  group('flattenContour', () {
    test('divides curves by Wang\'s formula at the scale', () {
      final contour = contoursOfPath(
        _build(0, 0, [_quad(50, 0, 50, 50)]),
      )!.single;
      for (final scale in [1.0, 4.0]) {
        final polygon = flattenContour(contour, scale);
        // sqrt(scale * |p0 - 2 p1 + p2|), the second difference 50 * sqrt2.
        final count = math.sqrt(scale * 50 * math.sqrt2).ceil();
        expect(polygon.length, (count + 1) * 2);
        // Even steps of the parameter.
        final t = 1 / count;
        final u = 1 - t;
        expect(polygon[2], closeTo(2 * 50 * u * t + 50 * t * t, 1e-3));
      }
    });

    PathContour curve(PathVerb verb, List<double> points) => PathContour(
      Float64List.fromList(points),
      [verb],
      Float64List(0),
      closed: false,
    );

    test('a flat curve is one segment', () {
      // Handles on the ends trace the line, which Wang's formula divides.
      final cubic = curve(PathVerb.cubic, [0, 0, 0, 0, 100, 0, 100, 0]);
      expect(
        curveSubdivisions(PathVerb.cubic, cubic.points, 1, 1),
        greaterThan(17),
      );
      expect(flattenContour(cubic, 1), [0, 0, 100, 0]);
      final quad = curve(PathVerb.quad, [0, 0, 100, 0.01, 100, 0]);
      expect(
        curveSubdivisions(PathVerb.quad, quad.points, 1, 1),
        greaterThan(10),
      );
      expect(flattenContour(quad, 1), [0, 0, 100, 0]);
    });

    test('a flat curve that passes its ends stays divided', () {
      // The first handle sits behind the start, so the curve backs up.
      final cubic = curve(PathVerb.cubic, [0, 0, -10, 0, 100, 0, 100, 0]);
      final count = math.sqrt(3 * 120).ceil();
      expect(flattenContour(cubic, 1).length, (count + 1) * 2);
      // A curve back to its start has no chord.
      final loop = curve(PathVerb.cubic, [0, 0, 40, 0, 40, 0, 0, 0]);
      expect(flattenContour(loop, 1).length, greaterThan(4));
    });

    test('flatness is judged in device pixels', () {
      final cubic = curve(PathVerb.cubic, [0, 0, 30, 0.05, 70, 0.05, 100, 0]);
      expect(flattenContour(cubic, 1), [0, 0, 100, 0]);
      expect(flattenContour(cubic, 4).length, greaterThan(4));
    });

    // The farthest [c] gets from the chord between its ends, sampled.
    double chordDeviation(PathVerb verb, Float64List c) {
      final last = c.length - 2;
      final x0 = c[0], y0 = c[1];
      final cx = c[last] - x0, cy = c[last + 1] - y0;
      final lengthSquared = cx * cx + cy * cy;
      final at = Float64List(2);
      var worst = 0.0;
      for (var k = 0; k <= 512; k++) {
        curvePoint(verb, c, 1, k / 512, at);
        final dx = at[0] - x0, dy = at[1] - y0;
        final t = ((dx * cx + dy * cy) / lengthSquared).clamp(0.0, 1.0);
        final ex = dx - cx * t, ey = dy - cy * t;
        worst = math.max(worst, math.sqrt(ex * ex + ey * ey));
      }
      return worst;
    }

    test('a curve drawn as its chord stays within a sixteenth of a pixel', () {
      const tolerance = 1 / 16;
      final random = math.Random(11);
      var chords = 0, divided = 0;
      var closest = 0.0;
      for (var i = 0; i < 40000; i++) {
        final verb = i.isEven ? PathVerb.cubic : PathVerb.quad;
        final scale = const [0.25, 1.0, 3.0, 32.0][i % 4];
        final x0 = (random.nextDouble() - 0.5) * 1000;
        final y0 = (random.nextDouble() - 0.5) * 1000;
        final angle = random.nextDouble() * 2 * math.pi;
        final length = 1 + random.nextDouble() * 400;
        final ux = math.cos(angle), uy = math.sin(angle);
        final c = <double>[x0, y0];
        for (var k = verb == PathVerb.cubic ? 2 : 1; k > 0; k--) {
          // Along the chord, a little past its ends at times, and off it by
          // a hundredth to ten times the tolerance.
          final along = (random.nextDouble() * 1.2 - 0.1) * length;
          final off =
              tolerance /
              scale *
              math.pow(10, random.nextDouble() * 3 - 2) *
              (random.nextBool() ? 1 : -1);
          c
            ..add(x0 + ux * along - uy * off)
            ..add(y0 + uy * along + ux * off);
        }
        c
          ..add(x0 + ux * length)
          ..add(y0 + uy * length);
        final points = Float64List.fromList(c);
        if (!curveFillsAsChord(verb, points, scale)) {
          divided++;
          continue;
        }
        chords++;
        final deviation = chordDeviation(verb, points) * scale;
        expect(deviation, lessThan(tolerance), reason: 'curve $i');
        closest = math.max(closest, deviation);
      }
      expect(chords, greaterThan(4000));
      expect(divided, greaterThan(4000));
      // The bound is not slack.
      expect(closest, greaterThan(tolerance * 0.9));
    });

    test('the flatness bound is tight', () {
      // A cubic leaves its chord by 3/4 of its handles' height, a quad by
      // half its control point's, and the tolerance at scale 2 is 1/32.
      for (final (verb, limit, c) in [
        (
          PathVerb.cubic,
          4 / 3 / 32,
          (double h) => <double>[0, 0, 30, h, 70, h, 100, 0],
        ),
        (PathVerb.quad, 2 / 32, (double h) => <double>[0, 0, 50, h, 100, 0]),
      ]) {
        final under = Float64List.fromList(c(limit * 0.99));
        final over = Float64List.fromList(c(limit * 1.01));
        expect(curveFillsAsChord(verb, under, 2), isTrue);
        expect(curveFillsAsChord(verb, over, 2), isFalse);
        expect(chordDeviation(verb, under), closeTo(0.99 / 32, 1e-6));
      }
    });

    test('only quads and cubics are drawn as chords', () {
      final flat = Float64List.fromList([0, 0, 50, 0, 100, 0]);
      expect(curveFillsAsChord(PathVerb.conic, flat, 1), isFalse);
      expect(curveFillsAsChord(PathVerb.line, flat, 1), isFalse);
    });
  });

  test('a lone point past the rest of a path is noticed', () {
    final rect = ui.Path()..addRect(const ui.Rect.fromLTWH(0, 0, 10, 10));
    expect(hidesContours(rect, contoursOfPath(rect)), isFalse);
    final dotted = ui.Path()
      ..addRect(const ui.Rect.fromLTWH(0, 0, 10, 10))
      ..moveTo(40, 5)
      ..lineTo(40, 5);
    expect(hidesContours(dotted, contoursOfPath(dotted)), isTrue);
    final dot = ui.Path()
      ..moveTo(3, 4)
      ..lineTo(3, 4);
    expect(hidesContours(dot, contoursOfPath(dot)), isTrue);
  });
}
