import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart' hide Colors;

/// The paints of the road signs, the dashboard and the ticket. Each is named
/// after what it covers.
abstract final class Enamel {
  /// Lettering, borders and paper.
  static const cream = Color(0xFFFFEFD0);

  /// The runner's cloak, on guide signs and the dashboard.
  static const teal = Color(0xFF0F7F80);

  /// Stop signs, needles and anything that ends a run.
  static const tomato = Color(0xFFE2472E);

  /// Warnings and the last drum of the odometer.
  static const mustard = Color(0xFFF4B02C);

  /// Lit glass, and nothing else.
  static const amber = Color(0xFFFFD583);

  /// Ink, posts and shade.
  static const plum = Color(0xFF3B1A2F);

  /// The sky near the sun, on every glossy edge.
  static const rose = Color(0xFFF6A98A);

  /// Unlit glass and the quiet print.
  static const clay = Color(0xFFA6573C);
}

/// The typefaces. [solid], [inline] and [shade] are one sign lettering cut
/// into layers, and [road] is the small voice.
enum Face {
  solid('Bungee-Regular'),
  inline('BungeeInline-Regular'),
  shade('BungeeShade-Regular'),
  road('BarlowCondensed-SemiBold'),
  quiet('BarlowCondensed-Medium');

  const Face(this.file);

  final String file;
}

/// Sets type as vector outlines. Every string is laid out once, at one size,
/// and scaled where it is drawn.
abstract final class Lettering {
  static const double _size = 100;
  static final Map<Face, FontCollection> _fonts = {};
  static final Map<(Face, String), TextLayout> _set = {};

  static Future<void> load() async {
    for (final face in Face.values) {
      final file = await rootBundle.load('assets/fonts/${face.file}.ttf');
      _fonts[face] = FontCollection()..add(Uint8List.sublistView(file));
    }
  }

  static TextLayout of(Face face, String text) =>
      _set[(face, text)] ??= TextLayout(_fonts[face]!, [
        StyledText(
          text,
          // The shade is cut with wider letters, so it is pulled in to match.
          TextRunStyle(
            size: _size,
            letterSpacing: face == Face.shade ? -_size * 0.1 : 0,
          ),
        ),
      ]);

  static final Map<(Face, String), CanvasPath> _drawn = {};

  /// The outlines of [text], where drawing [of] at the origin would put them.
  static CanvasPath outlines(Face face, String text) =>
      _drawn[(face, text)] ??= CanvasPath()..addText(of(face, text));

  static double width(Face face, String text, double size) =>
      of(face, text).width * size / _size;
}

/// A closed shape with rounded corners. It gives its own path, a copy of
/// itself further in, and the place at any distance along its edge.
class Outline {
  /// Corners list an x, a y and a radius, clockwise.
  Outline(this.corners);

  /// A rectangle around the origin.
  Outline.box(double width, double height, double radius)
    : this([
        (-width / 2, -height / 2, radius),
        (width / 2, -height / 2, radius),
        (width / 2, height / 2, radius),
        (-width / 2, height / 2, radius),
      ]);

  /// A regular shape around the origin, with a flat top or a point there.
  Outline.regular(int sides, double reach, double radius, {bool flat = false})
    : this([
        for (var i = 0; i < sides; i++)
          (
            reach * math.sin((i + (flat ? 0.5 : 0)) / sides * 2 * math.pi),
            -reach * math.cos((i + (flat ? 0.5 : 0)) / sides * 2 * math.pi),
            radius,
          ),
      ]);

  final List<(double, double, double)> corners;
  final Map<double, Outline> _insets = {};

  Vector2 _corner(int i) {
    final (x, y, _) = corners[i % corners.length];
    return Vector2(x, y);
  }

  // Where the curve of a corner starts and ends.
  (Vector2, Vector2, Vector2) _bend(int i) {
    final at = _corner(i);
    final back = _corner(i + corners.length - 1) - at, on = _corner(i + 1) - at;
    final half = math.acos(
      (back.normalized().dot(on.normalized())).clamp(-1.0, 1.0),
    );
    final most = math.min(back.length, on.length) / 2;
    final cut = math.min(most, corners[i].$3 / math.tan(half / 2));
    return (at + back.normalized() * cut, at, at + on.normalized() * cut);
  }

