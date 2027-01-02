import 'dart:math' as math;

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/path_contours.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

const _color = Rgba.fromArgb32(0xFF3080F0);

// Every contour as (closed, verbs, points, weights).
List<Object> _shape(CanvasPath path) => [
  for (final c in path.contours)
    [
      c.closed,
      [for (final v in c.verbs) v.name],
      [...c.points],
      [...c.weights],
    ],
];

// The length of [path] by [steps] chords a segment.
double _chords(CanvasPath path, {int steps = 20000}) {
  var total = 0.0;
  for (final c in path.contours) {
    var at = 0;
    var conic = 0;
    for (final verb in c.verbs) {
      final n = verbPoints(verb) * 2;
      final p = c.points.sublist(at, at + n + 2);
      final w = verb == PathVerb.conic ? c.weights[conic++] : 1.0;
      final out = c.points.sublist(0, 2);
      var x = p[0], y = p[1];
      for (var i = 1; i <= steps; i++) {
        curvePoint(verb, p, w, i / steps, out);
        total += math.sqrt(math.pow(out[0] - x, 2) + math.pow(out[1] - y, 2));
        (x, y) = (out[0], out[1]);
      }
      at += n;
    }
    if (c.closed) {
      total += math.sqrt(
        math.pow(c.points[at] - c.points[0], 2) +
            math.pow(c.points[at + 1] - c.points[1], 2),
      );
    }
  }
  return total;
}

// A line of 10, a closed square of 40 whose last side is implied, and a
// line of 5.
CanvasPath _three() => CanvasPath()
  ..moveTo(0, 0)
  ..lineTo(10, 0)
  ..moveTo(20, 0)
  ..lineTo(30, 0)
  ..lineTo(30, 10)
  ..lineTo(20, 10)
  ..close()
  ..moveTo(50, 0)
  ..lineTo(50, 5);

CanvasPath _cubic() => CanvasPath()
  ..moveTo(0, 0)
  ..cubicTo(120, -40, -60, 90, 80, 70);

CanvasPath _mixed() => CanvasPath()
  ..moveTo(0, 0)
  ..quadraticBezierTo(40, 80, 90, 10)
  ..conicTo(140, -60, 160, 40, 2.5)
  ..cubicTo(170, 90, 60, 90, 70, 40)
  ..lineTo(0, 30)
  ..close();

