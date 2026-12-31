import 'dart:math';

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart';

/// One stroke of a letter as a closed ring of points, x right and y up, counter
/// clockwise.
typedef Ring = List<Vector2>;

/// Walks the outlines in [path] and marks a point every [step] along each. A
/// path has y down, so the rings come out turned over.
List<Ring> ringsOf(CanvasPath path, double step) {
  final rings = <Ring>[];
  var start = 0.0;
  for (var i = 0; i < path.contourCount; i++) {
    final length = path.contourLength(i);
    final count = max(8, (length / step).round());
    final ring = [
      for (var k = 0; k < count; k++)
        path.pointAt(start + length * k / count).clone()..multiply(_overturn),
    ];
    rings.add(_area(ring) < 0 ? ring.reversed.toList() : ring);
    start += length;
  }
  return rings;
}

final Vector2 _overturn = Vector2(1, -1);

double _area(Ring ring) {
  var twice = 0.0;
  for (var i = 0; i < ring.length; i++) {
    twice += ring[i].cross(ring[(i + 1) % ring.length]);
  }
  return twice / 2;
}

/// Every other point of [ring], for where nobody will see the difference.
Ring thinned(Ring ring) => [for (var i = 0; i < ring.length; i += 2) ring[i]];

/// The smallest box around [rings].
Aabb2 boundsOf(Iterable<Ring> rings) {
  final box = Aabb2.minMax(Vector2.all(1e9), Vector2.all(-1e9));
  for (final ring in rings) {
    ring.forEach(box.hullPoint);
  }
  return box;
}

/// [rings] as a path again, y down.
CanvasPath pathOf(Iterable<Ring> rings) {
  final path = CanvasPath();
  for (final ring in rings) {
    path.moveTo(ring.first.x, -ring.first.y);
    for (final point in ring.skip(1)) {
      path.lineTo(point.x, -point.y);
    }
    path.close();
  }
  return path;
}

/// How a cut stone is shaped, in units of the letter's em.
class Cut {
  const Cut({required this.depth, required this.bevel});

  final double depth, bevel;
}

/// Cuts [ring] out of a sheet of stone standing upright, its face toward +z and
/// its edges chamfered like the slabs' are. [faces] takes the front, and
/// [sides] the chamfer and everything behind it.
///
/// [tone] gives the color at a height, brighter by the factor it is handed.
void cutStone(
  Ring ring,
  Cut cut, {
  required GeometryBuilder faces,
  required GeometryBuilder sides,
  required Vector4 Function(double y, double shade) tone,
  double recess = 0,
  double grain = 1,
  double face = 1,
}) {
  final count = ring.length, half = cut.depth / 2 - recess;
  final outward = [
    for (var i = 0; i < count; i++)
      _outwardAt(ring[(i + count - 1) % count], ring[i], ring[(i + 1) % count]),
  ];
  final inner = [
    for (var i = 0; i < count; i++) ring[i] - outward[i] * cut.bevel,
  ];
  final ahead = Vector3(0, 0, 1);

  faces.normal(ahead);
  final front = [
    for (final p in inner)
      (faces
            ..color(tone(p.y, face))
            ..texCoord(p * grain))
          .addVertex(Vector3(p.x, p.y, half)),
  ];
  for (final (a, b, c) in _triangulate(inner)) {
    faces.addTriangle(front[a], front[b], front[c], outwardHint: ahead);
  }

  // Each strip joins two rings that share a normal at every point.
  void strip(
    Ring from,
    double fromZ,
    Ring to,
    double toZ,
    double lean,
    double shade,
  ) {
    var along = 0.0;
    final ids = <(int, int)>[];
    for (var i = 0; i <= count; i++) {
      final n = outward[i % count], a = from[i % count], b = to[i % count];
      if (i > 0) along += ring[i % count].distanceTo(ring[i - 1]);
      sides
        ..normal(Vector3(n.x, n.y, lean).normalized())
        ..color(tone(a.y, shade))
        ..texCoord(Vector2(along, fromZ) * grain);
      final first = sides.addVertex(Vector3(a.x, a.y, fromZ));
      sides.texCoord(Vector2(along, toZ) * grain);
      ids.add((first, sides.addVertex(Vector3(b.x, b.y, toZ))));
    }
    for (var i = 0; i < count; i++) {
      final n = outward[i];
      sides.addQuad(
        ids[i].$1,
        ids[i + 1].$1,
        ids[i + 1].$2,
        ids[i].$2,
        outwardHint: Vector3(n.x, n.y, lean),
      );
    }
  }

  strip(ring, half - cut.bevel, inner, half, 1, 1.18);
  strip(ring, -cut.depth / 2, ring, half - cut.bevel, 0, 1);
}