  late final CanvasPath path = _trace(CanvasPath());

  final Map<double, CanvasPath> _frames = {};

  /// The band [width] wide along the edge, as a shape to fill.
  CanvasPath frame(double width) => _frames[width] ??= inset(width / 2)._trace(
    inset(-width / 2)._trace(CanvasPath(fillType: PathFillType2D.evenOdd)),
  );

  CanvasPath _trace(CanvasPath path) {
    for (var i = 0; i < corners.length; i++) {
      final (from, at, to) = _bend(i);
      i == 0 ? path.moveTo(from.x, from.y) : path.lineTo(from.x, from.y);
      path.quadraticBezierTo(at.x, at.y, to.x, to.y);
    }
    return path..close();
  }

  final Map<int, List<Vector2>> _spread = {};

  /// [count] places spread evenly along the edge.
  List<Vector2> spread(int count) => _spread[count] ??= [
    for (var i = 0; i < count; i++) path.pointAt(path.length * i / count),
  ];

  /// The same shape with its edge moved in by [by].
  Outline inset(double by) => _insets[by] ??= Outline([
    for (var i = 0; i < corners.length; i++)
      () {
        final at = _corner(i);
        final before = (at - _corner(i + corners.length - 1))..normalize();
        final after = (_corner(i + 1) - at)..normalize();
        final n = Vector2(-before.y, before.x), m = Vector2(-after.y, after.x);
        final moved = at + (n + m) * (by / (1 + n.dot(m)));
        return (moved.x, moved.y, math.max(1.0, corners[i].$3 - by));
      }(),
  ]);
}

/// How far each drum of a counter has turned. The first always turns, and
/// each of the others moves on while the one before it finishes its round.
double drumTurns(double value, int place) {
  final turns = value / math.pow(10, place);
  if (place == 0) return turns;
  final rest = 1 - math.pow(0.1, place).toDouble();
  final part = turns - turns.floorToDouble();
  return turns.floorToDouble() + saturate((part - rest) / (1 - rest));
}

/// Paints signs, bulbs, neon and dials onto a [DrawList2D].
///
/// It knows the hour, so paint dims into the evening while glass lights up,
/// and how much gloss and halo to add. Without any it draws flat, like a
/// poster.
class SignPainter {
  /// How far the night has come, 0 to 1.
  double night = 0;

  /// 0 for the flat look, up to 1 for full gloss and halos.
  double shine = 1;
  bool get flat => shine < 0.01;

  /// Brightens lights in scenes that take colors above 1.
  double gain = 1;

  /// How strong halos are. Scenes blend in linear light, which needs less.
  double halo = 1;

  /// Whether to draw type as filled shapes, and to keep what holds still as
  /// pixels. Solving letters at every pixel is dear on a slow device.
  bool plain = false;

  /// Softens edges where the target takes one sample a pixel.
  bool soft = false;
  double time = 0;
  late DrawList2D list;

  /// Has the last word on each color, for a scene that grades its own.
  Rgba Function(Rgba color)? tone;

  Rgba _toned(double r, double g, double b, double alpha) {
    final color = Rgba(r, g, b, alpha);
    return tone?.call(color) ?? color;
  }

  Rgba paint(Color color, [double alpha = 1]) => _toned(
    color.r * (1 - 0.3 * night),
    color.g * (1 - 0.36 * night),
    color.b * (1 - 0.16 * night),
    alpha,
  );

  Rgba light(Color color, [double alpha = 1]) =>
      _toned(color.r * gain, color.g * gain, color.b * gain, alpha);

  Color blend(Color a, Color b, double t) => Color.lerp(a, b, saturate(t))!;

  // --- Shapes ---

