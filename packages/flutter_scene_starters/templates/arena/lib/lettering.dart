import 'dart:math' as math;

import 'package:flutter_scene/canvas.dart';
import 'package:vector_math/vector_math.dart';

/// The book's display hand, capitals cut the way the old island scribes cut
/// theirs, with straight strokes, a broad nib and a flare where each ends.
///
/// A letter is its strokes, on a unit of height with x to the right and y up
/// from the line, so it can be written on and taken back stroke by stroke.
class Glyph {
  Glyph(String strokes) : _strokes = _parse(strokes);

  final List<List<Vector2>> _strokes;
  final Map<double, CanvasPath> _whole = {};
  final CanvasPath _part = CanvasPath();

  static const double _nib = 0.155;
  static const double _thin = 0.08;

  /// How wide it stands, its strokes included.
  late final double width =
      _nib +
      _strokes.expand((stroke) => stroke).map((p) => p.x).reduce(math.max);

  // Points as x,y in hundredths with a slash between, and strokes set apart.
  static List<List<Vector2>> _parse(String strokes) => [
    for (final stroke in strokes.split(' '))
      [
        for (final point in stroke.split('/'))
          Vector2(
            int.parse(point.split(',')[0]) / 100,
            int.parse(point.split(',')[1]) / 100,
          ),
      ],
  ];

  /// The first [share] of every stroke, its foot on y 0 and y running down.
  /// [weight] scales the nib.
  CanvasPath part(double share, {double weight = 1}) {
    if (share >= 1) {
      return _whole[weight] ??= _write(CanvasPath(), 1, weight);
    }
    return _write(_part..reset(), share, weight);
  }

  CanvasPath _write(CanvasPath path, double share, double weight) {
    for (final stroke in _strokes) {
      final closed = stroke.first == stroke.last;
      var left = share * _long(stroke);
      // A stroke only begun has a smaller flare.
      final reach = math.min(1.0, left / 0.5);
      for (var i = 0; i + 1 < stroke.length && left > 0; i++) {
        final (from, to) = (stroke[i], stroke[i + 1]);
        final long = from.distanceTo(to);
        final end = left < long ? from + (to - from) * (left / long) : to;
        left -= long;
        _hull(path, from, end, weight, weight);
        if (closed) continue;
        // The nib is pressed where a stroke begins and where it leaves off.
        final along = (end - from)..normalize();
        if (i == 0 && _free(from, stroke)) {
          _press(path, from, along * reach, weight);
        }
        if ((left <= 0 || i + 2 == stroke.length) && _free(end, stroke)) {
          _press(path, end, -along * reach, weight);
        }
      }
    }
    return path;
  }

  void _press(CanvasPath path, Vector2 at, Vector2 along, double weight) {
    final waist = at + along * 0.1;
    _hull(path, at, waist, weight * 1.5, weight * 1.16);
    _hull(path, waist, at + along * 0.3, weight * 1.16, weight);
  }

  // Whether a stroke ends here on its own, and not against another.
  bool _free(Vector2 end, List<Vector2> stroke) => !_strokes.any(
    (other) => !identical(other, stroke) && _distance(end, other) < 0.05,
  );

  static double _distance(Vector2 p, List<Vector2> stroke) {
    var least = double.infinity;
    for (var i = 0; i + 1 < stroke.length; i++) {
      final (a, b) = (stroke[i], stroke[i + 1]);
      final t = (p - a).dot(b - a) / (b - a).length2;
      least = math.min(least, p.distanceTo(a + (b - a) * t.clamp(0.0, 1.0)));
    }
    return least;
  }

  static double _long(List<Vector2> stroke) {
    var long = 0.0;
    for (var i = 0; i + 1 < stroke.length; i++) {
      long += stroke[i].distanceTo(stroke[i + 1]);
    }
    return long;
  }

  // What the nib covers between two points, held a little aslant.
  static void _hull(CanvasPath path, Vector2 a, Vector2 b, double m, double n) {
    final points = [
      for (final (at, size) in [(a, m), (b, n)])
        for (final (x, y) in const [(-1, -1), (-1, 1), (1, -1), (1, 1)])
          Vector2(
            at.x + _nib / 2 + (x * _nib / 2) * size,
            -at.y + (y * _thin - x * 0.03) / 2 * size,
          ),
    ]..sort((p, q) => p.x != q.x ? p.x.compareTo(q.x) : p.y.compareTo(q.y));
    List<Vector2> side(Iterable<Vector2> walk) {
      final kept = <Vector2>[];
      for (final p in walk) {
        while (kept.length > 1 &&
            (kept.last - kept[kept.length - 2]).cross(p - kept.last) <= 0) {
          kept.removeLast();
        }
        kept.add(p);
      }
      return kept..removeLast();
    }

    final around = [...side(points), ...side(points.reversed)];
    path.moveTo(around.first.x, around.first.y);
    for (final p in around.skip(1)) {
      path.lineTo(p.x, p.y);
    }
    path.close();
  }