Vector2 _outwardAt(Vector2 before, Vector2 at, Vector2 after) {
  final along = after - before;
  if (along.length2 < 1e-12) return Vector2(0, 1);
  return Vector2(along.y, -along.x)..normalize();
}

/// Fills a ring by clipping ears from it, three corners at a time.
List<(int, int, int)> _triangulate(Ring ring) {
  final left = [for (var i = 0; i < ring.length; i++) i];
  final triangles = <(int, int, int)>[];

  // Twice the area of the corner at [at], none for one on a straight run.
  double corner(int at) {
    final n = left.length;
    final a = ring[left[(at + n - 1) % n]], b = ring[left[at]];
    return (b - a).cross(ring[left[(at + 1) % n]] - b);
  }

  bool isEar(int at) {
    final n = left.length;
    final a = ring[left[(at + n - 1) % n]], b = ring[left[at]];
    final c = ring[left[(at + 1) % n]];
    return !left.any((i) {
      final p = ring[i];
      return (b - a).cross(p - a) > 1e-9 &&
          (c - b).cross(p - b) > 1e-9 &&
          (a - c).cross(p - c) > 1e-9;
    });
  }

  var at = 0, misses = 0;
  while (left.length > 2) {
    final n = left.length;
    at %= n;
    final area = corner(at);
    // An inset can fold over in a tight notch and leave no clean ear, and then
    // any corner that sticks out will do.
    final isStuck = misses > n;
    if (area.abs() > 1e-8 && (area < 0 || !isStuck && !isEar(at))) {
      if (misses > 2 * n) break;
      at++;
      misses++;
      continue;
    }
    if (area > 1e-8) {
      triangles.add((left[(at + n - 1) % n], left[at], left[(at + 1) % n]));
    }
    left.removeAt(at);
    // Skipping on keeps the triangles from all fanning out of one corner.
    at++;
    misses = 0;
  }
  return triangles;
}

/// One stone of the word on the water. Its origin is the middle of its foot.
class LetterStone {
  LetterStone._(this.rings, Aabb2 box, this.place, this.lean, this.order)
    : width = box.max.x - box.min.x,
      path = pathOf(rings.map(thinned));

  /// The strokes it is built from, in ems.
  final List<Ring> rings;
  final CanvasPath path;
  final double width;

  /// Where its foot is, in ems from the middle of the word.
  final Vector2 place;

  /// How it was left standing, in radians to the right.
  final double lean;

  /// Its turn to land, counting from the first.
  final int order;

  final Spring height = Spring.withResponse(response: 0.66, dampingRatio: 0.56);
  final Spring turn = Spring.withResponse(response: 0.6, dampingRatio: 0.42);
  final Spring alpha = Spring.withResponse(response: 0.34);
  double _wait = 0;
  bool _isStanding = false;

  /// How much of its height it keeps as it lands and as it goes under.
  double get press => _isStanding ? 1 + min(0.0, height.value) * 0.5 : 1;

  /// How far its foot is above the water, in ems. A stone that leans stands on
  /// one corner, which lifts the middle of it.
  double get rise =>
      place.y +
      (_isStanding ? max(0.0, height.value) : height.value) +
      width / 2 * sin(turn.value).abs();
}

/// The word on the water, cut from the cairn's own stone and set by hand. The
/// strokes of a letter are stones laid against each other, and the dot of the
/// i is balanced on top, last of all.
class TitleStones {
  TitleStones(List<(CanvasPath, double)> letters, {required double step}) {
    // Closer than a font would dare, so each one rests on its neighbor.
    const gaps = [0.0, -0.035, -0.03, -0.022, -0.02];
    const leans = [-0.045, -0.055, 0.015, 0.045, 0.03];
    var x = 0.0;
    final placed = <(List<Ring>, double, double, int)>[];
    for (final (i, (path, advance)) in letters.indexed) {
      x += gaps[i];
      final rings = ringsOf(path, step);
      // A ring that starts above the x height is a dot.
      final (dots, strokes) = (
        [
          for (final ring in rings)
            if (_foot(ring) > 0.4) ring,
        ],
        [
          for (final ring in rings)
            if (_foot(ring) <= 0.4) ring,
        ],
      );
      placed.add((strokes, x, leans[i], i));
      if (dots.isNotEmpty) placed.add((dots, x, 0.13, letters.length));
      x += advance;
    }
    for (final (rings, at, lean, order) in placed) {
      final box = boundsOf(rings);
      final foot = Vector2((box.min.x + box.max.x) / 2, box.min.y);
      stones.add(
        LetterStone._(
          [
            for (final ring in rings) [for (final p in ring) p - foot],
          ],
          box,
          Vector2(at + foot.x - x / 2, order == letters.length ? 0.452 : 0),
          lean,
          order,
        ),
      );
    }
  }