  void at(double x, double y, void Function() draw, {double turn = 0}) {
    list
      ..save()
      ..translate(x, y)
      ..rotate(turn);
    draw();
    list.restore();
  }

  void fill(CanvasPath path, Rgba color, {CanvasGradient? gradient}) =>
      list.drawCanvasPath(path, color, gradient: gradient, smoothEdges: soft);

  void stroke(
    CanvasPath path,
    Rgba color,
    double width, {
    StrokeCap2D cap = StrokeCap2D.round,
  }) => list.drawCanvasPath(
    path,
    color,
    strokeWidth: width,
    cap: cap,
    join: StrokeJoin2D.round,
  );

  /// A line around [shape]. A translucent stroke would cost the whole view a
  /// depth buffer, so the plain look fills the band instead.
  void frame(Outline shape, Rgba color, double width) => plain
      ? fill(shape.frame(width), color)
      : stroke(shape.path, color, width);

  void disc(double x, double y, double radius, Rgba color, [double? stroke]) =>
      list.drawCircle(Vector2(x, y), radius, color, strokeWidth: stroke);

  void line(
    double x,
    double y,
    double x2,
    double y2,
    Rgba color,
    double width,
  ) => list.drawLine(
    Vector2(x, y),
    Vector2(x2, y2),
    color,
    width: width,
    cap: StrokeCap2D.round,
  );

  /// Draws a group that holds still while [settled], from kept pixels where
  /// that is cheaper. [draw] should cover a compact area.
  void still(void Function() draw, {required bool settled, Rect2D? bounds}) {
    if (!plain || !settled) return draw();
    list.saveLayer(bounds: bounds);
    draw();
    list.restore();
  }

  void box(
    double x,
    double y,
    double width,
    double height,
    Rgba color, [
    double radius = 0,
  ]) => list.drawRRect(
    RRect2D.fromLTRBR(x, y, x + width, y + height, radius),
    color,
  );

  void ring(
    double x,
    double y,
    double radius,
    double from,
    double sweep,
    Rgba color,
    double width,
  ) => stroke(
    CanvasPath()..addArc(
      Rect2D.fromLTRB(x - radius, y - radius, x + radius, y + radius),
      from,
      sweep,
    ),
    color,
    width,
    cap: StrokeCap2D.butt,
  );

  /// Paint with the sky in its upper half and shade in its foot.
  CanvasGradient? gloss(Color color, double top, double bottom) {
    if (flat) return null;
    return CanvasGradient.linear(
      Vector2(0, top),
      Vector2(0, bottom),
      [
        paint(blend(color, Enamel.rose, 0.38 * shine)),
        paint(blend(color, Enamel.rose, 0.08 * shine)),
        paint(color),
        paint(blend(color, Enamel.plum, 0.3 * shine)),
      ],
      stops: const [0, 0.42, 0.46, 1],
    );
  }

  /// A sheet of painted steel. [thick] shows its lower edge, [border] is the
  /// stripe that runs around inside it.
  void plate(
    Outline shape,
    Color color, {
    Color border = Enamel.cream,
    double thick = 5,
    double margin = 7,
    double stripe = 2.5,
  }) {
    at(0, thick, () => fill(shape.path, paint(Enamel.plum)));
    var top = double.infinity, bottom = double.negativeInfinity;
    for (final (_, y, _) in shape.corners) {
      top = math.min(top, y);
      bottom = math.max(bottom, y);
    }
    fill(shape.path, paint(color), gradient: gloss(color, top, bottom));
    if (stripe > 0) stroke(shape.inset(margin).path, paint(border), stripe);
  }

  void bolt(double x, double y, [double radius = 3.4]) {
    disc(x, y + radius * 0.3, radius * 1.2, paint(Enamel.plum));
    disc(x, y, radius, paint(Enamel.rose));
    final turn =
        Vector2(math.cos(x * 7 + y), math.sin(x * 7 + y)) * radius * 0.7;
    line(x - turn.x, y - turn.y, x + turn.x, y + turn.y, paint(Enamel.plum), 1);
  }