  /// The red dots scribes set around a great initial, [away] from its strokes
  /// and [gap] from each other.
  late final List<Vector2> dots = _surround(0.2, 0.105);

  List<Vector2> _surround(double away, double gap) {
    final segments = [
      for (final stroke in _strokes)
        for (var i = 0; i + 1 < stroke.length; i++) (stroke[i], stroke[i + 1]),
    ];
    double distance(Vector2 p) =>
        _strokes.map((stroke) => _distance(p, stroke)).reduce(math.min);

    final dots = <Vector2>[];
    for (final (a, b) in segments) {
      final along = (b - a)..normalize();
      final out = Vector2(-along.y, along.x) * away;
      final steps = (a.distanceTo(b) / 0.01).ceil();
      for (final p in [
        for (var i = 0; i <= steps; i++) a + (b - a) * (i / steps) + out,
        for (var i = 0; i <= 40; i++)
          b +
              out * math.cos(i * math.pi / 40) +
              along * (away * math.sin(i * math.pi / 40)),
        for (var i = steps; i >= 0; i--) a + (b - a) * (i / steps) - out,
        for (var i = 0; i <= 40; i++)
          a -
              out * math.cos(i * math.pi / 40) -
              along * (away * math.sin(i * math.pi / 40)),
      ]) {
        if (distance(p) < away - 0.004) continue;
        if (dots.any((dot) => dot.distanceTo(p) < gap)) continue;
        dots.add(p);
      }
    }
    return [for (final dot in dots) Vector2(dot.x + _nib / 2, -dot.y)];
  }
}

/// Sets lines in the display hand.
abstract final class Hand {
  /// The height of a capital, as a share of the size type is asked for in.
  static const double rise = 0.62;
  static const double _space = 0.14;

  static final Map<String, Glyph> _glyphs = {
    for (final MapEntry(:key, :value) in _strokes.entries) key: Glyph(value),
  };

  static Glyph? glyph(String letter) => _glyphs[letter.toUpperCase()];

  /// Each letter of [text] with where it stands, and the width of them all,
  /// for a capital one unit tall.
  static (List<(Glyph, double)>, double) set(String text) {
    if (_lines.length > 200) _lines.clear();
    return _lines[text] ??= _place(text);
  }

  static final Map<String, (List<(Glyph, double)>, double)> _lines = {};

  static (List<(Glyph, double)>, double) _place(String text) {
    final placed = <(Glyph, double)>[];
    var x = 0.0;
    for (final letter in text.split('')) {
      final cut = glyph(letter);
      if (cut != null) placed.add((cut, x));
      x += cut == null ? 0.42 : cut.width + _space;
    }
    return (placed, math.max(0, x - _space));
  }

  static double width(String text, double size) => set(text).$2 * size * rise;

  static const Map<String, String> _strokes = {
    'A': '0,0/33,100 33,100/68,0 14,100/52,100 14,42/34,24/54,42',
    'Æ':
        '0,0/46,100 50,0/50,100 30,100/100,100 50,50/88,50 50,0/102,0 16,36/50,36',
    'B':
        '0,0/0,100 0,100/34,100/50,86/50,66/34,53 0,53/36,53/56,38/56,16/38,0/0,0',
    'C': '58,100/20,100/0,78/0,22/20,0/58,0',
    'D': '0,0/0,100 0,100/30,100/62,70/62,30/30,0/0,0',
    'E': '0,0/0,100 0,100/52,100 0,51/42,51 0,0/54,0',
    'F': '0,0/0,100 0,100/52,100 0,52/42,52',
    'G': '60,100/20,100/0,78/0,22/20,0/60,0/60,42/34,42',
    'H': '0,0/0,100 60,0/60,100 0,52/60,52',
    'I': '0,0/0,100',
    'J': '30,100/30,16/14,0/0,0',
    'K': '0,0/0,100 58,100/4,48 20,60/60,0',
    'L': '0,0/0,100 0,0/52,0',
    'M': '0,0/0,100 0,100/40,42/80,100 80,100/80,0',
    'N': '0,0/0,100 0,96/62,8 62,0/62,100',
    'O': '37,100/0,50/37,0/74,50/37,100',
    'P': '0,0/0,100 0,100/36,100/54,84/54,62/36,46/0,46',
    'Q': '37,100/0,50/37,0/74,50/37,100 42,26/76,-12',
    'R': '0,0/0,100 0,100/34,100/52,85/52,65/34,50/0,50 26,50/60,0',
    'S': '54,100/14,100/0,86/0,68/52,36/52,16/38,0/0,0',
    'T': '0,100/66,100 33,100/33,0',
    'U': '0,100/0,20/18,0/42,0/60,20 60,100/60,0',
    'V': '0,100/33,0/66,100',
    'W': '0,100/24,0/48,84/72,0/96,100',
    'X': '0,100/60,0 60,100/0,0',
    'Y': '0,100/32,48/64,100 32,48/32,0',
    'Z': '0,100/56,100/0,0/58,0',
    'Þ': '0,0/0,100 0,78/34,78/52,64/52,38/34,24/0,24',
    'Ð': '8,0/8,100 8,100/38,100/70,70/70,30/38,0/8,0 -6,52/34,52',
    '0': '18,100/0,80/0,20/18,0/38,0/56,20/56,80/38,100/18,100',
    '1': '0,80/20,100/20,0',
    '2': '0,82/16,100/38,100/54,84/54,62/0,0/58,0',
    '3': '0,100/52,100/22,57 20,57/38,57/55,42/55,16/38,0/12,0/0,12',
    '4': '46,0/46,100/0,30/66,30',
    '5': '52,100/6,100/4,58/36,58/55,42/55,17/37,0/12,0/0,12',
    '6': '50,100/24,92/0,58/0,18/18,0/40,0/57,18/57,40 57,40/40,56/18,56/0,44',
    '7': '0,100/56,100/18,0',
    '8':
        '29,54/6,70/6,86/20,100/38,100/52,86/52,70/29,54/0,34/0,16/17,0/41,0/58,16/58,34/29,54',
    '9': '8,0/34,8/57,42/57,82/39,100/17,100/0,82/0,60 0,60/17,44/39,44/57,56',
    '’': '8,104/0,82',
    '.': '0,0/4,4',
    ',': '8,8/0,-14',
  };
}

