import 'dart:math';

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart';

/// The colors everything drawn by hand is made of, each named for where it is
/// found in the scene.
abstract final class Palette {
  static const plum = Rgba.fromArgb32(0xFF3E2A41);
  static const chalk = Rgba.fromArgb32(0xFFF4E8D4);
  static const apricot = Rgba.fromArgb32(0xFFF2B98A);
  static const sunCream = Rgba.fromArgb32(0xFFFFF0CF);
  static const terracotta = Rgba.fromArgb32(0xFFC4674A);
  static const skyPink = Rgba.fromArgb32(0xFFE3B7BD);
  static const slate = Rgba.fromArgb32(0xFF5E6B80);
  static const moonlight = Rgba.fromArgb32(0xFFC9D4F2);
}

Rgba mixInk(Rgba a, Rgba b, double t) => Rgba(
  a.r + (b.r - a.r) * t,
  a.g + (b.g - a.g) * t,
  a.b + (b.b - a.b) * t,
  a.a + (b.a - a.a) * t,
);

/// The palette as the hour leaves it. Night turns the ink on the sky to
/// moonlight and cools the paper, which stays pale enough to write on.
class Tones {
  Tones(this.ink, this.night, {required this.isPrint})
    : _exposure = null,
      paper = mixInk(Palette.chalk, Palette.moonlight, 0.55 * night),
      pageInk = mixInk(Palette.plum, const Rgba.fromArgb32(0xFF22264E), night),
      quiet = mixInk(Palette.slate, const Rgba.fromArgb32(0xFF4A5488), night),
      red = mixInk(
        Palette.terracotta,
        const Rgba.fromArgb32(0xFF9A5C7E),
        0.6 * night,
      ),
      sun = mixInk(Palette.apricot, Palette.sunCream, 0.4 + 0.3 * night) {
    ruled = mixInk(paper, quiet, 0.16);
    margin = mixInk(paper, red, 0.4);
  }

  /// How dark it is, from 0 to 1.
  final double night;

  /// For marks made straight on the sky.
  final Rgba ink;
  final Rgba paper, pageInk, quiet, red, sun;

  /// The lines printed on a page, mixed with its paper so they are opaque.
  late final Rgba ruled, margin;

  /// Whether fills sit a hair off their outlines, as a quick print leaves them.
  final bool isPrint;
  double get slip => isPrint ? 1 : 0;

  final double? _exposure;

  Tones._(
    this.ink,
    this.paper,
    this.pageInk,
    this.quiet,
    this.red,
    this.sun,
    this._exposure, {
    required this.night,
    required this.isPrint,
  });

  /// The same tones for a layer the scene lights, brightened by as much as
  /// [exposure] and the tone mapping will take from them.
  Tones inScene(double exposure) {
    Rgba seen(Rgba color) => _beforeToneMapping(color, exposure);
    return Tones._(
        seen(ink),
        seen(paper),
        seen(pageInk),
        seen(quiet),
        seen(red),
        seen(sun),
        exposure,
        night: night,
        isPrint: isPrint,
      )
      ..ruled = seen(ruled)
      ..margin = seen(margin);
  }

  /// [color] as it has to be given to a layer drawn in these tones.
  Rgba seen(Rgba color) => switch (_exposure) {
    final exposure? => _beforeToneMapping(color, exposure),
    null => color,
  };
}

// Undoes the scene's neutral tone mapping, all but the slight fading it gives
// to the brightest colors.
Rgba _beforeToneMapping(Rgba color, double exposure) {
  double decode(double v) =>
      v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4).toDouble();
  double encode(double v) =>
      v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4).toDouble() - 0.055;
  var (r, g, b) = (decode(color.r), decode(color.g), decode(color.b));
  // Highlights roll off above this, and never quite reach white.
  const start = 0.76, room = 1 - start;
  final peak = max(r, max(g, b));
  if (peak > start) {
    final full = room * room / (1 - min(peak, 0.985)) - room + start;
    (r, g, b) = (r * full / peak, g * full / peak, b * full / peak);
  }
  final low = min(r, min(g, b));
  final lift = low < 0.04 ? sqrt(max(0, low) / 6.25) - low : 0.04;
  double back(double v) => encode((v + lift) / exposure);
  return Rgba(back(r), back(g), back(b), color.a);
}

/// The voice a line is set in.
enum Voice { carved, quiet }

/// Sets type from the two faces of one family, and hands out letters as paths.
class Lettering {
  Lettering._(this._upright, this._italic);

  final FontCollection _upright, _italic;
  final Map<Object, TextLayout> _set = {};

  static Future<Lettering> load() async {
    Future<FontCollection> face(String file) async {
      final data = await rootBundle.load('assets/fonts/$file');
      return FontCollection()..add(data.buffer.asUint8List());
    }

    return Lettering._(
      await face('Fraunces.ttf'),
      await face('Fraunces-Italic.ttf'),
    );
  }

  /// Whether words are drawn as pictures of themselves, kept from frame to
  /// frame, instead of solved from their curves at every pixel. Far cheaper on
  /// a slow GPU, and a picture can still move, roll and fade.
  bool isKept = false;
  final Map<TextLayout, CanvasPath> _paths = Map.identity();

  // Everything is laid out once at this size and scaled where it is drawn.
  static const double _em = 100;

  TextLayout _layout(
    String text,
    FontCollection face,
    _Cut cut, [
    double size = _em,
  ]) => _set[(text, face, cut, size)] ??= TextLayout(face, [
    StyledText(
      text,
      TextRunStyle(
        size: size,
        variations: {
          'opsz': cut.optical,
          'wght': cut.weight,
          'SOFT': cut.soft,
          'WONK': cut.wonk,
        },
      ),
    ),
  ]);

  // Blended in the scene's light, dark letters come out a little thin.
  _Cut _cutOf(Voice voice) => switch (voice) {
    Voice.carved => (optical: 48, weight: 640, soft: 100, wonk: 0),
    Voice.quiet => (optical: 18, weight: isKept ? 490 : 430, soft: 60, wonk: 1),
  };

  FontCollection _faceOf(Voice voice) =>
      voice == Voice.quiet ? _italic : _upright;

  double widthOf(String text, double size, Voice voice) =>
      _layout(text, _faceOf(voice), _cutOf(voice)).width * size / _em;

  /// Writes [text] with its baseline at [y]. [align] is 0 to start at [x], 0.5
  /// to center there and 1 to end there.
  void write(
    DrawList2D list,
    String text,
    double x,
    double y,
    double size,
    Rgba color, {
    Voice voice = Voice.carved,
    double align = 0,
  }) => _draw(
    list,
    _layout(text, _faceOf(voice), _cutOf(voice)),
    x,
    y,
    size,
    color,
    align,
  );

  void _draw(
    DrawList2D list,
    TextLayout layout,
    double x,
    double y,
    double size,
    Rgba color,
    double align, {
    bool isHuge = false,
  }) {
    if (color.a <= 0.003) return;
    final scale = size / _em, top = -layout.lines.first.baseline;
    list
      ..save()
      ..translate(x - layout.width * scale * align, y)
      ..scale(scale);
    if (isKept) {
      final path = _paths[layout] ??= CanvasPath()..addText(layout, y: top);
      // The score is too large to keep a picture of every cut, and at its size
      // a filled outline costs as little.
      list.drawCanvasPath(path, color, raster: !isHuge, smoothEdges: isHuge);
    } else {
      list.drawText(layout, y: top, color: color, lane: TextLane.curves);
    }
    list.restore();
  }

  /// How many cuts a numeral has between its lightest and its heaviest.
  static const int _cuts = 10;

  TextLayout _numeral(String digit, int cut) => _layout(digit, _upright, (
    optical: 144,
    weight: 420 + 48.0 * cut,
    soft: 100.0 * cut / _cuts,
    wonk: 0,
  ));

  /// The width every digit is given at [weight], so a changing number holds
  /// still.
  double digitWidth(double size, double weight) {
    final at = saturate(weight) * _cuts;
    final low = _numeral('0', at.floor()).width;
    final high = _numeral('0', at.ceil()).width;
    return (low + (high - low) * (at - at.floor())) * size / _em;
  }