  void chain(double x, double top, double bottom) {
    const link = 7.0;
    for (var y = top, i = 0; y < bottom; y += link, i++) {
      final wide = i.isEven ? 2.6 : 1.0;
      list.drawRRect(
        RRect2D.fromLTRBR(x - wide, y - 1, x + wide, y + link + 1, wide),
        paint(Enamel.plum),
        strokeWidth: 1.8,
      );
    }
  }

  // --- Lights ---

  /// A light bulb in its socket. [on] is how brightly it burns, 0 to 1.
  void bulb(double x, double y, double radius, double on, [double alpha = 1]) {
    if (!flat && on > 0.05) {
      disc(
        x,
        y,
        radius * 2.7,
        light(Enamel.amber, 0.2 * on * alpha * shine * halo),
      );
    }
    disc(x, y, radius * 1.28, paint(Enamel.plum, alpha));
    final glass = blend(Enamel.clay, Enamel.amber, on);
    disc(x, y, radius, on > 0.5 ? light(glass, alpha) : paint(glass, alpha));
    final core = light(Enamel.cream, saturate(on * 1.4 - 0.4) * alpha);
    disc(x - radius * 0.15, y - radius * 0.15, radius * 0.5, core);
  }

  /// Bulbs around [shape] with the light running from each to the next.
  void marquee(
    Outline shape,
    double spacing,
    double radius, {
    double lit = 1,
    double alpha = 1,
    double speed = 1,
  }) {
    if (alpha < 0.01) return;
    // Whole groups of three, so the chase has no seam.
    final count = (shape.path.length / spacing / 3).round() * 3;
    for (final (i, place) in shape.spread(count).indexed) {
      final wave = 0.5 + 0.5 * math.cos((i / 3 - time * speed) * 2 * math.pi);
      final on = lit * (0.22 + 0.78 * wave * wave);
      bulb(place.x, place.y, radius * (0.4 + 0.6 * alpha), on, alpha);
    }
  }

  static final CanvasPath _gas = CanvasPath();

  /// A bent glass tube, thin and bright with a halo around it. [on] is how
  /// strongly the gas burns, and [reach] how much of the tube it has filled.
  void neon(
    CanvasPath tube,
    double width,
    Color color,
    double on, {
    double reach = 1,
  }) {
    var lit = tube;
    if (reach > 0 && reach < 1) {
      lit = _gas
        ..reset()
        ..addTrimmed(tube, 0, tube.length * reach);
    }
    void halo(double size, double strength) {
      if (flat || on < 0.01 || reach <= 0) return;
      final glow = light(color, strength * on * shine * this.halo);
      stroke(lit, glow, width * size);
    }

    final cold = paint(blend(Enamel.plum, Enamel.clay, 0.65));
    stroke(tube, cold, width * 0.7);
    halo(5.5, 0.22);
    halo(2.8, 0.36);
    if (reach <= 0) return;
    Rgba burning(Color hot) {
      final Rgba(:r, :g, :b) = light(hot);
      double mix(double from, double to) => from + (to - from) * on;
      return Rgba(mix(cold.r, r), mix(cold.g, g), mix(cold.b, b));
    }

    if (!flat) stroke(lit, burning(color), width);
    // Without gloss the core alone is the whole tube.
    final core = burning(blend(color, Enamel.cream, 0.9));
    stroke(lit, core, width * (1 - 0.48 * shine));
  }

  // --- Type ---

  /// Sets [text] with the middle of its capitals at [y]. [anchor] is the part
  /// of its width that lies left of [x].
  void letter(
    Face face,
    String text,
    double x,
    double y,
    double size,
    Rgba color, {
    double anchor = 0.5,
  }) {
    final layout = Lettering.of(face, text);
    final scale = size / Lettering._size;
    final width = face == Face.shade
        ? Lettering.width(Face.solid, text, Lettering._size)
        : layout.width;
    final capital = face.index < Face.road.index ? 72.0 : 70.0;
    list
      ..save()
      ..translate(x, y)
      ..scale(scale)
      ..translate(
        -width * anchor - (face == Face.shade ? 11.5 : 0),
        capital / 2 - layout.lines.first.baseline,
      );
    // No softened edges here, which would add weight to small letters.
    plain
        ? list.drawCanvasPath(Lettering.outlines(face, text), color)
        : list.drawText(layout, color: color);
    list.restore();
  }