/// Interlace, strands that pass over and under one another in turn. Each
/// strand is lifted where it goes under.
///
/// [at] places a point [along] the band, from 0 to 1, and [aside] from its
/// middle, from -1 to 1. A band of two strands comes to a point at both ends,
/// and one of three is for a ring.
CanvasPath interlace(
  Vector2 Function(double along, double aside) at, {
  required int waves,
  int strands = 2,
  double? gap,
}) {
  final clear = gap ?? (strands == 2 ? 1.3 : 0.62);
  final path = CanvasPath();
  final steps = waves * 22;
  for (var k = 0; k < strands; k++) {
    var drawing = false;
    for (var i = 0; i <= steps; i++) {
      final turn = i / steps * waves * math.pi * 2;
      (double, double) strand(int k) {
        final phase = turn + k * math.pi * 2 / strands;
        final over = strands == 2 ? math.cos(phase) : math.sin(phase * 2);
        return (math.sin(phase), over);
      }

      final (aside, over) = strand(k);
      final end = strands == 2 && (i < 3 || i > steps - 3);
      var under = false;
      for (var j = 0; j < strands && !end; j++) {
        final (other, above) = strand(j);
        if (j == k || (other - aside).abs() >= clear) continue;
        under = under || above > over;
      }
      if (under) {
        drawing = false;
        continue;
      }
      final p = at(i / steps, aside);
      drawing ? path.lineTo(p.x, p.y) : path.moveTo(p.x, p.y);
      drawing = true;
    }
  }
  return path;
}

/// A ring of three strands around the origin, [radius] to its middle and
/// [half] to its edge.
CanvasPath wreath(double radius, double half, {required int waves}) =>
    interlace(waves: waves, strands: 3, (along, aside) {
      final angle = along * math.pi * 2;
      final out = radius + half * aside;
      return Vector2(math.cos(angle) * out, math.sin(angle) * out);
    });

/// A straight plait from ([x], [y]), [long] and twice [half] tall.
CanvasPath plait(
  double x,
  double y,
  double long,
  double half, {
  required int waves,
}) => interlace(
  waves: waves,
  (along, aside) => Vector2(x + along * long, y + half * aside),
);

/// The head of a beast in profile, its neck on the origin and its jaws toward
/// positive x. A band of interlace ends in one.
final CanvasPath beastHead = CanvasPath(fillType: PathFillType2D.evenOdd)
  ..moveTo(-8, 0)
  ..cubicTo(-10, -7, -6, -13, 2, -15)
  // The ear runs back into a curl.
  ..cubicTo(-6, -17, -14, -16, -18, -10)
  ..cubicTo(-20, -18, -12, -24, -2, -22)
  ..cubicTo(8, -20, 14, -16, 20, -12)
  ..cubicTo(28, -11, 34, -12, 38, -16)
  ..cubicTo(45, -17, 48, -10, 44, -6)
  ..cubicTo(40, -3, 36, -5, 37, -8)
  ..cubicTo(31, -4, 24, -2, 16, 0)
  ..cubicTo(24, 0, 31, 2, 36, 7)
  ..cubicTo(36, 12, 31, 14, 27, 11)
  ..cubicTo(20, 8, 12, 9, 4, 10)
  ..cubicTo(-4, 11, -8, 6, -8, 0)
  ..close()
  ..addCircle(9, -10, 3.2)
  ..addCircle(9, -10, 1.2);
