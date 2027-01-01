import 'dart:math';

import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart';

/// One stone of the word on the water, a single glyph of the font. Lengths are
/// in ems.
class LetterStone {
  LetterStone._(
    this.outline, {
    required this.foot,
    required this.width,
    required this.place,
    required this.lean,
    required this.order,
  });

  /// The glyph for the flat pictures of it, y down from the middle of its foot
  /// in the layout's units.
  final CanvasPath outline;

  /// The middle of its foot, from the glyph's own origin.
  final Vector2 foot;
  final double width;

  /// Where its foot is set, from the middle of the word.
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

  /// How far its foot is above the water. A stone that leans stands on one
  /// corner, which lifts the middle of it.
  double get rise =>
      place.y +
      (_isStanding ? max(0.0, height.value) : height.value) +
      width / 2 * sin(turn.value).abs();
}

/// The word on the water, set by hand. Each glyph is a stone of its own, and
/// the i is a dotless one with a dot balanced on top, last of all.
class TitleStones {
  TitleStones(TextLayout Function(String text) layOut)
    : _word = layOut('Ca\u0131rn'),
      _dot = layOut('\u02D9') {
    // Closer than a font would dare, so each one rests on its neighbor.
    const gaps = [0.0, -0.035, -0.03, -0.022, -0.02];
    const leans = [-0.045, -0.055, 0.015, 0.045, 0.03];
    final glyphs = extrude(tolerance: 0.1);
    final last = glyphs[leans.length - 1];
    final whole = last.position.x + last.advance + gaps.reduce((a, b) => a + b);
    var gap = 0.0;
    for (var i = 0; i < leans.length; i++) {
      gap += gaps[i];
      final x = glyphs[i].position.x + gap - whole / 2;
      _add(glyphs[i], _word, x: x, lean: leans[i]);
    }
    // The dot sits a little into the slope it rests on.
    final stem = stones[2], top = glyphs[2].bounds.max.y;
    _add(glyphs.last, _dot, over: stem, y: top - 0.012, lean: 0.13);
  }

  final TextLayout _word, _dot;
  final List<LetterStone> stones = [];

  /// How thick the letters are, in ems.
  static const double depth = 0.115;

  /// The solid of each stone, in the order of [stones], one unit to the em. The
  /// curves keep to within [tolerance] hundredths of an em.
  List<ExtrudedGlyph> extrude({required double tolerance}) => [
    for (final layout in [_word, _dot])
      ...TextGeometry.extrudeGlyphs(
        layout,
        depth: depth,
        bevel: TextBevel.chamfer(0.02, depth: 0.02),
        scale: 1 / _size,
        tolerance: tolerance,
      ),
  ];

  /// The size the layouts are set at.
  static const double _size = 100;

  void _add(
    ExtrudedGlyph glyph,
    TextLayout layout, {
    required double lean,
    double x = 0,
    double y = 0,
    LetterStone? over,
  }) {
    final Aabb3(:min, :max) = glyph.bounds;
    final foot = Vector2((min.x + max.x) / 2, min.y);
    final run = layout.runs.single, i = glyph.index;
    stones.add(
      LetterStone._(
        CanvasPath()..addGlyph(
          run,
          i,
          x: -run.positions[i * 2] - foot.x * _size,
          y: -run.positions[i * 2 + 1] + foot.y * _size,
        ),
        foot: foot,
        width: max.x - min.x,
        place: Vector2(over?.place.x ?? x + foot.x, y),
        lean: lean,
        order: stones.length,
      ),
    );
  }

  /// Called as each stone lands, and as it goes under.
  void Function(LetterStone stone)? onLand, onSink;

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
      bool passes(double height) =>
          from > height && stone.height.value <= height;
      if (stone._isStanding && passes(0.03)) onLand?.call(stone);
      if (!stone._isStanding && passes(-0.1)) onSink?.call(stone);
    }
  }

  /// Sets [list] up to draw [stone] at [em] units to the em.
  void _pose(DrawList2D list, LetterStone stone, double em) => list
    ..translate(stone.place.x * em, -stone.rise * em)
    ..rotate(stone.turn.value)
    ..scale(em / _size * (2 - stone.press), em / _size * stone.press);

  // Fills the glyph flat. With [isKept] it is drawn from a picture kept from
  // frame to frame, which a slow GPU has far fewer triangles to do for.
  void _fill(
    DrawList2D list,
    LetterStone stone,
    Rgba color, {
    required bool isKept,
  }) => list.drawCanvasPath(
    stone.outline,
    color,
    raster: isKept,
    smoothEdges: !isKept,
  );

  /// Draws the word's image in the water, and the dark where it stands. [down]
  /// is how far below the stones' middle their front edge meets the water.
  void drawReflection(
    DrawList2D list,
    double em,
    double down,
    Rgba Function(int order) color,
    Rgba dark, {
    required bool isKept,
  }) {
    for (final stone in stones) {
      final alpha = saturate(stone.alpha.value);
      if (alpha < 0.004) continue;
      list
        ..save()
        ..translate(0, down)
        ..scale(1, -1);
      _pose(list, stone, em);
      final tint = color(stone.order).withAlpha(0.24 * alpha);
      _fill(list, stone, tint, isKept: isKept);
      list.restore();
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
      _fill(list, stone, shadow.withAlpha(alpha), isKept: true);
      list.restore();
    }
  }
}