  /// Hand painted sign lettering, a cast shade, a line and a face.
  void signage(
    String text,
    double x,
    double y,
    double size, {
    Color face = Enamel.cream,
    Color line = Enamel.tomato,
    Color shade = Enamel.plum,
    double anchor = 0.5,
    double alpha = 1,
  }) {
    letter(Face.shade, text, x, y, size, paint(shade, alpha), anchor: anchor);
    letter(Face.solid, text, x, y, size, paint(line, alpha), anchor: anchor);
    letter(Face.inline, text, x, y, size, paint(face, alpha), anchor: anchor);
  }

  // --- Instruments ---

  /// A window onto [count] numbered drums, centered on ([x], [y]).
  ///
  /// The transform must keep the window level, since it clips.
  void drums(
    double value,
    int count,
    double x,
    double y,
    double width,
    double height, {
    Color drum = Enamel.cream,
    Color ink = Enamel.plum,
    Color? last,
  }) {
    final all = width * count, left = x - all / 2, top = y - height / 2;
    box(left - 5, top - 5, all + 10, height + 10, paint(Enamel.plum), 7);
    list
      ..save()
      ..clipRect(Rect2D.fromLTWH(left, top, all, height));
    for (var i = 0; i < count; i++) {
      final place = count - 1 - i;
      final special = place == 0 && last != null;
      final middle = left + width * (i + 0.5);
      box(
        left + width * i + 0.75,
        top,
        width - 1.5,
        height,
        paint(special ? last : drum),
      );
      final turns = drumTurns(value, place);
      for (var step = -1; step <= 2; step++) {
        final digit = turns.floor() + step;
        // Numerals ride around the drum, so they flatten toward its edges.
        final angle = (digit - turns) * 0.7;
        if (angle.abs() > 1.3) continue;
        list
          ..save()
          ..translate(middle, y + math.sin(angle) * height * 1.3)
          ..scale(1, math.cos(angle));
        letter(Face.solid, '${digit % 10}', 0, 0, height * 0.78, paint(ink));
        list.restore();
      }
    }
    if (!flat) {
      list.drawRect(
        Rect2D.fromLTWH(left, top, all, height),
        Rgba.white,
        gradient: CanvasGradient.linear(
          Vector2(0, top),
          Vector2(0, top + height),
          [
            paint(Enamel.plum, 0.72 * shine),
            paint(Enamel.plum, 0),
            paint(Enamel.plum, 0),
            paint(Enamel.plum, 0.72 * shine),
          ],
          stops: const [0, 0.32, 0.66, 1],
        ),
      );
    }
    list.restore();
  }

  /// A tapered needle from its hub, pointing up at 0 and turning clockwise.
  void needle(double x, double y, double length, double angle, Color color) {
    at(x, y, turn: angle, () {
      final half = length * 0.07;
      final blade = _needles[length] ??= CanvasPath()
        ..moveTo(-half, length * 0.22)
        ..lineTo(-half * 0.25, -length)
        ..lineTo(half * 0.25, -length)
        ..lineTo(half, length * 0.22)
        ..close();
      at(1.5, 2.5, () => fill(blade, paint(Enamel.plum, 0.45)));
      fill(blade, light(color));
    });
    disc(x, y, length * 0.17, paint(Enamel.plum));
    disc(x, y, length * 0.09, paint(Enamel.rose));
  }

  static final Map<double, CanvasPath> _needles = {};

  // --- Pictograms, drawn around the origin about 20 across ---

  void gear(double x, double y, double size, Rgba color, Rgba hole) =>
      at(x, y, () {
        list.scale(size / 20);
        for (var i = 0; i < 8; i++) {
          at(
            0,
            0,
            turn: i * math.pi / 4,
            () => box(-2.6, -11, 5.2, 7, color, 1.4),
          );
        }
        disc(0, 0, 7.8, color);
        disc(0, 0, 3.4, hole);
      });