void main() {
  group('length', () {
    test('of lines counts the closing line and every contour', () {
      final path = _three();
      expect(path.length, 55);
      expect(path.contourCount, 3);
      expect([for (var i = 0; i < 3; i++) path.contourLength(i)], [10, 40, 5]);
      expect(() => path.contourLength(3), throwsRangeError);
    });

    test('of an empty path is zero', () {
      final path = CanvasPath();
      expect(path.length, 0);
      expect(path.contourCount, 0);
      expect(path.pointAt(3), Vector2.zero());
      expect(path.tangentAt(3), Vector2(1, 0));
      expect((CanvasPath()..addTrimmed(path, 0, 1)).isEmpty, isTrue);
      expect((CanvasPath()..addDashed(path, [1])).isEmpty, isTrue);
    });

    test('of a circle is 2 pi r at any size', () {
      for (final r in [1e-3, 1.0, 40.0, 1e5]) {
        final path = CanvasPath()..addCircle(3, 4, r);
        expect(path.length / (2 * math.pi * r), closeTo(1, 1e-6));
      }
    });

    test('of curves matches a numeric reference', () {
      for (final path in [
        _cubic(),
        _mixed(),
        // A cusp, a loop, and a quadratic doubling back on itself.
        CanvasPath()
          ..moveTo(0, 0)
          ..cubicTo(100, 100, 0, 100, 100, 0),
        CanvasPath()
          ..moveTo(0, 0)
          ..cubicTo(150, 100, -50, 100, 100, 0),
        CanvasPath()
          ..moveTo(0, 0)
          ..quadraticBezierTo(100, 0, 30, 0),
      ]) {
        expect(path.length / _chords(path), closeTo(1, 1e-6));
      }
    });

    test('follows a change to the path', () {
      final path = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(10, 0);
      expect(path.length, 10);
      path.lineTo(10, 5);
      expect(path.length, 15);
      path.reset();
      expect(path.length, 0);
    });
  });

  group('position and direction', () {
    test('run through the contours in order', () {
      final path = _three();
      expect(path.pointAt(-5), Vector2(0, 0));
      expect(path.pointAt(4), Vector2(4, 0));
      // Where contours meet, the later one's start.
      expect(path.pointAt(10), Vector2(20, 0));
      expect(path.pointAt(45), Vector2(20, 5));
      expect(path.tangentAt(45), Vector2(0, -1));
      expect(path.tangentAt(20), Vector2(0, 1));
      expect(path.pointAt(99), Vector2(50, 5));
      expect(path.tangentAt(99), Vector2(0, 1));
    });

    test('go around a circle at an even rate', () {
      final path = CanvasPath()..addCircle(0, 0, 50);
      for (var i = 0; i < 40; i++) {
        final angle = i / 40 * 2 * math.pi;
        final p = path.pointAt(angle * 50), t = path.tangentAt(angle * 50);
        expect(p.x, closeTo(50 * math.cos(angle), 1e-4));
        expect(p.y, closeTo(50 * math.sin(angle), 1e-4));
        expect(t.x, closeTo(-math.sin(angle), 1e-5));
        expect(t.y, closeTo(math.cos(angle), 1e-5));
      }
    });

    test('write to the vector given', () {
      final out = Vector2.zero();
      expect(_three().pointAt(4, out), same(out));
      expect(out, Vector2(4, 0));
      expect(_three().tangentAt(20, out), same(out));
      expect(out, Vector2(0, 1));
    });

    test('point along a curve whose control points sit on its ends', () {
      final path = CanvasPath()
        ..moveTo(0, 0)
        ..cubicTo(0, 0, 30, 40, 30, 40);
      for (final d in [0.0, 25.0, 50.0]) {
        expect(path.tangentAt(d).x, closeTo(0.6, 1e-5));
        expect(path.tangentAt(d).y, closeTo(0.8, 1e-5));
      }
    });
  });

  group('addTrimmed', () {
    test('takes nothing at 0 and the whole path at its length', () {
      for (final path in [_three(), _mixed(), _cubic()]) {
        expect((CanvasPath()..addTrimmed(path, 0, 0)).isEmpty, isTrue);
        final all = CanvasPath()..addTrimmed(path, 0, path.length);
        expect(_shape(all), _shape(path));
        final past = CanvasPath()..addTrimmed(path, -9, path.length + 9);
        expect(_shape(past), _shape(path));
      }
    });

    test('crosses contours without joining them', () {
      final piece = CanvasPath()..addTrimmed(_three(), 6, 25);
      expect(_shape(piece), [
        [
          false,
          ['line'],
          [6, 0, 10, 0],
          <double>[],
        ],
        [
          false,
          ['line', 'line'],
          [20, 0, 30, 0, 30, 5],
          <double>[],
        ],
      ]);
      // A contour wholly inside stays closed.
      final around = CanvasPath()..addTrimmed(_three(), 6, 52);
      expect([for (final c in around.contours) c.closed], [false, true, false]);
      expect(around.length, 46);
      // Ending where a contour ends leaves no speck of the next.
      expect((CanvasPath()..addTrimmed(_three(), 0, 10)).contourCount, 1);
    });

    test('inside one curve keeps its kind, on the curve', () {
      final curves = {
        PathVerb.quad: CanvasPath()
          ..moveTo(0, 0)
          ..quadraticBezierTo(40, 80, 90, 10),
        PathVerb.conic: CanvasPath()
          ..moveTo(0, 0)
          ..conicTo(140, -60, 160, 40, 2.5),
        PathVerb.cubic: _cubic(),
      };
      curves.forEach((verb, path) {
        final a = path.length * 0.3, b = path.length * 0.65;
        final piece = CanvasPath()..addTrimmed(path, a, b);
        expect(piece.contours.single.verbs, [verb]);
        expect(piece.length, closeTo(b - a, 1e-4));
        // The piece is the curve itself, not only at its ends.
        for (var i = 0; i <= 8; i++) {
          final d = (b - a) * i / 8;
          final on = path.pointAt(a + d), at = piece.pointAt(d);
          expect(at.distanceTo(on), lessThan(1e-3));
        }
      });
    });

    test('covers every span of a mixed path at its length', () {
      final path = _mixed();
      final random = math.Random(4);
      final piece = CanvasPath();
      for (var i = 0; i < 300; i++) {
        final a = random.nextDouble() * path.length;
        final b = random.nextDouble() * path.length;
        piece
          ..reset()
          ..addTrimmed(path, a, b);
        final span = a <= b ? b - a : path.length - a + b;
        expect(piece.length, closeTo(span, path.length * 2e-6));
        expect(piece.contourCount, 1);
      }
    });

    test('wraps when the start is past the end', () {
      // Unbroken around a closed contour.
      final square = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(10, 0)
        ..lineTo(10, 10)
        ..lineTo(0, 10)
        ..close();
      final corner = CanvasPath()..addTrimmed(square, 36, 3);
      expect(corner.contours.single.closed, isFalse);
      expect(corner.contours.single.points, [0, 4, 0, 0, 3, 0]);
      // From the very end it starts over.
      final top = CanvasPath()..addTrimmed(square, 40, 3);
      expect(top.contours.single.points, [0, 0, 3, 0]);
      // In two pieces otherwise.
      final apart = CanvasPath()..addTrimmed(_three(), 52, 3);
      expect(apart.contourCount, 2);
      expect(apart.contours.first.points, [50, 2, 50, 5]);
      expect(apart.contours.last.points, [0, 0, 3, 0]);
    });

    test('appends, and can append a path to itself', () {
      final path = CanvasPath()
        ..moveTo(0, 0)
        ..lineTo(10, 0);
      path.addTrimmed(path, 2, 6);
      expect(path.contourCount, 2);
      expect(path.length, 14);
    });

    test('into a reused path equals into a fresh one', () {
      final path = _mixed();
      final reused = CanvasPath()..fillBuffers();
      for (var i = 20; i >= 0; i--) {
        final end = path.length * i / 20;
        reused
          ..reset()
          ..addTrimmed(path, 5, end);
        expect(_shape(reused), _shape(CanvasPath()..addTrimmed(path, 5, end)));
      }
    });

    test('contours read before a reset keep their points', () {
      final path = CanvasPath()
        ..moveTo(1, 2)
        ..lineTo(3, 4);
      final before = path.contours;
      path
        ..reset()
        ..moveTo(5, 6)
        ..quadraticBezierTo(7, 8, 9, 10);
      expect(before.single.points, [1, 2, 3, 4]);
      expect(before.single.verbs, [PathVerb.line]);
    });
  });

  group('addDashed', () {
    CanvasPath line(double length) => CanvasPath()
      ..moveTo(0, 0)
      ..lineTo(length, 0);
    List<List<double>> spans(CanvasPath path) => [
      for (final c in path.contours) [c.points[0], c.points[2]],
    ];

    test('alternates dashes and gaps from the phase', () {
      final dashed = CanvasPath()..addDashed(line(20), [6, 2]);
      expect(spans(dashed), [
        [0, 6],
        [8, 14],
        [16, 20],
      ]);
      final moved = CanvasPath()..addDashed(line(20), [6, 2], phase: 4);
      expect(spans(moved), [
        [0, 2],
        [4, 10],
        [12, 18],
      ]);
      final back = CanvasPath()..addDashed(line(20), [6, 2], phase: -12);
      expect(spans(back), spans(moved));
      // An odd pattern swaps dashes and gaps each time around.
      final odd = CanvasPath()..addDashed(line(12), [3]);
      expect(spans(odd), [
        [0, 3],
        [6, 9],
      ]);
    });

    test('starts over on every contour and joins over a closed start', () {
      final path = _three();
      final dashed = CanvasPath()..addDashed(path, [6, 6], phase: 2);
      // The square's dashes start 4 in, and its last one runs through its
      // start.
      expect(dashed.contours[0].points, [0, 0, 4, 0]);
      expect(dashed.contours.last.points, [50, 0, 50, 4]);
      final joined = dashed.contours[dashed.contourCount - 2];
      expect(joined.points, [20, 6, 20, 0, 24, 0]);
      expect(joined.closed, isFalse);
    });

    test('a dash longer than the contour keeps it whole', () {
      final circle = CanvasPath()..addCircle(0, 0, 5);
      final dashed = CanvasPath()..addDashed(circle, [100, 5]);
      expect(_shape(dashed), _shape(circle));
    });

    test('a dash of zero draws a dot under a round cap', () {
      final dots = CanvasPath()..addDashed(line(25), [0, 10]);
      expect(spans(dots), [
        [0, 0],
        [10, 10],
        [20, 20],
      ]);
      final list = DrawList2D();
      list.drawCanvasPath(dots, _color, strokeWidth: 4, cap: StrokeCap2D.round);
      final (left, top, right, bottom) = list.records.layerBounds()!;
      expect(left, closeTo(-2, 0.2));
      expect(top, closeTo(-2, 0.2));
      expect(right, closeTo(22, 0.2));
      expect(bottom, closeTo(2, 0.2));
    });

    test('rejects patterns with no length', () {
      for (final bad in <List<double>>[
        [],
        [0, 0],
        [3, -1],
        [double.nan],
        [double.infinity],
      ]) {
        expect(
          () => CanvasPath().addDashed(line(5), bad),
          throwsArgumentError,
          reason: '$bad',
        );
      }
      // One too fine to walk draws solid.
      final fine = CanvasPath()..addDashed(line(20), [1e-9, 1e-9]);
      expect(spans(fine), [
        [0, 20],
      ]);
    });
  });
}

extension on CanvasPath {
  // Leaves the buffers longer than what follows needs.
  void fillBuffers() {
    for (var i = 0; i < 40; i++) {
      addCircle(i * 3, 0, 5);
    }
    conicTo(1, 2, 3, 4, 0.5);
  }
}