  /// Draws one digit as heavy and as soft as [weight], from 0 to 1. Between two
  /// cuts it is a blend of both, since every cut of the font is kept.
  void digit(
    DrawList2D list,
    String text,
    double x,
    double y,
    double size,
    Rgba color,
    double weight,
  ) {
    final at = saturate(weight) * _cuts, low = at.floor();
    final t = at - low;
    void cut(int which, double share) {
      final layout = _numeral(text, which);
      final faded = color.withAlpha(color.a * share);
      _draw(list, layout, x, y, size, faded, 0.5, isHuge: true);
    }

    // The lower cut stays whole until the upper one covers it.
    cut(low, saturate(2 - 2 * t));
    if (t > 0) cut(low + 1, saturate(2 * t));
  }

  /// [text] at its heaviest and roundest, for letters to be cut from.
  TextLayout solid(String text) =>
      _layout(text, _upright, (optical: 144, weight: 900, soft: 100, wonk: 0));

  final Map<String, CanvasPath> _outlines = {};
  final CanvasPath _inkSoFar = CanvasPath();

  /// Writes quiet words on by hand. The pen goes round their outlines and the
  /// ink fills in behind it, all of it done when [written] reaches 1.
  void writeOn(
    DrawList2D list,
    String text,
    double x,
    double y,
    double size,
    Rgba color,
    double written, {
    required bool isTraced,
  }) {
    if (written <= 0) return;
    final fill = isTraced ? Ease.inOutSine((written - 0.5) / 0.5) : written;
    final filled = color.withAlpha(color.a * fill);
    write(list, text, x, y, size, filled, voice: Voice.quiet);
    if (!isTraced || written >= 1) return;
    final layout = _layout(text, _italic, _cutOf(Voice.quiet));
    final outline = _outlines[text] ??= CanvasPath()
      ..addText(layout, y: -layout.lines.first.baseline);
    _inkSoFar
      ..reset()
      ..addTrimmed(outline, 0, outline.length * saturate(written / 0.8));
    list
      ..save()
      ..translate(x, y)
      ..scale(size / _em)
      ..drawCanvasPath(
        _inkSoFar,
        color.withAlpha(color.a * (1 - fill)),
        strokeWidth: 1.1 * _em / size,
        cap: StrokeCap2D.round,
        join: StrokeJoin2D.round,
      )
      ..restore();
  }
}

typedef _Cut = ({double optical, double weight, double soft, double wonk});

/// The space between an oval and a smaller one, [width] wide. Filled, it shades
/// only the ring, where a stroked circle shades its whole square.
CanvasPath ringPath(double rx, double ry, double width) {
  final half = width / 2;
  Rect2D oval(double by) =>
      Rect2D.fromLTRB(-rx - by, -ry - by, rx + by, ry + by);
  return CanvasPath(fillType: PathFillType2D.evenOdd)
    ..addOval(oval(half))
    ..addOval(oval(-half));
}

/// The same for a rounded box, [radius] to the middle of the band.
CanvasPath boxRingPath(double hw, double hh, double radius, double width) {
  final path = CanvasPath(fillType: PathFillType2D.evenOdd);
  for (final by in [width / 2, -width / 2]) {
    final x = hw + by, y = hh + by, r = max(0.0, radius + by);
    const w = sqrt1_2;
    path
      ..moveTo(-x + r, -y)
      ..lineTo(x - r, -y)
      ..conicTo(x, -y, x, -y + r, w)
      ..lineTo(x, y - r)
      ..conicTo(x, y, x - r, y, w)
      ..lineTo(-x + r, y)
      ..conicTo(-x, y, -x, y - r, w)
      ..lineTo(-x, -y + r)
      ..conicTo(-x, -y, -x + r, -y, w)
      ..close();
  }
  return path;
}

/// A fixed oddity between -1 and 1 for thing number [index], one per [seed].
double quirk(int index, double seed) => sin(index * seed + seed);

/// A stroke of a pen, swelling in the middle and lifting at the ends. [drawn]
/// is how much of it is on the page, and [seed] is whose hand it is.
void penStroke(
  DrawList2D list,
  Vector2 from,
  Vector2 to,
  double width,
  Rgba color, {
  double drawn = 1,
  double bow = 0,
  int seed = 0,
}) {
  if (drawn <= 0.002 || color.a <= 0.003) return;
  const steps = 14;
  final along = to - from;
  final side = Vector2(-along.y, along.x)..normalize();
  final tremble = width * 0.16;
  final left = <Vector2>[], right = <Vector2>[];
  for (var i = 0; i <= steps; i++) {
    final t = i / steps * min(1, drawn);
    final drift = bow * sin(pi * t) + tremble * sin(i * 0.9 + seed * 2.3);
    final center = from + along * t + side * drift;
    // The nib presses in, travels and lifts. The live end is always lifting.
    final press = sin(pi * (0.08 + 0.84 * i / steps));
    final half = side * (width * (0.3 + 0.7 * press) / 2);
    left.add(center + half);
    right.add(center - half);
  }
  final path = CanvasPath()..moveTo(left.first.x, left.first.y);
  for (final point in [...left.skip(1), ...right.reversed]) {
    path.lineTo(point.x, point.y);
  }
  list.drawCanvasPath(path..close(), color, smoothEdges: true);
}

/// A rounded stone seen from the front, never quite the same twice.
CanvasPath pebble(double width, double height, int seed) {
  final path = CanvasPath();
  const points = 9;
  Vector2 at(int i) {
    final angle = 2 * pi * i / points;
    final reach = 1 + 0.05 * quirk(i % points + seed * 11, 2.7);
    // Between an ellipse and a box, which is what water leaves of a stone.
    final c = cos(angle), s = sin(angle);
    final square = pow(pow(c.abs(), 2.8) + pow(s.abs(), 2.8), -1 / 2.8);
    final r = reach * square;
    return Vector2(c * width / 2 * r, s * height / 2 * r);
  }

  final first = (at(0) + at(1)) / 2;
  path.moveTo(first.x, first.y);
  for (var i = 1; i <= points; i++) {
    final control = at(i), next = (at(i) + at(i + 1)) / 2;
    path.quadraticBezierTo(control.x, control.y, next.x, next.y);
  }
  return path..close();
}

/// The score. Each digit is a stone of its own that drops in, and the whole
/// number grows heavier and rounder with a streak. It hangs in the sky during a
/// run and is carried down onto the page at the end of one.
class Numeral {
  Numeral(this.type);

  final Lettering type;
  final List<_Digit> _digits = [];
  String _shown = '';

  /// Where it is, in pixels from the middle of the view, by the middle of its
  /// baseline.
  final Spring2 place = Spring2.withResponse(response: 0.8, dampingRatio: 0.82);
  final Spring size = Spring.withResponse(response: 0.8, dampingRatio: 0.85);
  final Spring alpha = Spring.withResponse(response: 0.5);

  /// From the lightest cut (0) to the heaviest and softest (1).
  final Spring weight = Spring.withResponse(response: 0.5, dampingRatio: 0.45);

  /// How far it has come off the sky and onto the page.
  final Spring onPage = Spring.withResponse(response: 0.35);

  void show(int value) {
    final text = '$value';
    if (text == _shown) return;
    final old = _shown;
    _shown = text;
    for (var i = 0; i < text.length; i++) {
      // Counted from the units, so tens keep their place as they arrive.
      final place = text.length - 1 - i;
      final was = old.length > place ? old[old.length - 1 - place] : null;
      if (was == text[i]) continue;
      _retire(place);
      _digits.add(_Digit(text[i], place));
    }
    for (var place = text.length; place < old.length; place++) {
      _retire(place);
    }
  }

  void _retire(int place) {
    for (final digit in _digits) {
      if (digit.place != place || digit.isLeaving) continue;
      digit.isLeaving = true;
      digit.drop.target = 0.42;
      digit.alpha.target = 0;
    }
  }

  /// The left edge and the width of the number where it is now.
  double get width =>
      type.digitWidth(size.value, weight.value) * max(1, _shown.length);

