import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/canvas/path_contours.dart';
import 'package:flutter_scene/src/canvas/stroke_paths.dart';
import 'package:flutter_test/flutter_test.dart';

// These mirror the stroke vertex tests in the engine's
// impeller/entity/geometry/geometry_unittests.cc, so the strip matches
// Flutter's canvas vertex for vertex.

Float64List _xy(List<double> values) => Float64List.fromList(values);

// One open contour of a single curve from (x, y).
Float64List _strokeCurve(
  PathVerb verb,
  List<double> points, {
  double weight = 1,
  double width = 20,
  ui.StrokeCap cap = ui.StrokeCap.butt,
  ui.StrokeJoin join = ui.StrokeJoin.bevel,
  double miterLimit = 4,
}) => strokeContours(
  [
    PathContour(
      _xy(points),
      [verb],
      _xy([if (verb == PathVerb.conic) weight]),
      closed: false,
    ),
  ],
  width: width,
  join: join,
  cap: cap,
  miterLimit: miterLimit,
  scale: 1,
);

Float64List _stroke(
  List<List<double>> contours, {
  List<bool>? closed,
  double width = 10,
  ui.StrokeCap cap = ui.StrokeCap.butt,
  ui.StrokeJoin join = ui.StrokeJoin.bevel,
  double miterLimit = 4,
  double scale = 1,
}) => strokePolylines(
  [for (final c in contours) _xy(c)],
  closed ?? List.filled(contours.length, false),
  width: width,
  join: join,
  cap: cap,
  miterLimit: miterLimit,
  scale: scale,
);

void _expectPoints(Float64List actual, List<double> expected) {
  expect(actual.length, expected.length, reason: 'vertex count');
  for (var i = 0; i < expected.length; i++) {
    expect(actual[i], closeTo(expected[i], 1e-4), reason: 'value $i');
  }
}

