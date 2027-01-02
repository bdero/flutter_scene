import 'dart:math' as math;

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/canvas/path_contours.dart';

const _color = Rgba.fromArgb32(0xFF3080F0);
const _oval = Rect2D.fromLTRB(-30, 10, 50, 70);
const _center = (10.0, 40.0);

// Every flattened point as an angle, checking it lies on [_oval].
List<double> _angles(PathContour contour) {
  final points = flattenContour(contour, 8);
  return [
    for (var i = 0; i < points.length; i += 2)
      () {
        final x = (points[i] - _center.$1) / 40;
        final y = (points[i + 1] - _center.$2) / 30;
        expect(math.sqrt(x * x + y * y), closeTo(1, 1e-12));
        return math.atan2(y, x);
      }(),
  ];
}

// The total turn along [angles], in either direction.
double _turned(List<double> angles) {
  var total = 0.0;
  for (var i = 1; i < angles.length; i++) {
    final step = angles[i] - angles[i - 1];
    total += math.atan2(math.sin(step), math.cos(step));
  }
  return total;
}

void main() {
  test('an arc lies on its ellipse and turns by its sweep', () {
    for (final start in [0.0, 0.7, -math.pi / 2, 9.0]) {
      for (final sweep in [0.01, 1.0, math.pi / 2, 4.0, 7.0, 20.0]) {
        for (final sign in [1, -1]) {
          final turn = sweep * sign;
          final path = CanvasPath()..arcTo(_oval, start, turn);
          final contour = path.contours.single;
          expect(contour.closed, isFalse);
          expect(contour.verbs.every((v) => v == PathVerb.conic), isTrue);
          expect(
            contour.verbs,
            hasLength((sweep / (math.pi / 2) - 1e-9).ceil()),
          );
          expect(_turned(_angles(contour)), closeTo(turn, 1e-9));
          final p = contour.points;
          expect(p[0], 10 + 40 * math.cos(start));
          expect(p[1], 40 + 30 * math.sin(start));
          expect(p[p.length - 2], 10 + 40 * math.cos(start + turn));
          expect(p[p.length - 1], 40 + 30 * math.sin(start + turn));
        }
      }
    }
  });

  test('arcTo joins with a line, or starts over when forced', () {
    final joined = CanvasPath()
      ..moveTo(0, 0)
      ..arcTo(_oval, 0, 1);
    expect(joined.contours.single.verbs, [PathVerb.line, PathVerb.conic]);
    expect(joined.contours.single.points.sublist(0, 4), [0, 0, 50, 40]);

    final forced = CanvasPath()
      ..moveTo(0, 0)
      ..lineTo(5, 5)
      ..arcTo(_oval, 0, 1, forceMoveTo: true);
    expect(forced.contours, hasLength(2));
    expect(forced.contours.last.verbs, [PathVerb.conic]);

    // Arcs that already meet need no line between them.
    final continued = CanvasPath()
      ..arcTo(_oval, 0, 1)
      ..arcTo(_oval, 1, 1);
    expect(continued.contours.single.verbs, [PathVerb.conic, PathVerb.conic]);
  });

  test('arcTo with nothing to trace only moves', () {
    final path = CanvasPath()
      ..moveTo(0, 0)
      ..arcTo(_oval, 0, 0)
      ..arcTo(const Rect2D.fromLTRB(3, 4, 3, 4), 0, 1);
    expect(path.contours.single.points, [0, 0, 50, 40, 3, 4]);
  });

  test('addArc closes at a full turn and draws nothing for none', () {
    expect((CanvasPath()..addArc(_oval, 1, 0)).isEmpty, isTrue);
    final open = CanvasPath()..addArc(_oval, -math.pi / 2, 6);
    expect(open.contours.single.closed, isFalse);
    for (final sweep in [2 * math.pi, -2 * math.pi, 50.0]) {
      final full = CanvasPath()..addArc(_oval, 0.3, sweep);
      final contour = full.contours.single;
      expect(contour.closed, isTrue);
      expect(contour.verbs, hasLength(4));
      final p = contour.points;
      expect((p[p.length - 2], p[p.length - 1]), (p[0], p[1]));
      expect(
        _turned(_angles(contour)),
        closeTo(2 * math.pi * sweep.sign, 1e-9),
      );
    }
  });

  test('an oval and a circle are recognized as ovals', () {
    final oval = CanvasPath()..addOval(_oval);
    expect(ovalOfContours(oval.contours), _oval);
    expect(oval.getBounds(), _oval);
    expect(_turned(_angles(oval.contours.single)), closeTo(2 * math.pi, 1e-9));
    final circle = CanvasPath()..addCircle(10, 20, 5);
    expect(
      ovalOfContours(circle.contours),
      const Rect2D.fromLTRB(5, 15, 15, 25),
    );
  });

  test('a stroked full ring reaches half its width past the circle', () {
    const ring = Rect2D.fromLTRB(-40, -40, 40, 40);
    for (final path in [
      CanvasPath()..addArc(ring, -math.pi / 2, 2 * math.pi),
      CanvasPath()..addArc(ring, 0.4, 2 * math.pi),
      CanvasPath()..addCircle(0, 0, 40),
    ]) {
      final list = DrawList2D();
      expect(list.drawCanvasPath(path, _color, strokeWidth: 8), isTrue);
      final (left, top, right, bottom) = list.records.layerBounds()!;
      for (final (edge, expected) in [
        (left, -44),
        (top, -44),
        (right, 44),
        (bottom, 44),
      ]) {
        expect(edge, closeTo(expected, 0.3));
      }
    }
  });

  test('an arc becomes a dart:ui path of the same length', () {
    final path = CanvasPath()..arcTo(const Rect2D.fromLTRB(0, 0, 80, 80), 1, 9);
    final length = path.toPath().computeMetrics().single.length;
    // Path metrics measure curves by chords, a little short.
    expect(length, closeTo(40 * 9, 1));
  });
}