  void update(double dt) {
    place.update(dt);
    size.update(dt);
    alpha.update(dt);
    weight.update(dt);
    onPage.update(dt);
    for (final digit in _digits) {
      digit.shift.target = digit.place - (_shown.length - 1) / 2;
      if (digit.isNew) digit.shift.snap(digit.shift.target);
      digit
        ..isNew = false
        ..drop.update(dt)
        ..shift.update(dt)
        ..alpha.update(dt);
    }
    _digits.removeWhere((d) => d.isLeaving && d.alpha.value < 0.004);
  }

  void draw(DrawList2D list, Rgba color, {required bool isPage}) {
    final share = isPage ? onPage.value : 1 - onPage.value;
    final strength = color.a * saturate(alpha.value) * saturate(share);
    if (strength < 0.004 || size.value < 1) return;
    final advance = type.digitWidth(size.value, weight.value);
    for (final digit in _digits) {
      final drop = digit.drop.value;
      // A digit that lands hard flattens for a moment, like the stones do.
      final press = digit.isLeaving ? 1.0 : 1 - 0.5 * max(0.0, drop);
      final fall = digit.isLeaving ? drop : min(0.0, drop);
      final x = place.value.x - digit.shift.value * advance;
      list
        ..save()
        ..translate(x, place.value.y + fall * size.value)
        ..scale(2 - press, press);
      type.digit(
        list,
        digit.text,
        0,
        0,
        size.value,
        color.withAlpha(strength * saturate(digit.alpha.value)),
        weight.value,
      );
      list.restore();
    }
  }
}

class _Digit {
  _Digit(this.text, this.place);

  final String text;
  final int place;

  /// Fractions of its size below where it belongs.
  final Spring drop = Spring.withResponse(
    response: 0.42,
    dampingRatio: 0.5,
    value: -0.7,
  )..target = 0;
  final Spring shift = Spring.withResponse(response: 0.4, dampingRatio: 0.7);
  final Spring alpha = Spring.withResponse(response: 0.22)..target = 1;
  bool isLeaving = false, isNew = true;
}

/// What the mark in the corner stands for.
enum CornerMark { pause, settings, resume, none }

/// The mark in the corner, three small stones that rearrange themselves. Two
/// stand upright to pause, both lie down while the game holds, and three sit in
/// a heap for the settings.
class CornerStones {
  static const Map<CornerMark, List<List<double>>> _poses = {
    // Each stone as x, y, width, height and lean.
    CornerMark.pause: [
      [-7, 0, 9, 27, -0.06],
      [7, 1, 10, 25, 0.07],
      [0, 14, 1, 1, 0],
    ],
    CornerMark.resume: [
      [-2, 5, 10, 24, 1.5],
      [3, -6, 9, 19, 1.68],
      [0, 14, 1, 1, 0],
    ],
    CornerMark.settings: [
      [0, 9, 27, 10, 0.03],
      [-2, 0, 19, 9, -0.08],
      [3, -8, 12, 8, 0.12],
    ],
  };

  final List<List<Spring>> _stones = [
    for (var i = 0; i < 3; i++)
      [
        for (final value in _poses[CornerMark.settings]![i])
          Spring.withResponse(
            response: 0.4 + 0.05 * i,
            dampingRatio: 0.55,
            value: value,
          ),
      ],
  ];
  final Spring _shown = Spring.withResponse(response: 0.4, dampingRatio: 0.7);
  final Spring _lit = Spring.withResponse(response: 0.25, dampingRatio: 0.6);
  final Spring _press = Spring.withResponse(response: 0.2, dampingRatio: 0.4);
  final Wiggle _idle = Wiggle(seed: 5, frequency: 0.5, amplitude: 0.05);

  /// The middle of the mark, in pixels from the middle of the view.
  Vector2 center = Vector2.zero();
  bool isLit = false;

  bool contains(Vector2 point) =>
      _shown.target > 0 &&
      (point.x - center.x).abs() < 30 &&
      (point.y - center.y).abs() < 30;

  void press() => _press.impulse(-7);

  void show(CornerMark mark) {
    _shown.target = mark == CornerMark.none ? 0 : 1;
    final pose = _poses[mark];
    if (pose == null) return;
    for (var i = 0; i < 3; i++) {
      for (var j = 0; j < 5; j++) {
        _stones[i][j].target = pose[i][j];
      }
    }
  }

  void update(double dt) {
    _lit.target = isLit ? 1 : 0;
    for (final spring in [_shown, _lit, _press, ..._stones.expand((s) => s)]) {
      spring.update(dt);
    }
    _idle.update(dt);
  }

  void draw(DrawList2D list, Tones tones) {
    final shown = max(0.0, _shown.value);
    if (shown < 0.01) return;
    final lit = saturate(_lit.value);
    list
      ..save()
      ..translate(center.x, center.y)
      ..rotate(_idle.value + 0.12 * _lit.value)
      ..scale(shown * (1 + 0.14 * _lit.value + _press.value * 0.4));
    for (var i = 0; i < 3; i++) {
      final [x, y, width, height, lean] = [
        for (final spring in _stones[i]) spring.value,
      ];
      if (width < 1.6) continue;
      final path = _unit[i];
      list
        ..save()
        ..translate(x, y)
        ..rotate(lean)
        ..scale(width, height);
      final fill = mixInk(tones.ink.withAlpha(0.18), tones.sun, lit);
      list
        ..drawCanvasPath(path, tones.ink.withAlpha(0.85), smoothEdges: true)
        ..scale(1 - 3.2 / width, 1 - 3.2 / height)
        ..translate(tones.slip * 1.2 / width, tones.slip * 0.9 / height)
        ..drawCanvasPath(
          path,
          mixInk(tones.paper, fill.withAlpha(1), 0.25 + 0.75 * lit),
          smoothEdges: true,
        )
        ..restore();
    }
    list.restore();
  }

  static final List<CanvasPath> _unit = [
    for (var i = 0; i < 3; i++) pebble(1, 1, i + 2),
  ];
}

/// The line of quiet writing under the title, with a stroke drawn beneath it.
class Prompt {
  Prompt(this.type);

  final Lettering type;
  String _text = '';
  String _next = '';
  final Spring _shown = Spring.withResponse(response: 0.55, dampingRatio: 0.8);
  double _wait = 0, _time = 0;
  bool _isOpen = false;

  /// The middle of the line, in pixels from the middle of the view.
  Vector2 center = Vector2.zero();
  double size = 24;

  void show(String text, {double delay = 0}) {
    if (!_isOpen) _wait = delay;
    _isOpen = true;
    _next = text;
  }

  void hide() => _isOpen = false;

  void update(double dt) {
    _wait -= dt;
    _time += dt;
    // New words wait for the old ones to go.
    final isStale = _text != _next;
    _shown.target = _isOpen && !isStale && _wait <= 0 ? 1 : 0;
    if (isStale && _shown.value < 0.02) _text = _next;
    _shown.update(dt);
  }

  void draw(DrawList2D list, Tones tones) {
    final shown = _shown.value;
    if (shown < 0.01) return;
    final words = _text.split(' ');
    final space = size * 0.26;
    final widths = [
      for (final word in words) type.widthOf(word, size, Voice.quiet),
    ];
    final width = widths.fold(space * (words.length - 1), (a, b) => a + b);
    var x = center.x - width / 2;
    for (var i = 0; i < words.length; i++) {
      // Each word floats on its own small swell.
      final own = saturate(shown * 1.6 - i * 0.6 / words.length);
      final bob = 1.6 * sin(_time * 1.5 - i * 0.7);
      final y = center.y + (1 - own) * 16 + bob;
      final color = tones.ink.withAlpha(own);
      type.write(list, words[i], x, y, size, color, voice: Voice.quiet);
      x += widths[i] + space;
    }
    penStroke(
      list,
      center + Vector2(-width * 0.32, size * 0.46),
      center + Vector2(width * 0.34, size * 0.4),
      size * 0.1,
      tones.red.withAlpha(saturate(shown)),
      drawn: saturate(shown * 1.5 - 0.5),
      bow: size * 0.12,
      seed: 3,
    );
  }
}

/// One stone of the run as the notebook records it, from the front.
typedef Course = ({double x, double width, double height, Rgba color});