void main() {
  test('alpha coverage fades strokes thinner than a pixel', () {
    expect(strokeAlphaCoverage(0.5, 3), 1);
    expect(strokeAlphaCoverage(0.1, 3), closeTo(0.6, 0.05));
    expect(strokeAlphaCoverage(0.05, 3), closeTo(0.3, 0.05));
    expect(strokeAlphaCoverage(0, 3), 1);
    expect(strokeAlphaCoverage(40, 3), 1);
  });

  test('quadrant divisions follow the engine table', () {
    expect(quadrantDivisions(0), 1);
    expect(quadrantDivisions(1), 2);
    expect(quadrantDivisions(2.3), 4);
    expect(quadrantDivisions(5), 4);
    expect(quadrantDivisions(16), 8);
  });

  test('two separate lines with butt caps', () {
    _expectPoints(
      _stroke([
        [20, 20, 30, 20],
        [120, 20, 130, 20],
      ]),
      [
        20, 25, 20, 15, 30, 25, 30, 15, //
        30, 20, 30, 20, 120, 20, 120, 20, //
        120, 25, 120, 15, 130, 25, 130, 15,
      ],
    );
  });

  test('two separate lines with round caps', () {
    final points = _stroke([
      [20, 20, 30, 20],
      [120, 20, 130, 20],
    ], cap: ui.StrokeCap.round);
    expect(points.length, 80);
    List<double> offset(int step, bool left, bool backwards) {
      final angle = math.pi / 2 * (step / 4);
      final along = 5 * math.cos(angle);
      final across = 5 * math.sin(angle);
      final cx = backwards ? -along : along;
      return [cx, left ? across : -across];
    }

    List<double> at(double x, double y, List<double> o) => [x + o[0], y + o[1]];
    final expected = <double>[];
    for (final x in [20.0, 120.0]) {
      expected
        ..addAll([x - 5, 20])
        ..addAll([
          for (final step in [1, 2, 3]) ...[
            ...at(x, 20, offset(step, true, true)),
            ...at(x, 20, offset(step, false, true)),
          ],
        ])
        ..addAll([x, 25, x, 15, x + 10, 25, x + 10, 15])
        ..addAll([
          for (final step in [3, 2, 1]) ...[
            ...at(x + 10, 20, offset(step, true, false)),
            ...at(x + 10, 20, offset(step, false, false)),
          ],
        ])
        ..addAll([x + 15, 20]);
      if (x == 20) expected.addAll([30, 20, 30, 20, 120, 20, 120, 20]);
    }
    _expectPoints(points, expected);
  });

  test('two separate lines with square caps', () {
    _expectPoints(
      _stroke([
        [20, 20, 30, 20],
        [120, 20, 130, 20],
      ], cap: ui.StrokeCap.square),
      [
        15, 25, 15, 15, 20, 25, 20, 15, 30, 25, 30, 15, 35, 25, 35, 15, //
        30, 20, 30, 20, 120, 20, 120, 20, //
        115, 25, 115, 15, 120, 25, 120, 15, 130, 25, 130, 15, 135, 25, 135, 15,
      ],
    );
  });

  test('bevel joins on right and left turns', () {
    _expectPoints(
      _stroke([
        [20, 20, 30, 20, 30, 30],
      ]),
      [20, 25, 20, 15, 30, 25, 30, 15, 25, 20, 35, 20, 25, 30, 35, 30],
    );
    _expectPoints(
      _stroke([
        [20, 20, 30, 20, 30, 10],
      ]),
      [20, 25, 20, 15, 30, 25, 30, 15, 35, 20, 25, 20, 35, 10, 25, 10],
    );
  });

  test('separate contours are not joined', () {
    _expectPoints(
      _stroke([
        [20, 20, 30, 20],
        [30, 20, 30, 30],
      ]),
      [
        20, 25, 20, 15, 30, 25, 30, 15, //
        30, 20, 30, 20, 30, 20, 30, 20, //
        25, 20, 35, 20, 25, 30, 35, 30,
      ],
    );
  });

  test('miter joins on right and left turns', () {
    _expectPoints(
      _stroke([
        [20, 20, 30, 20, 30, 30],
      ], join: ui.StrokeJoin.miter),
      [20, 25, 20, 15, 30, 25, 30, 15, 35, 15, 25, 20, 35, 20, 25, 30, 35, 30],
    );
    _expectPoints(
      _stroke([
        [20, 20, 30, 20, 30, 10],
      ], join: ui.StrokeJoin.miter),
      [20, 25, 20, 15, 30, 25, 30, 15, 35, 25, 35, 20, 25, 20, 35, 10, 25, 10],
    );
  });

  test('miters stop at the miter limit', () {
    for (var degrees = 10; degrees < 180; degrees += 10) {
      for (var width = 2; width <= 10; width++) {
        final r = degrees * math.pi / 180;
        final dx = math.cos(r), dy = math.sin(r);
        if (math.sqrt((dx - 1) * (dx - 1) + dy * dy) * width < 1) continue;
        final limit = 1 / math.sin((180 - degrees) * math.pi / 180 / 2);
        final path = <double>[20, 20, 30, 20, 30 + dx * 10, 20 + dy * 10];
        final under = _stroke(
          [path],
          width: width.toDouble(),
          join: ui.StrokeJoin.miter,
          miterLimit: limit * 0.99,
        );
        expect(under.length, 16, reason: '$degrees degrees, width $width');
        final over = _stroke(
          [path],
          width: width.toDouble(),
          join: ui.StrokeJoin.miter,
          miterLimit: limit * 1.01,
        );
        expect(over.length, 18, reason: '$degrees degrees, width $width');
        final mx = over[8] - 30, my = over[9] - 20;
        expect(math.sqrt(mx * mx + my * my), lessThan(width * limit * 1.05));
      }
    }
  });

  test('reversals draw no bevel or miter but a round join', () {
    final path = <double>[10, 10, 100, 10, 10, 10];
    expect(_stroke([path], width: 20).length, 16);
    expect(
      _stroke(
        [path],
        width: 20,
        join: ui.StrokeJoin.miter,
        miterLimit: 400,
      ).length,
      16,
    );
    expect(_stroke([path], width: 20, join: ui.StrokeJoin.round).length, 38);
  });

  test('closed contours join back to their start without caps', () {
    // A square traced clockwise (y down), mitered at all four corners.
    _expectPoints(
      _stroke(
        [
          [0, 0, 10, 0, 10, 10, 0, 10],
        ],
        closed: [true],
        width: 2,
        join: ui.StrokeJoin.miter,
        cap: ui.StrokeCap.round,
      ),
      [
        0, 1, 0, -1, 10, 1, 10, -1, //
        11, -1, 9, 0, 11, 0, 9, 10, 11, 10, //
        11, 11, 10, 9, 10, 11, 0, 9, 0, 11, //
        -1, 11, 1, 10, -1, 10, 1, 0, -1, 0, //
        -1, -1, 0, 1, 0, -1,
      ],
    );
  });

  test('a single point draws a cap box', () {
    // Butt caps square a dot by convention.
    for (final cap in [ui.StrokeCap.butt, ui.StrokeCap.square]) {
      _expectPoints(
        _stroke([
          [5, 5],
        ], cap: cap),
        [0, 0, 10, 0, 0, 10, 10, 10],
      );
    }
  });

  test('tiny curves draw their caps', () {
    for (final (verb, points, weight) in [
      (PathVerb.quad, <double>[20, 20, 20.125, 20, 20.25, 20], 1.0),
      (PathVerb.conic, <double>[20, 20, 20.125, 20, 20.25, 20], 0.6),
      (
        PathVerb.cubic,
        <double>[20, 20, 20.0625, 20, 20.125, 20, 20.25, 20],
        1.0,
      ),
    ]) {
      _expectPoints(
        _strokeCurve(
          verb,
          points,
          weight: weight,
          width: 4,
          cap: ui.StrokeCap.square,
        ),
        [
          18,
          22,
          18,
          18,
          20,
          22,
          20,
          18,
          20.25,
          22,
          20.25,
          18,
          22.25,
          22,
          22.25,
          18,
        ],
      );
    }
  });

  test('curves that double back join their pieces round', () {
    // Smooth curves with legs of about 90 need no joins between pieces.
    final quad = _strokeCurve(PathVerb.quad, [10, 10, 100, 10, 100, 100]);
    expect(quad.length, 74 * 2);
    final conic = _strokeCurve(PathVerb.conic, [
      10,
      10,
      100,
      10,
      100,
      100,
    ], weight: 0.9);
    expect(conic.length, 78 * 2);
    final cubic = _strokeCurve(PathVerb.cubic, [
      10,
      10,
      60,
      10,
      100,
      40,
      100,
      90,
    ]);
    expect(cubic.length, 76 * 2);
    // Doubling back within a curve adds a round join whatever the paint's.
    for (final join in ui.StrokeJoin.values) {
      expect(
        _strokeCurve(
          PathVerb.quad,
          [10, 10, 100, 10, 10, 10],
          join: join,
          miterLimit: 400,
        ).length,
        greaterThan(quad.length),
      );
      expect(
        _strokeCurve(
          PathVerb.cubic,
          [10, 10, 60, 10, 100, 40, 60, 10],
          join: join,
          miterLimit: 400,
        ).length,
        greaterThan(cubic.length),
      );
    }
  });

  group('dotStrip', () {
    test('a square dot is one quad, joined to the next by a bridge', () {
      final strip = dotStrip(
        const [ui.Offset(10, 20), ui.Offset(30, 40)],
        2,
        round: false,
        scale: 1,
      );
      expect(strip, [
        8, 18, 12, 18, 8, 22, 12, 22, //
        12, 22, 28, 38, //
        28, 38, 32, 38, 28, 42, 32, 42, //
      ]);
    });

    test('a round dot walks both halves of the circle', () {
      final strip = dotStrip(const [ui.Offset(0, 0)], 3, round: true, scale: 2);
      final divisions = quadrantDivisions(6);
      expect(strip.length, (divisions + 1) * 8);
      // The left end first, then the right end last.
      expect(strip.sublist(0, 4), [-3, 0, -3, 0]);
      expect(strip.sublist(strip.length - 4), [3, 0, 3, 0]);
      for (var i = 0; i < strip.length; i += 2) {
        final d = math.sqrt(strip[i] * strip[i] + strip[i + 1] * strip[i + 1]);
        expect(d, closeTo(3, 1e-9));
      }
    });
  });
}