  void house(double x, double y, double size, Rgba color, Rgba door) =>
      at(x, y, () {
        list.scale(size / 20);
        fill(_roof, color);
        box(-6.5, -1, 13, 9.5, color, 1);
        box(-2, 2.5, 4, 6, door, 0.8);
      });

  static final CanvasPath _roof = Outline(const [
    (0, -11, 1.5),
    (11, 0, 1.5),
    (-11, 0, 1.5),
  ]).path;

  /// An arrow that runs ahead, and bends aside by [bend] lanes on the way.
  void laneArrow(double x, double y, double size, Rgba color, double bend) =>
      at(x, y, () {
        list.scale(size / 20);
        final side = 11 * bend;
        final shaft = CanvasPath()
          ..moveTo(-side / 2, 11)
          ..cubicTo(-side / 2, 1, side / 2, 4, side / 2, -4);
        stroke(shaft, color, 4.4);
        final tip = CanvasPath()
          ..moveTo(side / 2 - 7, -3)
          ..lineTo(side / 2, -12)
          ..lineTo(side / 2 + 7, -3)
          ..close();
        fill(tip, color);
      });

  /// A leap over a rock.
  void leap(double x, double y, double size, Rgba color) => at(x, y, () {
    list.scale(size / 20);
    fill(_rock, color);
    stroke(_hop, color, 3);
    fill(_landing, color);
  });

  static final CanvasPath _rock = Outline(const [
    (-3.5, 2.5, 1),
    (3, 1.5, 1),
    (5, 9, 1),
    (-5, 9, 1),
  ]).path;
  static final CanvasPath _hop = CanvasPath()
    ..moveTo(-10, 8)
    ..cubicTo(-9, -9, 5, -12, 8.4, 0);
  static final CanvasPath _landing = CanvasPath()
    ..moveTo(4, 0.5)
    ..lineTo(12.6, -1.6)
    ..lineTo(10, 7.5)
    ..close();

  /// A half disc of the setting sun in bands, resting on the origin.
  void setting(double radius, {double shine = 1}) {
    for (var i = 0; i < 6; i++) {
      final low = i / 6, high = (i + 0.86 - i * 0.02) / 6;
      final band = _bands[(radius, i)] ??= () {
        final path = CanvasPath();
        for (var step = 0; step <= 21; step++) {
          final back = step > 10;
          final t = (back ? 21 - step : step) / 10;
          final up = low + (high - low) * t;
          final out = math.sqrt(1 - up * up) * radius * (back ? 1 : -1);
          step == 0
              ? path.moveTo(out, -up * radius)
              : path.lineTo(out, -up * radius);
        }
        return path..close();
      }();
      fill(band, paint(blend(Enamel.tomato, Enamel.mustard, i / 4 * shine)));
    }
  }

  static final Map<(double, int), CanvasPath> _bands = {};
}

/// Something the player can press. It is drawn by its screen, which reads how
/// focused and how pressed it is from here.
class Control {
  Control(this.name, {this.onPress, this.onStep, this.onDrag, this.value});

  /// What a screen reader calls it, and its setting.
  final String name;
  final String Function()? value;
  final void Function()? onPress;

  /// Turns it one notch back or on.
  final void Function(int by)? onStep;

  /// Follows a finger, given its place across the control from 0 to 1.
  final void Function(double across)? onDrag;

  /// Where it answers, in logical pixels.
  Rect2D bounds = Rect2D.zero;

  final Spring focus = Spring.withResponse(response: 0.28, dampingRatio: 0.8);
  final Spring press = Spring.withResponse(response: 0.22, dampingRatio: 0.45);

  void update(double dt, {required bool focused, required bool held}) {
    focus.target = focused ? 1 : 0;
    press.target = held ? 1 : 0;
    focus.update(dt);
    press.update(dt);
  }
}