/// The page a run is written up on. It falls onto the table, the hand draws the
/// cairn from the foot up, and the best height is marked on a rod beside it.
class NotebookPage {
  NotebookPage(this.type);

  final Lettering type;
  final Spring _fall = Spring.withResponse(response: 0.75, dampingRatio: 0.62);
  final Spring _tilt = Spring.withResponse(response: 0.9, dampingRatio: 0.4);
  double _written = 0;
  bool _isOpen = false;
  double _wait = 0;

  List<Course> _courses = const [];
  Course? _fallen;
  int _best = 0, _before = 0;
  bool _isBest = false;

  /// The page at rest, in pixels from the middle of the view.
  Vector2 center = Vector2.zero();
  double width = 340, height = 440;

  /// How many digits the number has, which decides how large it can be.
  int digits = 2;

  bool get isVisible => _fall.value > 0.004 || _isOpen;

  static const double _rest = -0.035;

  void open(
    List<Course> courses, {
    required int best,
    required int before,
    required bool isBest,
    Course? fallen,
    double delay = 0,
  }) {
    _courses = courses;
    _fallen = fallen;
    _best = best;
    _before = before;
    _isBest = isBest;
    _written = 0;
    _lineScale = 0;
    _wait = delay;
    if (_fall.value < 0.01) _tilt.snap(-0.5);
    _isOpen = true;
  }

  void close() => _isOpen = false;

  void update(double dt) {
    _wait -= dt;
    final isDown = _isOpen && _wait <= 0;
    _fall.target = isDown ? 1 : 0;
    _tilt.target = isDown ? _rest : (_isOpen ? -0.5 : 0.35);
    _fall.update(dt);
    _tilt.update(dt);
    if (isDown && _fall.value > 0.8) _written += dt;
  }

  bool get isWritten => _isOpen && _written > (_isBest ? 2.4 : 1.6);

  /// How far along a stroke is that starts at [start] and takes [length].
  double _pen(double start, double length) =>
      Ease.inOutSine((_written - start) / length);

  /// Where the big numeral belongs, by the middle of its baseline.
  Vector2 numeralPlace(double numeralWidth) =>
      center +
      _turned(
        Vector2(-width * 0.41 + numeralWidth / 2, -height * 0.5 + height * 0.5),
      );

  double get numeralSize => height * 0.52 * min(1, 2.2 / digits);

  static Vector2 _turned(Vector2 v) => Vector2(
    v.x * cos(_rest) - v.y * sin(_rest),
    v.x * sin(_rest) + v.y * cos(_rest),
  );

  void draw(DrawList2D list, Tones tones, double viewHeight) {
    if (_fall.value < 0.004 && !_isOpen) return;
    final away = 1 - _fall.value;
    // In from above and out below, a sheet on the air rather than a panel.
    final lift = (_isOpen ? -1 : 1) * away * viewHeight * 1.1;
    list
      ..save()
      ..translate(center.x, center.y + lift)
      ..rotate(_tilt.value);
    _drawSheet(list, tones, away);
    _drawWriting(list, tones);
    _drawCairn(list, tones);
    list.restore();
  }

  late final List<double> _edge = [
    for (var i = 0; i < 64; i++) 1.6 * quirk(i, 3.7) + 1.2 * quirk(i, 1.3),
  ];

  // Torn by hand along a ruler, so the edges wander but the corners hold.
  CanvasPath _addSheet(CanvasPath path, double grow, Vector2 by) {
    final w = width / 2 + grow, h = height / 2 + grow;
    var n = 0;
    void side(Vector2 from, Vector2 to, Vector2 out) {
      for (var i = 0; i < 16; i++) {
        final at = from + (to - from) * (i / 16) + out * _edge[n++] + by;
        n == 1 ? path.moveTo(at.x, at.y) : path.lineTo(at.x, at.y);
      }
    }

    side(Vector2(-w, -h), Vector2(w, -h), Vector2(0, 1));
    side(Vector2(w, -h), Vector2(w, h), Vector2(1, 0));
    side(Vector2(w, h), Vector2(-w, h), Vector2(0, 1));
    side(Vector2(-w, h), Vector2(-w, -h), Vector2(1, 0));
    return path..close();
  }

  (double, double)? _sheetSize;
  late CanvasPath _face, _shadow;
  double _shadowGap = -1;

  void _drawSheet(DrawList2D list, Tones tones, double away) {
    if (_sheetSize != (width, height)) {
      _sheetSize = (width, height);
      _face = _addSheet(CanvasPath(), 0, Vector2.zero());
      _shadowGap = -1;
    }
    // The shadow closes in as the page comes down to rest.
    final gap = 5 + 40 * away.abs();
    if (tones.isPrint) {
      // Only what shows past the sheet, since a slow GPU pays for the rest.
      if ((gap - _shadowGap).abs() > 0.01) {
        _shadowGap = gap;
        final by = Vector2(gap, gap * 1.4);
        final path = CanvasPath(fillType: PathFillType2D.evenOdd);
        _shadow = _addSheet(_addSheet(path, 0, by), -4, Vector2.zero());
      }
      list.drawCanvasPath(_shadow, tones.pageInk.withAlpha(0.16));
    }
    for (final (spread, alpha) in [(1.0, 0.16), (0.45, 0.14)]) {
      if (tones.isPrint) break;
      list
        ..save()
        ..translate(gap * spread, gap * 1.4 * spread)
        ..drawCanvasPath(_face, tones.pageInk.withAlpha(alpha))
        ..restore();
    }
    list.drawCanvasPath(_face, tones.paper);

    for (var y = -height / 2 + 34; y < height / 2 - 14; y += 24) {
      list.drawLine(
        Vector2(-width / 2 + 12, y),
        Vector2(width / 2 - 12, y + 0.6 * quirk(y.round(), 1.1)),
        tones.ruled,
        width: 1,
      );
    }
    final margin = -width * 0.45;
    list.drawLine(
      Vector2(margin, -height / 2 + 8),
      Vector2(margin + 1.5, height / 2 - 8),
      tones.margin,
      width: 1.2,
    );
  }

  void _drawWriting(DrawList2D list, Tones tones) {
    final left = -width * 0.41;
    final line = height * 0.12;
    final span = width * 0.44;
    penStroke(
      list,
      Vector2(left, line),
      Vector2(left + span, line - 3),
      3.4,
      tones.pageInk,
      drawn: _pen(0.25, 0.5),
      bow: 2,
      seed: 1,
    );
    final text = height * 0.086;
    void say(String words, double y, double start, Rgba color) {
      final written = saturate((_written - start) / 0.7);
      final isTraced = !tones.isPrint;
      type.writeOn(
        list,
        words,
        left,
        y,
        text,
        color,
        written,
        isTraced: isTraced,
      );
    }

    final stones = _courses.length - 3;
    say(
      stones == 1 ? 'stone high' : 'stones high',
      line + text * 1.25,
      0.5,
      tones.pageInk,
    );
    final below = line + text * 2.75;
    if (_isBest) {
      say('the highest yet', below, 1.9, tones.red);
      final width = type.widthOf('the highest yet', text, Voice.quiet);
      penStroke(
        list,
        Vector2(left, below + text * 0.36),
        Vector2(left + width, below + text * 0.28),
        2.6,
        tones.red,
        drawn: _pen(2.3, 0.4),
        bow: 2.5,
        seed: 4,
      );
    } else {
      say('best so far, $_best', below, 0.9, tones.quiet);
    }
  }