  static double _foot(Ring ring) => ring.map((p) => p.y).reduce(min);

  static const Cut cut = Cut(depth: 0.115, bevel: 0.02);

  final List<LetterStone> stones = [];

  /// Called with how far along the word each stone lands, in ems.
  void Function(double x)? onLand;

  bool get isVisible => stones.any((stone) => stone.alpha.value > 0.004);

  /// Lets the stones fall, one after another from [delay].
  void drop({double delay = 0}) {
    for (final stone in stones) {
      if (stone.alpha.value < 0.01) {
        stone.height.snap(4.5);
        stone.turn.snap(stone.lean * 5);
      }
      stone
        .._wait = delay + stone.order * 0.12 + (stone.order == 5 ? 0.22 : 0)
        .._isStanding = true;
    }
  }

  /// Knocks them over from the left.
  void knock() {
    for (final stone in stones) {
      stone
        .._wait = stone.order == 5 ? 0.05 : stone.order * 0.045
        .._isStanding = false;
    }
  }

  void update(double dt) {
    for (final stone in stones) {
      final from = stone.height.value;
      stone._wait -= dt;
      if (stone._wait <= 0) {
        final stands = stone._isStanding;
        stone.height.target = stands ? 0 : -0.75;
        stone.turn.target = stands ? stone.lean : 1.3 + stone.lean;
        // Knocked over, it stays solid until the water has most of it, so
        // its shadow goes under with it.
        stone.alpha.target = stands || stone.height.value > -0.3 ? 1 : 0;
      }
      stone
        ..height.update(dt)
        ..turn.update(dt)
        ..alpha.update(dt);
      final isDown = from > 0.03 && stone.height.value <= 0.03;
      if (isDown && stone._isStanding && stone.place.y == 0) {
        onLand?.call(stone.place.x);
      }
    }
  }

  /// Sets [list] up to draw [stone] at [em] units to the em.
  void _pose(DrawList2D list, LetterStone stone, double em) => list
    ..translate(stone.place.x * em, -stone.rise * em)
    ..rotate(stone.turn.value)
    ..scale(em * (2 - stone.press), em * stone.press);

  /// Draws the word's image in the water, and the dark where it stands. [down]
  /// is how far below the stones' middle their front edge meets the water.
  void drawReflection(
    DrawList2D list,
    double em,
    double down,
    Rgba Function(int order) color,
    Rgba dark,
  ) {
    for (final stone in stones) {
      final alpha = saturate(stone.alpha.value);
      if (alpha < 0.004) continue;
      list
        ..save()
        ..translate(0, down)
        ..scale(1, -1);
      _pose(list, stone, em);
      list
        ..drawCanvasPath(
          stone.path,
          color(stone.order).withAlpha(0.24 * alpha),
          smoothEdges: true,
        )
        ..restore();
      if (stone.place.y > 0) continue;
      final near = alpha * (1 - saturate(stone.height.value / 1.2));
      for (final (grow, share) in const [
        (1.2, 0.16), (1.12, 0.2), (1.04, 0.24), (0.96, 0.3), //
      ]) {
        final half = Vector2(stone.width * grow / 2, 0.05 * grow) * em;
        final at = Vector2(stone.place.x * em, down * 0.6);
        list.drawOval(
          Rect2D.fromLTRB(
            at.x - half.x,
            at.y - half.y,
            at.x + half.x,
            at.y + half.y,
          ),
          dark.withAlpha(dark.a * near * share),
        );
      }
    }
  }

  /// Lays the stones' shadows down in whatever space [list] is in.
  void cast(DrawList2D list, double em, Rgba shadow) {
    for (final stone in stones) {
      final near = 1 - saturate(stone.height.value / 4);
      final alpha = shadow.a * saturate(stone.alpha.value) * near;
      if (alpha < 0.004) continue;
      list.save();
      _pose(list, stone, em);
      list
        ..drawCanvasPath(stone.path, shadow.withAlpha(alpha), smoothEdges: true)
        ..restore();
    }
  }
}