  void _drawCairn(DrawList2D list, Tones tones) {
    if (_courses.isEmpty) return;
    final foot = height * 0.42;
    final room = height * 0.76;
    final tall = _courses.fold(0.0, (sum, course) => sum + course.height);
    final scale = min(room / max(tall, 6), width * 0.06);
    final x = width * 0.25;

    // The ground it stands on.
    penStroke(
      list,
      Vector2(x - width * 0.2, foot + 2),
      Vector2(x + width * 0.24, foot),
      2.4,
      tones.pageInk,
      drawn: _pen(0.4, 0.4),
      seed: 6,
    );
    if (_lineScale != scale) {
      _lineScale = scale;
      _line.reset();
      _ends.clear();
      var y = 0.0;
      for (final course in _courses) {
        final w = course.width * scale, h = course.height * scale;
        _trace(course.x * scale - w / 2, y - h, w, h);
        _ends.add(_line.length);
        y -= h;
      }
    }
    // One line from the foot to the top, in the same time however tall it is.
    final reach = _line.length * Ease.inOutSine((_written - 0.6) / 1.4);
    list
      ..save()
      ..translate(x, foot);
    var y = 0.0;
    for (final (i, course) in _courses.indexed) {
      final h = course.height * scale, w = course.width * scale;
      y -= h;
      // A stone is washed in as the pen leaves it, never quite to its outline.
      final begun = i == 0 ? 0.0 : _ends[i - 1];
      final wash = saturate((reach - begun) / (_ends[i] - begun));
      if (wash <= 0) break;
      final slip = tones.slip * 1.6;
      list.drawRect(
        Rect2D.fromLTRB(
          course.x * scale - w / 2 + 0.8 + slip,
          y + 0.6 + slip * 0.6,
          course.x * scale + w / 2 - 0.4 + slip,
          y + h + slip * 0.6,
        ),
        mixInk(tones.paper, tones.seen(course.color), 0.85).withAlpha(wash),
        antiAlias: true,
      );
    }
    final pen = 0.7 + min(1.1, _courses.first.height * scale * 0.07);
    var stroke = _line;
    if (reach < _line.length) {
      stroke = _drawnLine
        ..reset()
        ..addTrimmed(_line, 0, reach);
    }
    list
      ..drawCanvasPath(
        stroke,
        tones.pageInk,
        strokeWidth: pen,
        cap: StrokeCap2D.round,
        join: StrokeJoin2D.round,
      )
      ..restore();
    _drawRod(list, tones, x + width * 0.19, foot, tall * scale);
    if (_fallen case final stone?) {
      _drawFall(list, tones, stone, Vector2(x, foot), tall, scale);
    }
  }

  final CanvasPath _way = CanvasPath(), _wayDrawn = CanvasPath();

  // The stone that missed, caught halfway down, and the way it went. [foot] is
  // where the cairn stands and [tall] how high it is.
  void _drawFall(
    DrawList2D list,
    Tones tones,
    Course stone,
    Vector2 foot,
    double tall,
    double scale,
  ) {
    final drawn = _pen(2.0, 0.7);
    if (drawn <= 0) return;
    final side = stone.x < 0 ? -1.0 : 1.0;
    final last = _courses.last;
    final from =
        foot + Vector2(last.x + side * last.width * 0.3, -tall) * scale;
    // Out over the edge and down, clear of the stones it passes.
    final widest = _courses.fold(0.0, (w, course) => max(w, course.width));
    final out = foot.x + side * (widest * scale / 2 + width * 0.038);
    final to = Vector2(out, foot.y - max(tall * scale * 0.42, height * 0.12));
    _way
      ..reset()
      ..moveTo(from.x, from.y - 5)
      ..cubicTo(
        from.x + (out - from.x) * 0.7,
        from.y - height * 0.07,
        out,
        from.y,
        to.x,
        to.y,
      );
    _wayDrawn
      ..reset()
      ..addTrimmed(_way, 0, _way.length * drawn);
    final trail = CanvasPath()..addDashed(_wayDrawn, const [5, 5]);
    list.drawCanvasPath(
      trail,
      tones.quiet,
      strokeWidth: 1.5,
      cap: StrokeCap2D.round,
    );
    final at = _way.pointAt(_way.length * drawn);
    final half =
        Vector2(max(7, stone.width * scale), max(3.4, scale * 0.42)) / 2;
    final rect = Rect2D.fromLTRB(-half.x, -half.y, half.x, half.y);
    list
      ..save()
      ..translate(at.x, at.y)
      ..rotate(side * 1.15 * drawn)
      ..opacity(saturate(drawn * 4))
      ..drawRRect(RRect2D.fromRectAndRadius(rect, 1.5), tones.pageInk)
      ..drawRRect(
        RRect2D.fromRectAndRadius(
          Rect2D.fromLTRB(
            -half.x + 1.1 + tones.slip,
            -half.y + 1.1,
            half.x - 1.1 + tones.slip,
            half.y - 0.9,
          ),
          1,
        ),
        mixInk(tones.paper, tones.seen(stone.color), 0.85),
      )
      ..restore();
  }

  final CanvasPath _line = CanvasPath(), _drawnLine = CanvasPath();
  final List<double> _ends = [];
  double _lineScale = 0;

  // Round one stone from its lower left, a little off square at each corner.
  void _trace(double x, double y, double w, double h) {
    final n = _ends.length;
    double off(double seed) => min(1.4, h * 0.07) * quirk(n, seed);
    _line
      ..moveTo(x + off(1.3), y + h)
      ..lineTo(x + off(2.1), y + off(3.7) + h * 0.12)
      ..quadraticBezierTo(x, y, x + w * 0.04, y + off(1.9))
      ..lineTo(x + w * 0.96, y + off(4.3))
      ..quadraticBezierTo(x + w, y, x + w + off(2.7), y + h * 0.14)
      ..lineTo(x + w + off(5.1), y + h)
      ..close();
  }

  // The mark waits at the old best, then climbs to the new one.
  void _drawRod(
    DrawList2D list,
    Tones tones,
    double x,
    double foot,
    double reach,
  ) {
    final stones = max(1, _courses.length - 3);
    double heightAt(int score) => reach * (score + 3) / (stones + 3);
    final top = max(reach, min(height * 0.8, heightAt(max(_best, _before))));
    penStroke(
      list,
      Vector2(x, foot),
      Vector2(x + 1, foot - top - 12),
      2.6,
      tones.pageInk,
      drawn: _pen(0.9, 0.7),
      seed: 9,
    );
    final climb = _isBest ? Ease.inOutBack((_written - 1.7) / 0.7) : 1.0;
    final from = min(top, heightAt(_before));
    final to = min(top, heightAt(_best));
    final y = foot - (from + (to - from) * climb);
    final shown = _pen(1.3, 0.35);
    if (shown <= 0) return;
    drawFlag(
      list,
      Vector2(x, y),
      min(30, width * 0.09) * shown,
      tones,
      _written * 2.4,
    );
  }
}

/// A strip of cloth knotted to a staff at [knot], [length] long, in the wind
/// at [time].
void drawFlag(
  DrawList2D list,
  Vector2 knot,
  double length,
  Tones tones,
  double time, {
  double alpha = 1,
}) {
  if (length.abs() < 1e-3 || alpha < 0.004) return;
  final half = length * 0.24;
  final wave = length * 0.09;
  double at(double t) => wave * t * 2 * sin(time - t * 3.6);
  CanvasPath cloth(double grow) => CanvasPath()
    ..moveTo(0, -half * 0.5 - grow)
    ..cubicTo(
      length * 0.33,
      -half - grow + at(0.4),
      length * 0.66,
      -half - grow + at(0.7),
      length + grow,
      -half * 0.8 - grow + at(1),
    )
    // Cut to a swallowtail, as cloth that has to last in wind is.
    ..lineTo(length * 0.8, at(0.85))
    ..lineTo(length + grow, half * 0.8 + grow + at(1))
    ..cubicTo(
      length * 0.66,
      half + grow + at(0.7),
      length * 0.33,
      half + grow + at(0.4),
      0,
      half * 0.5 + grow,
    )
    ..close();
  final slip = tones.slip * length * 0.03;
  list
    ..save()
    ..translate(knot.x, knot.y)
    ..drawCanvasPath(
      cloth(length * 0.035),
      tones.pageInk.withAlpha(alpha),
      smoothEdges: true,
    )
    ..translate(slip, slip)
    ..drawCanvasPath(cloth(0), tones.red.withAlpha(alpha), smoothEdges: true)
    ..restore()
    ..drawCircle(knot, length * 0.1, tones.pageInk.withAlpha(alpha));
}

/// What a settings stone shows on a face beside its word.
enum Picture {
  none,
  balance,
  one,
  two,
  three,
  groove,
  sunny,
  shaded,
  ringing,
  sunken, //
}

/// One stone of a menu.
class MenuItem {
  const MenuItem(
    this.word, {
    this.act,
    this.pick,
    this.note,
    this.next,
    this.picture = Picture.none,
    this.level = 0,
    this.notches = const [],
    this.notch = 0,
  });

  /// What is carved on the face in view.
  final String word;

  /// What is penciled beside the stone, naming the thing it sets.
  final String? note;

  /// What is carved on the face above, which is the next to roll into view.
  final MenuItem? next;

  final Picture picture;

  /// How many stones of the pile are standing, for [Picture.balance].
  final int level;

  /// The stops along a groove, for a value set by sliding a peg.
  final List<String> notches;
  final int notch;

  /// Presses the stone, or steps its value by the given amount.
  final void Function(int step)? act;

  /// Moves the peg straight to a notch.
  final void Function(int notch)? pick;

  bool looksLike(MenuItem other) =>
      word == other.word &&
      picture == other.picture &&
      next?.word == other.next?.word;
}

/// A menu stone's state. Its place in the scene is worked out by the world,
/// which owns the mesh.
class MenuStone {
  MenuStone(this.index);

  final int index;

  /// Out of view (0) and in its place (1).
  final Spring out = Spring.withResponse(response: 0.62, dampingRatio: 0.68);
  final Spring width = Spring.withResponse(
    response: 0.45,
    dampingRatio: 0.7,
    value: 3,
  );

  /// Quarter turns made so far.
  final Spring turn = Spring.withResponse(response: 0.5, dampingRatio: 0.6);
  final Spring focus = Spring.withResponse(response: 0.34, dampingRatio: 0.5);
  final Spring press = Spring.withResponse(response: 0.22, dampingRatio: 0.35);
  final Spring peg = Spring.withResponse(response: 0.38, dampingRatio: 0.55);
  final Spring pegOut = Spring.withResponse(response: 0.35, dampingRatio: 0.7);
  final Spring level = Spring.withResponse(response: 0.4, dampingRatio: 0.6);
  final Spring _noted = Spring.withResponse(response: 0.7);
  double wait = 0;
  bool isWanted = false;

  /// Whether it has come to rest since it last set off.
  bool isSettled = true;

  /// Whether it is down on the stone below with a face to the front.
  bool get isInPlace =>
      isWanted && out.value > 0.98 && (turn.value - turns).abs() < 0.03;

  /// Whether any of it could be in view.
  bool get isShown => out.value > 0.01 || out.target > 0;

  /// How much room the stones above leave for it.
  final Spring presence = Spring.withResponse(response: 0.45);

  /// Where the stack has put its middle, and how far around it is turned.
  final Vector3 middle = Vector3.zero();
  double yaw = 0;

  /// How high its middle is once everything has settled, and how far it is
  /// above the stone below.
  double rest = 0, gap = double.infinity;

  /// The side of its square end, and how far the peg stands out of the groove.
  static const double thick = 0.8;
  static const double pegWidth = 0.3, pegSize = 0.38;
  static const double _pegOutward = thick / 2 + 0.03;

  /// How far around it has rolled.
  double get roll => turn.value * pi / 2;

  /// How much it gives under a press, across its end both ways so that it is
  /// the same however it is turned.
  double get squash => max(0.75, 1 + press.value * 0.5);

  /// Which face the peg is on, in quarter turns, and how many stops it has.
  int _pegFace = 0, _pegStops = 0;

  /// Where the peg is before the stone is rolled, from its middle.
  Vector3 get pegPlace => Matrix3.rotationX(-_pegFace * pi / 2).transformed(
    Vector3(notchX(peg.value, _pegStops), -grooveY - 0.02, _pegOutward),
  );

  /// How far the stone reaches above and below its middle as it is turned now,
  /// with the peg, which swings out past the corners when it rolls.
  ({double above, double below}) get reach {
    final c = cos(roll), s = sin(roll), spread = c.abs() + s.abs();
    final body = thick / 2 * spread;
    final out = max(0.0, pegOut.value), at = pegPlace;
    if (out < 0.02) return (above: body * squash, below: body * squash);
    final y = at.y * c - at.z * s, half = pegSize / 2 * out * spread;
    return (
      above: max(body, y + half) * squash,
      below: max(body, half - y) * squash,
    );
  }

  /// The middle of its left end, in pixels from the middle of the view.
  final Vector2 end = Vector2.zero();

  /// What each of the four long faces carries.
  final List<MenuItem?> faces = List.filled(4, null);
  int turns = 0;
  String _note = '';

  MenuItem? get item => faces[turns % 4];
  bool get hasNote => isWanted && item?.note != null;

  /// How far it slides out when it has the focus.
  final Spring slide = Spring.withResponse(response: 0.34, dampingRatio: 0.5);

  /// Carves [next] on the coming face and rolls to it, or changes the face in
  /// place when only a peg moves.
  void take(MenuItem next, {int direction = 1}) {
    final now = item;
    final isSame = now != null && now.looksLike(next);
    if (!isSame && out.value > 0.05) turns += direction;
    _carve(turns % 4, next);
    // Rolling back, the face above is the one just left, which stays as it was.
    if (isSame || direction > 0 || out.value <= 0.05) {
      _carve((turns + 1) % 4, next.next);
    }
    turn.target = turns.toDouble();
    if (out.value <= 0.05) turn.snap(turns.toDouble());
    level.target = next.level.toDouble();
    if (next.picture == Picture.groove) peg.target = next.notch.toDouble();
  }

  /// How deep the carving on each face is, so words come up out of the stone.
  final List<double> _depths = List.filled(4, 0);

  void _carve(int face, MenuItem? next) {
    final now = faces[face];
    final isSame =
        next != null &&
        now != null &&
        now.word == next.word &&
        now.picture == next.picture;
    if (!isSame) _depths[face] = 0;
    faces[face] = next;
  }

  /// How squarely face number [face] is turned to the front.
  double _facing(int face) {
    final away = (turn.value - face) % 4;
    return saturate(1 - 1.6 * min(away, 4 - away));
  }

  void update(double dt) {
    final note = item?.note;
    final isOut = isWanted && out.value > 0.8;
    // The peg goes in before it comes out of another face.
    final hasGroove = item?.picture == Picture.groove;
    if (hasGroove && pegOut.value < 0.02) {
      _pegFace = turns;
      _pegStops = item!.notches.length;
    }
    // It waits for the stone to stop rolling, or the stone would ride up on it.
    final isStill =
        (turn.value - turns).abs() < 0.04 && turn.velocity.abs() < 0.8;
    final isOnFace = hasGroove && (turns - _pegFace) % 4 == 0;
    pegOut.target = isOnFace && (isStill || pegOut.target > 0) ? 1 : 0;
    slide.target = focus.target * (item?.note != null ? 0.13 : 0.3);
    // A note is rubbed out before another is written in its place.
    _noted.target = isOut && note == _note ? 1 : 0;
    if (note != _note && _noted.value < 0.02) _note = note ?? '';
    for (final spring in [
      out,
      width,
      turn,
      focus,
      press,
      peg,
      pegOut,
      level,
      presence,
      slide,
      _noted, //
    ]) {
      spring.update(dt);
    }
    for (var i = 0; i < 4; i++) {
      _depths[i] = min(1, _depths[i] + dt / 0.25);
    }
  }

  static const double _word = 0.5;

  /// The groove runs nearly the whole length of the stone.
  double get _reach => width.value / 2 - 0.36;

  /// Where notch [at] of [count] is along the groove, from the middle.
  double notchX(double at, int count) =>
      count < 2 ? 0 : _reach * 0.8 * (2 * at / (count - 1) - 1);

  /// Which notch is nearest to [x], given from the middle of the stone.
  int notchAt(double x, int count) =>
      ((x / (_reach * 0.8) + 1) / 2 * (count - 1)).round().clamp(0, count - 1);

  /// How low on the face the groove is.
  static const double grooveY = 0.17;

  /// How long a stone it takes to carry [item].
  double lengthFor(MenuItem item, Lettering type) => item.note != null
      ? 3.4 + 0.1 * quirk(index, 2.9)
      : max(2.5, type.widthOf(item.word, _word, Voice.carved) + 1.05) +
            0.16 * quirk(index, 2.9);

  /// Draws face number [face] in the stone's own units, half of [width] to
  /// either side of the middle.
  void draw(
    DrawList2D list,
    int face,
    Lettering type,
    Tones tones,
    Rgba stone,
  ) {
    final item = faces[face];
    if (item == null) return;
    // Worn smooth again by the time the stone is back in the cairn.
    final depth = _depths[face] * smoothstep(0.12, 0.5, out.value);
    if (depth < 0.004) return;
    final lit = saturate(focus.value) * _facing(face);
    // After dark the letters are rubbed with chalk, or they could not be read,
    // and so are the ones on a stone's dark underside.
    final isUnder =
        item.picture == Picture.shaded || item.picture == Picture.sunken;
    final chalked = isUnder ? 1.0 : saturate(tones.night * 1.6);
    final deep = mixInk(tones.pageInk, const Rgba(0.09, 0.04, 0.1), 0.6);
    final cut = mixInk(
      mixInk(deep, tones.paper, chalked),
      Palette.sunCream,
      lit,
    );
    final lip = mixInk(
      mixInk(stone, Palette.sunCream, 0.8),
      deep,
      max(chalked, lit),
    );
    final carving = _Carving(list, type, tones, cut, lip, deep, depth, lit);

    switch (item.picture) {
      case Picture.none:
        carving.word(item.word, 0.05 * quirk(index, 4.1), _word, 0.5);
        return;
      case Picture.groove:
        _drawGroove(carving, item);
        return;
      case Picture.sunny:
        carving.sunnySide(width.value);
      case Picture.shaded:
        carving.underside(width.value);
      case Picture.ringing:
        carving.ringing(width.value, _facing(face));
      case Picture.sunken:
        carving.sunken(width.value);
      case Picture.balance:
        carving.balance(-width.value / 2 + 0.78, level.value);
      case Picture.one:
        carving.pile(-width.value / 2 + 0.78, 1);
      case Picture.two:
        carving.pile(-width.value / 2 + 0.78, 2);
      case Picture.three:
        carving.pile(-width.value / 2 + 0.78, 3, sun: true);
    }
    // A long word is cut smaller, to stay on the stone.
    const start = -0.16;
    final room = width.value / 2 - 0.17 - start;
    final fit = room / type.widthOf(item.word, 1, Voice.carved);
    carving.word(item.word, start, min(_word, fit), 0);
  }

  void _drawGroove(_Carving carving, MenuItem item) {
    final count = item.notches.length, list = carving.list;
    carving.groove(_reach);
    // Ruled like the rod is, long marks at the stops and short ones between.
    final steps = (count - 1) * 6;
    for (var i = 0; i <= steps; i++) {
      final isStop = i % 6 == 0;
      final x = notchX(i / 6, count);
      final top = isStop ? -0.09 : (i % 3 == 0 ? -0.04 : -0.01);
      for (final (by, color) in [(0.018, carving.lip), (0.0, carving.cut)]) {
        list.drawLine(
          Vector2(x + by, top),
          Vector2(x + by + 0.01 * quirk(i, 2.2), 0.06),
          color.withAlpha(color.a * carving.depth),
          width: isStop ? 0.035 : 0.02,
          cap: StrokeCap2D.round,
        );
      }
    }
    for (final (i, notch) in item.notches.indexed) {
      final near = 1 - saturate((peg.value - i).abs());
      final x = notchX(i.toDouble(), count);
      carving.word(notch, x, 0.3 + 0.07 * near, 0.5, y: -0.24);
    }
  }

  /// Pencils its note beside it, with a line to lead the eye across. Drawn in
  /// pixels from the middle of the view.
  void drawNote(DrawList2D list, Lettering type, Tones tones, double size) {
    final shown = saturate(_noted.value);
    if (shown < 0.01 || _note.isEmpty) return;
    final own = saturate(focus.value);
    final wide = type.widthOf(_note, size, Voice.quiet);
    final right = end.x - size * 1.35;
    final base = end.y - size * 0.12 + 1.5 * quirk(index, 3.9);
    final color = mixInk(
      tones.ink,
      tones.night > 0.4 ? tones.seen(Palette.sunCream) : tones.red,
      own,
    );
    type.writeOn(
      list,
      _note,
      right - wide,
      base,
      size,
      color,
      shown,
      isTraced: !tones.isPrint,
    );
    penStroke(
      list,
      Vector2(right - wide * 1.02, base + size * 0.32),
      Vector2(right + size * 0.2, base + size * 0.3),
      size * 0.07,
      color,
      drawn: saturate(shown * 1.6 - 0.3),
      seed: index + 2,
    );
    penStroke(
      list,
      Vector2(right + size * 0.2, base + size * 0.3),
      Vector2(end.x - size * 0.25, end.y + size * 0.42),
      size * 0.07,
      color,
      drawn: saturate(shown * 2 - 1),
      seed: index + 5,
    );
    list.drawCircle(
      Vector2(end.x - size * 0.22, end.y + size * 0.42),
      size * 0.11 * saturate(shown * 4 - 3),
      color,
    );
  }
}

/// The chisel, for one face of one stone. Everything is cut with a dark wall
/// and a lower lip that catches the light.
class _Carving {
  _Carving(
    this.list,
    this.type,
    this.tones,
    this.cut,
    this.lip,
    this.deep,
    this.depth,
    this.lit,
  );

  final DrawList2D list;
  final Lettering type;
  final Tones tones;
  final Rgba cut, lip, deep;

  /// How far the work has come (0 to 1), and how much it is the chosen one.
  final double depth, lit;

  Rgba _at(Rgba color, [double alpha = 1]) =>
      color.withAlpha(color.a * depth * alpha);

  void word(String text, double x, double size, double align, {double y = 0}) {
    final base = y + size * 0.33;
    void write(double dx, double dy, Rgba color) => type.write(
      list,
      text,
      x + dx * size,
      base + dy * size,
      size,
      color,
      align: align,
    );

    write(0.03, 0.055, _at(lip, 0.9));
    // Filled with sun, a word keeps the dark of its cut all the way round.
    if (lit > 0.01) {
      write(-0.03, -0.03, _at(deep, 0.75 * lit));
      write(0.025, -0.03, _at(deep, 0.75 * lit));
      write(-0.03, 0.03, _at(deep, 0.75 * lit));
    }
    write(0, 0, _at(cut));
  }

  void groove(double reach) {
    for (final (dy, wide, color) in [
      (0.03, 0.15, _at(mixInk(lip, Palette.sunCream, 0.3))),
      (0.0, 0.15, _at(deep)),
      (0.025, 0.08, _at(mixInk(deep, tones.red, 0.55))),
    ]) {
      list.drawLine(
        Vector2(-reach, MenuStone.grooveY + dy),
        Vector2(reach, MenuStone.grooveY + dy),
        color,
        width: wide,
        cap: StrokeCap2D.round,
      );
    }
  }

  static const List<(double, double, double)> _pebbles = [
    // Each one's width, height and how far off center it sits.
    (0.92, 0.25, 0.0), (0.64, 0.2, -0.05), (0.4, 0.16, 0.04),
  ];
  static final List<CanvasPath> _dashes = [
    for (final (i, (width, height, _)) in _pebbles.indexed)
      CanvasPath()
        ..addDashed(pebble(width * 0.94, height * 0.88, i + 2), [0.09, 0.07]),
  ];

  /// Stones standing on one another, [count] of them, with the places of the
  /// missing ones dashed in when there is [ghosts].
  void pile(double x, double count, {bool sun = false, bool ghosts = false}) {
    if (sun) _sun(x + 0.02, -0.1);
    // Centered on the face by how tall the whole pile is.
    final whole = ghosts ? 3 : count.ceil();
    var foot = _pebbles.take(whole).fold(0.0, (y, p) => y + p.$2) / 2;
    final colors = [Palette.slate, Palette.apricot, Palette.skyPink];
    for (final (i, (width, height, off)) in _pebbles.indexed) {
      final there = saturate(count - i);
      final middle = Vector2(x + off, foot - height / 2);
      foot -= height * 0.93;
      if (ghosts && there < 1) {
        list
          ..save()
          ..translate(middle.x, middle.y)
          ..drawCanvasPath(
            _dashes[i],
            _at(cut, 0.8 * (1 - there)),
            strokeWidth: 0.026,
            cap: StrokeCap2D.round,
          )
          ..restore();
      }
      if (there < 0.02) continue;
      final unit = CornerStones._unit[i];
      list
        ..save()
        ..translate(middle.x, middle.y - 0.25 * (1 - there))
        ..scale(width * there, height * there)
        ..drawCanvasPath(unit, _at(deep), smoothEdges: true)
        ..scale(1 - 0.055 / width, 1 - 0.055 / height)
        ..translate(tones.slip * 0.03, tones.slip * 0.05)
        ..drawCanvasPath(
          unit,
          _at(mixInk(colors[i], deep, 0.18)),
          smoothEdges: true,
        )
        ..translate(-0.03, -0.12)
        ..scale(0.86, 0.66)
        ..drawCanvasPath(
          unit,
          _at(mixInk(colors[i], Palette.sunCream, 0.3)),
          smoothEdges: true,
        )
        ..restore();
    }
  }

  void _sun(double x, double y) {
    list.drawCircle(Vector2(x, y), 0.24, _at(Palette.sunCream));
    for (var i = 0; i < 9; i++) {
      final angle = pi * (1 + (i + 0.5) / 9);
      final out = Vector2(cos(angle), sin(angle) * 0.9);
      list.drawLine(
        Vector2(x, y) + out * 0.29,
        Vector2(x, y) + out * (0.36 + 0.03 * quirk(i, 2.6)),
        _at(Palette.sunCream),
        width: 0.03,
        cap: StrokeCap2D.round,
      );
    }
  }

  /// A pile that finds its own height, with a plumb line to judge it by.
  void balance(double x, double level) {
    pile(x, level, ghosts: true);
    final hook = Vector2(x + 0.62, -0.32);
    list
      ..drawLine(hook, hook + Vector2(0, 0.4), _at(cut), width: 0.024)
      ..drawLine(
        hook - Vector2(0.09, 0),
        hook + Vector2(0.05, 0),
        _at(cut),
        width: 0.04,
        cap: StrokeCap2D.round,
      )
      ..drawPolygon([
        hook + Vector2(-0.055, 0.4),
        hook + Vector2(0.055, 0.4),
        hook + Vector2(0, 0.58),
      ], _at(cut));
  }

  void _wash(double width, Rgba color) => list.drawRRect(
    RRect2D.fromRectAndRadius(
      Rect2D.fromLTRB(-width / 2 + 0.07, -0.33, width / 2 - 0.07, 0.33),
      0.09,
    ),
    color,
  );

  static const List<double> _reaches = [0.17, 0.34, 0.52, 0.7];
  static double _tallness(double reach) => min(0.3, reach * 0.8);
  static final List<CanvasPath> _touchRings = [
    for (final (i, reach) in _reaches.indexed)
      ringPath(reach, _tallness(reach), 0.05 - 0.007 * i),
  ];

  /// The top of a stone, warm from the sun, with rings going out from where a
  /// finger has touched it.
  void sunnySide(double width) {
    _wash(width, _at(Palette.apricot, 0.6));
    final x = -width / 2 + 0.78;
    list
      ..save()
      ..translate(x, 0);
    for (final (i, reach) in _reaches.indexed) {
      final color = _at(cut, 1 - 0.2 * i);
      if (tones.isPrint) {
        list.drawCanvasPath(_touchRings[i], color, smoothEdges: true);
        continue;
      }
      final tall = _tallness(reach);
      list.drawOval(
        Rect2D.fromLTRB(-reach, -tall, reach, tall),
        color,
        strokeWidth: 0.05 - 0.007 * i,
      );
    }
    list.restore();
    list
      ..drawCircle(Vector2(x, 0), 0.085, _at(deep))
      ..drawCircle(Vector2(x, -0.012), 0.06, _at(Palette.skyPink));
  }

  /// The underside of a stone, dark and rough, where nothing has ever moved.
  void underside(double width) {
    _wash(width, _at(mixInk(Palette.slate, deep, 0.45), 0.92));
    final x = -width / 2 + 0.78;
    for (var i = 0; i < 13; i++) {
      final at = x - 0.56 + i * 0.09, tall = 0.17 + 0.07 * quirk(i, 2.8);
      final y = 0.05 * quirk(i, 4.4);
      list.drawLine(
        Vector2(at + 0.07, y - tall),
        Vector2(at - 0.07, y + tall),
        _at(tones.paper, 0.5 + 0.2 * quirk(i, 1.6)),
        width: 0.03,
        cap: StrokeCap2D.round,
      );
    }
  }

  // One stone stood on another, the two of them [foot] down the face.
  void _pair(double x, double foot, {required Rgba high, required Rgba low}) {
    for (final (i, (width, height, y, color)) in [
      (0.5, 0.17, foot - 0.08, low),
      (0.27, 0.36, foot - 0.31, high),
    ].indexed) {
      final unit = CornerStones._unit[i + 1];
      list
        ..save()
        ..translate(x, y)
        ..rotate(i == 0 ? 0.03 : 0.07)
        ..scale(width, height)
        ..drawCanvasPath(unit, _at(deep), smoothEdges: true)
        ..scale(1 - 0.05 / width, 1 - 0.05 / height)
        ..translate(tones.slip * 0.03, tones.slip * 0.04)
        ..drawCanvasPath(unit, _at(color), smoothEdges: true)
        ..restore();
    }
  }

  // Each one's distance out, and the pair of arcs it is at a distance of one.
  static final List<(double, CanvasPath)> _echoes = [
    for (final (reach, half) in const [(0.26, 0.62), (0.39, 0.56), (0.52, 0.5)])
      (
        reach,
        CanvasPath()
          ..addArc(const Rect2D.fromLTRB(-1, -1, 1, 1), -half, half * 2)
          ..addArc(const Rect2D.fromLTRB(-1, -1, 1, 1), pi - half, half * 2),
      ),
  ];

  /// A stone that has been struck, over the day's pale water. It rings wider as
  /// the face is [turned] to the front.
  void ringing(double width, double turned) {
    _wash(width, _at(mixInk(Palette.moonlight, Palette.slate, 0.4), 0.75));
    final x = -width / 2 + 0.78;
    for (final (i, (reach, arcs)) in _echoes.indexed) {
      final t = Ease.outCubic(saturate(turned * 2.2 - 0.45 * i - 0.3));
      if (t <= 0) continue;
      final r = reach * (0.55 + 0.45 * t);
      list
        ..save()
        ..translate(x, -0.08)
        ..scale(r);
      final wide = 0.05 - 0.008 * i, alpha = t * (1 - 0.22 * i);
      for (final (width, color) in [
        // Like a word, it keeps the dark of its cut when it is filled with sun.
        if (lit > 0.01) (wide + 0.035, _at(deep, 0.75 * lit * alpha)),
        (wide, _at(cut, alpha)),
      ]) {
        list.drawCanvasPath(
          arcs,
          color,
          strokeWidth: width / r,
          cap: StrokeCap2D.round,
        );
      }
      list.restore();
    }
    _pair(x, 0.28, high: Palette.apricot, low: Palette.slate);
  }

  /// The same two stones at the bottom of still water, where nothing rings.
  void sunken(double width) {
    _wash(width, _at(mixInk(Palette.slate, deep, 0.62), 0.94));
    final x = -width / 2 + 0.78;
    _pair(
      x,
      0.31,
      high: mixInk(Palette.slate, Palette.moonlight, 0.35),
      low: mixInk(Palette.slate, deep, 0.25),
    );
    // The water lies flat over them.
    for (final (from, to, y) in const [
      (-0.58, 0.3, -0.27), (0.4, 0.58, -0.27), //
      (-0.5, -0.28, -0.17), (0.24, 0.5, -0.17),
    ]) {
      list.drawLine(
        Vector2(x + from, y),
        Vector2(x + to, y),
        _at(tones.paper, y < -0.2 ? 0.8 : 0.45),
        width: 0.03,
        cap: StrokeCap2D.round,
      );
    }
  }
}
