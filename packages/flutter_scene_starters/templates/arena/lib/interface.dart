import 'dart:math' as math;

import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter/widgets.dart' show EdgeInsets, VoidCallback;
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:scene_text/scene_text.dart';
import 'package:vector_math/vector_math.dart';

import 'game.dart';
import 'lettering.dart';
import 'runes.dart';
import 'shell.dart';
import 'world.dart';

/// The colors of the keeper's book, each named for what it is. The flat set is
/// the one the woodcut look prints with.
class Inks {
  const Inks({
    required this.lampblack,
    required this.soot,
    required this.ironGall,
    required this.umber,
    required this.vellum,
    required this.vermilion,
    required this.garnet,
    required this.gold,
    required this.amber,
    required this.shadeBlue,
    required this.verdigris,
  });

  static const lit = Inks(
    lampblack: Rgba(0.036, 0.042, 0.082),
    soot: Rgba(0.082, 0.082, 0.128),
    ironGall: Rgba(0.17, 0.102, 0.07),
    umber: Rgba(0.43, 0.3, 0.188),
    vellum: Rgba(0.922, 0.847, 0.682),
    vermilion: Rgba(0.788, 0.227, 0.126),
    garnet: Rgba(0.4, 0.05, 0.085),
    gold: Rgba(0.867, 0.651, 0.251),
    amber: Rgba(1, 0.624, 0.259),
    shadeBlue: Rgba(0.56, 0.851, 0.949),
    verdigris: Rgba(0.306, 0.541, 0.47),
  );

  static const flat = Inks(
    lampblack: Rgba(0.035, 0.05, 0.11),
    soot: Rgba(0.08, 0.1, 0.19),
    ironGall: Rgba(0.15, 0.086, 0.06),
    umber: Rgba(0.48, 0.32, 0.19),
    vellum: Rgba(0.89, 0.737, 0.525),
    vermilion: Rgba(0.84, 0.3, 0.13),
    garnet: Rgba(0.5, 0.09, 0.1),
    gold: Rgba(0.93, 0.68, 0.28),
    amber: Rgba(1, 0.6, 0.24),
    shadeBlue: Rgba(0.42, 0.82, 1),
    verdigris: Rgba(0.28, 0.5, 0.46),
  );

  /// The set [t] of the way from [a] to [b].
  factory Inks.between(Inks a, Inks b, double t) => Inks(
    lampblack: blend(a.lampblack, b.lampblack, t),
    soot: blend(a.soot, b.soot, t),
    ironGall: blend(a.ironGall, b.ironGall, t),
    umber: blend(a.umber, b.umber, t),
    vellum: blend(a.vellum, b.vellum, t),
    vermilion: blend(a.vermilion, b.vermilion, t),
    garnet: blend(a.garnet, b.garnet, t),
    gold: blend(a.gold, b.gold, t),
    amber: blend(a.amber, b.amber, t),
    shadeBlue: blend(a.shadeBlue, b.shadeBlue, t),
    verdigris: blend(a.verdigris, b.verdigris, t),
  );

  final Rgba lampblack;
  final Rgba soot;
  final Rgba ironGall;
  final Rgba umber;
  final Rgba vellum;
  final Rgba vermilion;
  final Rgba garnet;
  final Rgba gold;
  final Rgba amber;
  final Rgba shadeBlue;
  final Rgba verdigris;
}

Rgba blend(Rgba a, Rgba b, double t) {
  final k = saturate(t);
  return Rgba(
    a.r + (b.r - a.r) * k,
    a.g + (b.g - a.g) * k,
    a.b + (b.b - a.b) * k,
    a.a + (b.a - a.a) * k,
  );
}

/// The piece of a move between [from] and [to] of the whole, eased at both
/// ends. Every staggered entrance here is cut from one spring this way, so a
/// move that is turned around halfway goes back through the same places.
double span(double whole, double from, double to) =>
    smoothstep(from, to, whole);

/// [n] as the book counts, in words while there are words for it.
String ordinal(int n) {
  const words = [
    'first', 'second', 'third', 'fourth', 'fifth', 'sixth', 'seventh', //
    'eighth', 'ninth', 'tenth', 'eleventh', 'twelfth',
  ];
  if (n <= words.length) return words[math.max(1, n) - 1];
  final last = n % 100 ~/ 10 == 1 ? 0 : n % 10;
  return '$n${switch (last) {
    1 => 'st',
    2 => 'nd',
    3 => 'rd',
    _ => 'th',
  }}';
}

/// [n] in the numerals of the time.
String roman(int n) {
  const steps = [
    (100, 'C'), (90, 'XC'), (50, 'L'), (40, 'XL'), (10, 'X'), (9, 'IX'), //
    (5, 'V'), (4, 'IV'), (1, 'I'),
  ];
  final said = StringBuffer();
  for (final (worth, letters) in steps) {
    while (n >= worth) {
      said.write(letters);
      n -= worth;
    }
  }
  return '$said';
}

/// A fixed random number from 0 to 1 for item [i].
double scatter(int i, [int salt = 0]) {
  final wave = math.sin(i * 12.9898 + salt * 78.233) * 4375.85;
  return wave - wave.floorToDouble();
}

/// Lines that can be drawn on, each growing from its start at once.
class Trace {
  Trace(this.whole);

  final CanvasPath whole;

  // Two moments of one drawing can be on screen together, so each has a path.
  final List<CanvasPath> _parts = [CanvasPath(), CanvasPath()];
  int _next = 0;

  /// The first [share] of every line, from 0 to 1.
  CanvasPath part(double share) {
    if (share >= 1) return whole;
    final path = _parts[_next = (_next + 1) % _parts.length]..reset();
    var from = 0.0;
    for (var i = 0; i < whole.contourCount; i++) {
      final long = whole.contourLength(i);
      path.addTrimmed(whole, from, from + long * share);
      from += long;
    }
    return path;
  }
}

extension on CanvasPath {
  /// A curl from ([x], [y]) on its rim, winding in through [turns] about a
  /// center [radius] away at [angle].
  void curl(double x, double y, double radius, double angle, double turns) {
    final cx = x + math.cos(angle) * radius;
    final cy = y + math.sin(angle) * radius;
    moveTo(x, y);
    const steps = 26;
    for (var i = 1; i <= steps; i++) {
      final t = i / steps;
      final at = angle + math.pi + t * turns * math.pi * 2;
      final r = radius * (1 - 0.86 * t);
      lineTo(cx + math.cos(at) * r, cy + math.sin(at) * r);
    }
  }
}

/// Plain shapes drawn as filled paths rather than as the engine's own shapes,
/// so a whole drawing of flat ink goes to the GPU in one draw.
extension on DrawList2D {
  void inkOval(Rect2D box, Rgba ink, {double? strokeWidth}) =>
      drawCanvasPath(CanvasPath()..addOval(box), ink, strokeWidth: strokeWidth);

  void inkCircle(Vector2 at, double radius, Rgba ink, {double? strokeWidth}) =>
      drawCanvasPath(
        CanvasPath()..addCircle(at.x, at.y, radius),
        ink,
        strokeWidth: strokeWidth,
      );

  void inkRect(Rect2D box, Rgba ink) => drawCanvasPath(
    CanvasPath()
      ..moveTo(box.left, box.top)
      ..lineTo(box.right, box.top)
      ..lineTo(box.right, box.bottom)
      ..lineTo(box.left, box.bottom)
      ..close(),
    ink,
  );

  void inkLine(
    Vector2 from,
    Vector2 to,
    Rgba ink, {
    required double width,
    StrokeCap2D cap = StrokeCap2D.butt,
  }) => drawCanvasPath(
    CanvasPath()
      ..moveTo(from.x, from.y)
      ..lineTo(to.x, to.y),
    ink,
    strokeWidth: width,
    cap: cap,
  );
}

/// A hand the book is written in, the cut capitals or the running one.
class Face {
  const Face.cut([this.weight = 1]) : isCut = true;
  const Face.running() : isCut = false, weight = 1;

  final bool isCut;

  /// How heavy the nib of the cut hand is.
  final double weight;
}

/// Sets lines in either hand, a letter at a time so each can be moved and
/// inked on its own.
class Compositor {
  final FontCollection _fonts = FontCollection();
  final Map<Object, TextLayout> _layouts = {};

  /// Whether words that hold still are kept as pixels, since cutting letters
  /// from their curves again is dear on a weak GPU.
  bool keeps = false;

  Future<void> load() async {
    final data = await rootBundle.load('assets/fonts/Junicode-Italic.ttf');
    _fonts.add(
      data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
      family: 'Junicode',
    );
  }

  /// How wide [text] stands.
  double wide(String text, Face face, double size) =>
      face.isCut ? Hand.width(text, size) : _set(text, size).width;

  TextLayout _set(String text, double size) {
    // A resized window leaves old sizes behind.
    if (_layouts.length > 600) _layouts.clear();
    return _layouts[(text, size)] ??= TextLayout(_fonts, [
      StyledText(
        text,
        TextRunStyle(family: 'Junicode', italic: true, size: size),
      ),
    ]);
  }

  /// Writes [text] with its baseline on [y], [align] of its width left of [x].
  ///
  /// [shown] writes it on from the left, each letter landing a little heavy
  /// and settling. [ink] colors a letter from where it stands.
  void write(
    DrawList2D list,
    String text,
    double x,
    double y,
    Face face,
    double size,
    Rgba Function(double x, double y) ink, {
    double shown = 1,
    double align = 0.5,
    bool still = true,
  }) {
    if (shown <= 0.001 || text.isEmpty) return;
    final kept = keeps && still && shown >= 0.999;
    if (kept) list.saveLayer();
    face.isCut
        ? _cut(list, text, x, y, face, size, ink, shown, align)
        : _write(list, text, x, y, size, ink, shown, align);
    if (kept) list.restore();
  }

  // Each letter is cut stroke by stroke as the line reaches it.
  void _cut(
    DrawList2D list,
    String text,
    double x,
    double y,
    Face face,
    double size,
    Rgba Function(double x, double y) ink,
    double shown,
    double align,
  ) {
    final (letters, wide) = Hand.set(text);
    final k = size * Hand.rise;
    for (final (letter, along) in letters) {
      final cut = span(shown * 1.5 - along / math.max(1, wide), 0, 0.5);
      if (cut <= 0.004) continue;
      final at = x + (along - wide * align) * k;
      list
        ..save()
        ..translate(at, y)
        ..scale(k)
        ..drawCanvasPath(letter.part(cut, weight: face.weight), ink(at, y))
        ..restore();
    }
  }

  void _write(
    DrawList2D list,
    String text,
    double x,
    double y,
    double size,
    Rgba Function(double x, double y) ink,
    double shown,
    double align,
  ) {
    final layout = _set(text, size);
    final baseline = layout.lines.first.baseline;
    final left = x - layout.width * align;
    if (shown >= 1 && layout.width < size * 2) {
      list.drawText(layout, x: left, y: y - baseline, color: ink(x, y));
      return;
    }
    for (final run in layout.runs) {
      for (var i = 0; i < run.length; i++) {
        final from = run.clusters[i];
        final to = i + 1 < run.length ? run.clusters[i + 1] : text.length;
        final cut = text.substring(from, math.max(from, to));
        if (cut.trim().isEmpty) continue;
        final across = run.positions[i * 2] / math.max(1, layout.width);
        // A soft front half the line wide travels along it.
        final wet = span(shown * 1.5 - across, 0, 0.5);
        if (wet <= 0.004) continue;
        final letter = _set(cut, size);
        final at = left + run.positions[i * 2];
        final color = ink(at, y);
        final tone = color.withAlpha(color.a * wet);
        if (wet >= 0.999) {
          list.drawText(letter, x: at, y: y - baseline, color: tone);
          continue;
        }
        final swell = 1 + 0.16 * math.sin(math.pi * wet);
        list
          ..save()
          ..translate(at, y + size * 0.12 * (1 - wet))
          ..scale(swell)
          ..drawText(letter, y: -baseline, color: tone)
          ..restore();
      }
    }
  }
}

/// A number cut by hand. A digit that changes has its strokes drawn back and
/// the new ones cut in their place.
class Tally {
  final List<_Digit> _digits = [];

  void aim(int value) {
    final text = '$value';
    while (_digits.length < text.length) {
      _digits.insert(0, _Digit());
    }
    // Digits line up from the right, and those left over are cleared.
    final spare = _digits.length - text.length;
    for (final (i, digit) in _digits.indexed) {
      digit.next = i < spare ? '' : text[i - spare];
    }
  }

  /// Whether nothing about it is moving.
  bool get isStill => _digits.every((digit) => digit.isStill);

  /// Moves on by [dt]. With [rests] it ends its last hairbreadth of travel.
  void update(double dt, {bool rests = false}) {
    for (final digit in _digits) {
      digit.update(dt);
      if (rests && digit.wide.isSettled(epsilon: 5e-4)) {
        digit.wide.snap(digit.wide.target);
      }
    }
    while (_digits.length > 1 && _digits.first.isGone) {
      _digits.removeAt(0);
    }
  }

  /// Draws the number centered on x 0 with its feet on y 0, [size] being the
  /// type's. [shown] cuts all of it at once.
  void draw(DrawList2D list, double size, Rgba ink, {double shown = 1}) {
    var total = 0.0;
    for (final digit in _digits) {
      digit.wide.target = digit.next.isEmpty
          ? 0
          : Hand.width(digit.next, 1) + 0.09;
      total += digit.wide.value * size;
    }
    var x = -total / 2;
    for (final digit in _digits) {
      for (final (text, cut) in [
        (digit.old, digit.fading),
        (digit.shown, digit.cut),
      ]) {
        if (text.isEmpty || cut * shown <= 0) continue;
        list
          ..save()
          ..translate(x, 0);
        inscribe(list, text, size, ink, math.min(cut, shown), weight: 1.1);
        list.restore();
      }
      x += digit.wide.value * size;
    }
  }
}

class _Digit {
  String shown = '';
  String old = '';
  String next = '';
  double _cut = 1;

  /// How much room it takes, as a share of the type size.
  final Spring wide = Spring.withResponse(response: 0.3, dampingRatio: 0.9);

  double get cut => Ease.inOutQuad(_cut);
  double get fading => 1 - Ease.inOutQuad(saturate(_cut * 1.6));
  bool get isStill => _cut >= 1 && shown == next && wide.value == wide.target;
  bool get isGone => next.isEmpty && _cut >= 1 && wide.value < 0.01;

  void update(double dt) {
    wide.update(dt);
    _cut = saturate(_cut + dt / 0.26);
    // One change is always finished before the next begins.
    if (_cut < 1 || shown == next) return;
    old = shown;
    shown = next;
    _cut = 0;
  }
}

/// Cuts [text] with its left foot at the origin, every letter at once.
void inscribe(
  DrawList2D list,
  String text,
  double size,
  Rgba ink,
  double cut, {
  double weight = 1,
}) {
  if (cut <= 0.004) return;
  list
    ..save()
    ..scale(size * Hand.rise);
  for (final (letter, along) in Hand.set(text).$1) {
    list
      ..save()
      ..translate(along, 0)
      ..drawCanvasPath(letter.part(cut, weight: weight), ink)
      ..restore();
  }
  list.restore();
}

/// Something on the interface that can be chosen.
class Control {
  Control(
    this.says,
    this.place,
    this.press, {
    this.adjust,
    this.spots = const [],
  });

  /// What a screen reader calls it.
  final String Function() says;
  final Rect2D Function() place;
  final VoidCallback press;

  /// Steps its value down or up, for a control that holds one.
  final void Function(int by)? adjust;

  /// Parts of it that do their own thing when touched.
  final List<(Rect2D Function(), VoidCallback)> spots;

  final Spring focus = Spring.withResponse(response: 0.4, dampingRatio: 0.75);
  final Spring push = Spring.withResponse(response: 0.28, dampingRatio: 0.45);
}

/// The sheet laid over the clearing, if any.
enum Sheet { none, pause, settings }

/// What the interface can ask of the game.
class Deeds {
  const Deeds({required this.begin, required this.restart, required this.show});

  final VoidCallback begin;
  final VoidCallback restart;
  final void Function(Sheet sheet) show;
}

/// The whole interface, drawn as one printed book that only the lantern lights.
/// Every part is a function of a few springs, so nothing here ever cuts.
class Interface {
  Interface(this.game, this.world, this.settings, this.deeds) {
    world
      ..drawOnFloor = _drawFloor
      ..drawOnSign = _drawTitle
      ..drawOnGlass = _drawGlass;
  }

  final Game game;
  final World world;
  final Settings settings;
  final Deeds deeds;
  final Compositor type = Compositor();

  /// The parts of the view the device covers.
  EdgeInsets insets = EdgeInsets.zero;

  /// The sheet that is open or opening.
  Sheet sheet = Sheet.none;

  /// Whether the last input was a finger, which has no focus to show.
  bool touch = false;

  Control? focused;
  Control? _pressed;

  // How present each part is, which is all that decides what it looks like.
  final Spring _title = Spring.withResponse(response: 1.2);
  final Spring _play = Spring.withResponse(response: 0.9, dampingRatio: 0.62);
  final Spring _iris = Spring.withResponse(response: 0.8, dampingRatio: 0.86);
  final Spring _page = Spring.withResponse(response: 1, dampingRatio: 0.78);
  final Spring _over = Spring.withResponse(response: 1.9);
  final Spring _lift = Spring.withResponse(response: 1.3, dampingRatio: 0.8);
  final Spring _print = Spring.withResponse(response: 0.5);

  // Where the light leans, and how much of it does.
  final Spring2 _lean = Spring2.withResponse(
    response: 0.42,
    dampingRatio: 0.72,
  );
  final Spring _leaning = Spring.withResponse(response: 0.4);

  // The bracket the lives hang from, which swings with the lantern.
  final Spring _hang = Spring.withResponse(response: 1.3, dampingRatio: 0.14);
  final List<Spring> _flames = [
    for (var i = 0; i < Game.maxFlames; i++)
      Spring.withResponse(response: 0.34, dampingRatio: 0.42),
  ];
  final List<double> _smoke = List.filled(Game.maxFlames, 9);

  final Tally _tally = Tally();
  final Tally _epitaph = Tally();
  final Spring _carved = Spring.withResponse(response: 0.34);
  Vector2 _site = Vector2(0, -3.5);

  // The floor tally's place on the glass, kept for when it lifts off.
  List<double> _floorPose = const [60, 0, 0, 45, 0, 0];

  final List<double> _eyes = List.filled(24, 0);

  // The brooch under the thumb, or the ghost of one while it teaches.
  final Spring _brooch = Spring.withResponse(
    response: 0.38,
    dampingRatio: 0.55,
  );
  final Spring2 _needle = Spring2.withResponse(
    response: 0.16,
    dampingRatio: 0.6,
  );
  final Vector2 _broochAt = Vector2.zero();
  final Spring _lesson = Spring.withResponse(response: 0.5);
  double _lessonClock = 0;
  bool _taught = false;

  // Ink that lands where something was pressed.
  final Vector2 _blotAt = Vector2.zero();
  double _blotAge = 9;
  int _blotSeed = 0;

  // The settings page's own springs.
  final Spring _judge = Spring.withResponse(response: 0.4, dampingRatio: 0.5);
  final List<Spring> _candles = [
    for (var i = 0; i < 3; i++)
      Spring.withResponse(response: 0.36 + 0.05 * i, dampingRatio: 0.45),
  ];
  final Spring _marker = Spring.withResponse(response: 0.5, dampingRatio: 0.6);
  final Spring _taut = Spring.withResponse(response: 0.42, dampingRatio: 0.38);
  double _strummed = 9;
  final Spring _seal = Spring.withResponse(response: 0.36, dampingRatio: 0.42);
  final Map<String, Spring> _captions = {};

  Inks _inks = Inks.lit;
  double _clock = 0;
  double _sinceBegin = 9;
  double _titleAge = 0;
  double _hangWas = 0;
  int _chapter = 1;
  int _final = 0;
  int _watches = 1;

  // What is written about a run holds until its words are out of sight.
  int _told = 0;
  int _toldWatches = 1;
  int _saidWatch = 1;
  final Spring _saying = Spring.withResponse(response: 0.3);
  bool _best = false;
  final List<bool> _shed = List.filled(_word.length, true);

  static const String _word = 'Lantern';

  Future<void> load() => type.load();

  // --- Layout, in logical pixels from the middle of the view ---

  double get _w => world.view.width;
  double get _h => world.view.height;

  /// The size everything is drawn at, 1 on a 1280 by 720 view.
  double get _u => math.min(_h / 720, _w / (_tall ? 470 : 560)).clamp(0.7, 1.3);

  bool get _tall => _h > _w;
  double get _top => -_h / 2 + insets.top;
  double get _bottom => _h / 2 - insets.bottom;

  static Rect2D _box(double x, double y, double w, double h) =>
      Rect2D.fromLTRB(x - w / 2, y - h / 2, x + w / 2, y + h / 2);

  Vector2 get _lamp => world.onGlass(world.lanternAt) ?? Vector2.zero();

  double get _titleGap => (_tall ? 106 : 122) * _u;
  double get _overFoot => math.min(_bottom - 64 * _u, (_tall ? 316 : 212) * _u);
  double _lineY(int i) => (74 + i * 70) * _u;

  // The settings page, half its width and its height in its own units.
  double get _pageHalf => math.min(620, (_w - 24) / _u) / 2;
  double get _pageTall => _tall ? 700 : 560;
  double get _pageY => (_top + _bottom) / 2 - 16 * _u;
  double get _pageH => _pageTall * _u;
  double _rowY(int i) =>
      _pageY +
      (_tall
              ? const [-162.0, 22.0, 156.0, 250.0]
              : const [-120.0, -14.0, 76.0, 170.0])[i] *
          _u;
  Rect2D _row(int i) => _box(
    0,
    _rowY(i),
    (_pageHalf * 2 - 24) * _u,
    (_tall
            ? const [178.0, 164.0, 92.0, 88.0]
            : const [116.0, 88.0, 86.0, 90.0])[i] *
        _u,
  );
  // The devices stand in a column on the right. On a tall page the wide ones
  // go under the words.
  double get _deviceX => _tall ? 0 : (_pageHalf - 34 - 128) * _u;
  double _down(int i) => _tall && i < 2 ? 34 : 0;
  double _deviceY(int i) => _rowY(i) + _down(i) * _u;
  double get _judgeX => _deviceX - 96 * _u;
  double _candleX(int i) => _deviceX + (i * 64 - 32) * _u;
  double _tickX(int i) => _deviceX + (i - 1) * 84 * _u;
  double get _ribbonX => 0;

  // --- Controls ---

  late final Control _light = Control(
    () => 'Light the lantern',
    () => _box(-_titleGap, _bottom - 116 * _u, 150 * _u, 150 * _u),
    deeds.begin,
  );
  late final Control _titleBook = Control(
    () => 'Open the book of settings',
    () => _box(_titleGap, _bottom - 116 * _u, 130 * _u, 150 * _u),
    () => deeds.show(Sheet.settings),
  );
  late final Control _shutter = Control(
    () => 'Close the shutter and pause',
    () =>
        _box(_w / 2 - insets.right - 42 * _u, _top + 46 * _u, 64 * _u, 72 * _u),
    () => deeds.show(Sheet.pause),
  );
  late final Control _resume = _line(
    0,
    'Open the shutter',
    () => deeds.show(Sheet.none),
  );
  late final Control _again = _line(1, 'Begin the night again', deeds.restart);
  late final Control _pauseBook = _line(
    2,
    'Turn to the book',
    () => deeds.show(Sheet.settings),
  );
  late final Control _blow = Control(
    () => 'Blow on the ember to begin again',
    () => _box(0, _overFoot, 300 * _u, 64 * _u),
    deeds.begin,
  );
  late final Control _overBook = Control(
    () => 'Open the book of settings',
    () => _box(
      _w / 2 - insets.right - 62 * _u,
      _bottom - 58 * _u,
      80 * _u,
      80 * _u,
    ),
    () => deeds.show(Sheet.settings),
  );
  late final Control _quality = Control(
    () => 'Quality, ${qualityNames[settings.quality]}. ${_qualityCaption()}',
    () => _row(0),
    () => _stepQuality(1, around: true),
    adjust: _stepQuality,
    spots: [
      (
        () => _box(_judgeX, _deviceY(0) + 2 * _u, 64 * _u, 100 * _u),
        () => settings.quality = null,
      ),
      for (final (i, tier) in RenderQualityTier.values.indexed)
        (
          () => _box(_candleX(i), _deviceY(0) - 4 * _u, 64 * _u, 108 * _u),
          () => settings.quality = tier,
        ),
    ],
  );
  late final Control _pace = Control(
    () => 'Frame rate, ${frameRateNames[settings.frameRate]}',
    () => _row(1),
    () => _stepPace(1, around: true),
    adjust: _stepPace,
    spots: [
      for (final (i, rate) in _rates.indexed)
        (
          () => _box(_tickX(i), _deviceY(1), 84 * _u, 72 * _u),
          () => settings.frameRate = rate,
        ),
    ],
  );
  late final Control _voices = Control(
    () => 'Sound, ${settings.sound ? 'on' : 'off'}',
    () => _row(2),
    () => settings.sound = !settings.sound,
    adjust: (by) => settings.sound = by > 0,
  );
  late final Control _hand = Control(
    () => 'Vibration, ${settings.haptics ? 'on' : 'off'}',
    () => _row(3),
    () => settings.haptics = !settings.haptics,
    adjust: (by) => settings.haptics = by > 0,
  );
  late final Control _ribbon = Control(
    () => 'Close the book',
    () => _box(_ribbonX, _pageY + _pageH / 2 - 10 * _u, 190 * _u, 72 * _u),
    () => deeds.show(game.phase == Phase.playing ? Sheet.pause : Sheet.none),
  );

  Control _line(int i, String says, VoidCallback press) =>
      Control(() => says, () => _box(0, _lineY(i), 400 * _u, 64 * _u), press);

  /// What can be chosen now, in the order the keys walk through it.
  List<Control> get controls => switch (sheet) {
    Sheet.settings => [_quality, _pace, _voices, _hand, _ribbon],
    Sheet.pause => [_resume, _again, _pauseBook],
    Sheet.none => switch (game.phase) {
      Phase.title => [_light, _titleBook],
      Phase.playing => [_shutter],
      Phase.over => [_blow, _overBook],
    },
  };

  late final List<Control> _all = [
    _light, _titleBook, _shutter, _resume, _again, _pauseBook, _blow, //
    _overBook, _quality, _pace, _voices, _hand, _ribbon,
  ];

  /// Moves the focus by [by] places. True when there was somewhere to go.
  bool walk(int by) {
    final here = controls;
    if (here.isEmpty) return false;
    touch = false;
    final at = here.indexOf(focused ?? here.first);
    focused = focused == null ? here.first : here[(at + by) % here.length];
    return true;
  }

  /// Presses what has the focus. False when nothing does.
  bool choose() {
    final control = focused;
    if (control == null || !controls.contains(control)) return false;
    _act(control, control.press, _center(control));
    return true;
  }

  /// Changes the value of what has the focus.
  bool adjust(int by) {
    final change = focused?.adjust;
    if (change == null) return false;
    change(by);
    focused!.push.impulse(6);
    return true;
  }

  /// Presses [control] outright, for a screen reader.
  void press(Control control) => _act(control, control.press, _center(control));

  void _act(Control control, VoidCallback deed, Vector2 at) {
    control.push.impulse(9);
    _blotAt.setFrom(at);
    _blotAge = 0;
    _blotSeed++;
    deed();
  }

  Vector2 _center(Control control) {
    final center = control.place().center;
    return Vector2(center.x, center.y);
  }

  static bool _holds(Rect2D box, Vector2 at) =>
      at.x >= box.left &&
      at.x <= box.right &&
      at.y >= box.top &&
      at.y <= box.bottom;

  Control? _under(Vector2 at) {
    for (final control in controls) {
      if (_holds(control.place(), at)) return control;
      for (final (spot, _) in control.spots) {
        if (_holds(spot(), at)) return control;
      }
    }
    return null;
  }

  void hover(Vector2 at) => focused = _under(at) ?? focused;

  /// Takes a touch or click that lands on a control. False leaves it to the
  /// game.
  bool down(Vector2 at) {
    _pressed = _under(at);
    if (_pressed != null) focused = _pressed;
    return _pressed != null;
  }

  void up(Vector2 at) {
    final control = _pressed;
    _pressed = null;
    if (control == null || _under(at) != control) return;
    for (final (spot, deed) in control.spots) {
      if (_holds(spot(), at)) return _act(control, deed, at);
    }
    // A control made of parts does nothing between them.
    if (control.spots.isEmpty) _act(control, control.press, at);
  }

  void cancel() => _pressed = null;

  void _stepQuality(int by, {bool around = false}) {
    const steps = [null, ...RenderQualityTier.values];
    settings.quality =
        steps[_stepped(steps.indexOf(settings.quality), by, 4, around)];
  }

  static const List<int?> _rates = [null, 30, 60];

  void _stepPace(int by, {bool around = false}) => settings.frameRate =
      _rates[_stepped(_rates.indexOf(settings.frameRate), by, 3, around)];

  static int _stepped(int at, int by, int count, bool around) =>
      around ? (at + by) % count : (at + by).clamp(0, count - 1);

  // --- Moments ---

  void onEvent(GameEvent event, Vector2 at) {
    switch (event) {
      case GameEvent.began:
        _sinceBegin = 0;
        _lessonClock = 0;
        _taught = false;
      case GameEvent.waveBegan:
        _chapter = game.wave;
      case GameEvent.flameLost || GameEvent.lightDied:
        _smoke[game.flames.clamp(0, Game.maxFlames - 1)] = 0;
        _hang.impulse(event == GameEvent.lightDied ? 2.4 : 1.5);
        if (event == GameEvent.flameLost) return;
        _final = game.score;
        _watches = game.wave;
        _best = game.isNewBest;
        _epitaph.aim(_final);
        _lift.snap(0);
      case _:
        break;
    }
  }

  /// The player has begun to play, so there is nothing left to teach.
  void learned() => _taught = true;

  /// Puts the brooch under a thumb at [at].
  void hold(Vector2 at, Vector2 push) {
    _broochAt.setFrom(at);
    _needle.target.setFrom(push);
    _brooch.target = 1;
  }

  void release() {
    _needle.target.setZero();
    _brooch.target = 0;
  }

  // --- Every frame ---

  void update(double dt) {
    _clock += dt;
    _sinceBegin += dt;
    _blotAge += dt;
    final phase = game.phase;
    _title.target = phase == Phase.title && world.sweep > 0.02 ? 1 : 0;
    _play.target = phase == Phase.playing ? 1 : 0;
    _over.target = phase == Phase.over && game.overTime > 1.1 ? 1 : 0;
    _iris.target = switch (sheet) {
      Sheet.none => 0,
      Sheet.pause => 1,
      Sheet.settings => 1.2,
    };
    _page.target = sheet == Sheet.settings ? 1 : 0;
    _print.target = world.look.woodcut ? 1 : 0;
    if (_clock == dt) _print.snap(_print.target);
    for (final spring in [_title, _play, _iris, _page, _over, _print]) {
      spring.update(world.calm ? dt * 2.2 : dt);
    }
    _inks = Inks.between(Inks.lit, Inks.flat, _print.value);

    final here = controls;
    if (!here.contains(focused)) {
      // Menus open with their first line lit. In play nothing is.
      focused = touch || phase == Phase.playing && sheet == Sheet.none
          ? null
          : here.firstOrNull;
    }
    for (final control in _all) {
      final lit = control == focused && here.contains(control);
      control.focus
        ..target = lit && !(touch && _pressed == null) ? 1 : 0
        ..update(dt);
      control.push
        ..target = control == _pressed ? 1 : 0
        ..update(dt);
    }
    _shedTitle();
    _updateLean(dt);
    _updateHud(dt);
    _updatePage(dt);
    type.keeps = _frugal;
    if (_frugal) _comeToRest();
    _titleAge = _title.value == 1 ? _titleAge + dt : 0;
    world.glass.visible =
        _title.value > 0.004 ||
        _play.value > 0.004 ||
        _play.target > 0 ||
        _lesson.value > 0.01 ||
        _brooch.value > 0.01 ||
        _over.value > 0.004 ||
        _iris.value > 0.002 ||
        _page.value > 0.004 ||
        _blotAge < _blotDry;
  }

  bool get _frugal => world.look.frugal;

  // Ends each spring's last hairbreadth of travel, so that what it moves can
  // be kept as pixels.
  void _comeToRest() {
    for (final spring in [
      _title, _play, _iris, _page, _over, _print, _lift, _carved, _saying, //
      _lesson, _marker, _judge, _taut, _seal, ..._captions.values,
      for (final control in _all) ...[control.focus, control.push],
    ]) {
      if (spring.isSettled(epsilon: 5e-4)) spring.snap(spring.target);
    }
  }

  void _updateLean(double dt) {
    final control = focused;
    if (control != null) _lean.target.setFrom(_center(control));
    if (_leaning.value < 0.02) _lean.snap(_lean.target);
    _lean.update(dt);
    _leaning
      ..target = control == null || touch && _pressed == null ? 0 : 1
      ..update(dt);
  }

  void _updateHud(double dt) {
    final phase = game.phase;
    final playing = phase == Phase.playing;
    // The bracket feels the lantern's swing, late and heavily.
    final swing = world.swing.x;
    _hang
      ..impulse((swing - _hangWas) * 0.5)
      ..update(dt);
    _hangWas = swing;
    for (final (i, flame) in _flames.indexed) {
      final caught = _sinceBegin > 0.75 + i * 0.2;
      flame
        ..target = playing && i < game.flames && caught ? 1 : 0
        ..update(dt);
      _smoke[i] += dt;
    }

    _tally
      ..aim(playing ? game.score : _final)
      ..update(dt, rests: _frugal);
    _epitaph.update(dt);
    final wanted = playing ? _nearestSite() : _site;
    if (_carved.value < 0.02) _site = wanted;
    _carved
      // The last tally stays cut until it is lifted off the stone.
      ..target =
          phase == Phase.over || playing && wanted == _site && _sinceBegin > 0.5
          ? 1
          : 0
      ..update(dt);
    if (sheet == Sheet.pause) {
      _told = game.score;
      _toldWatches = _chapter;
    }
    _saying
      ..target = _saidWatch == _chapter ? 1 : 0
      ..update(dt);
    if (_saying.value < 0.02) _saidWatch = _chapter;
    if (_over.target == 0 && _over.value < 0.02) _lift.snap(0);
    _lift
      ..target = _over.target
      ..update(dt);
    final pose = _over.target == 0 ? _poseOnFloor() : null;
    if (pose != null) {
      // It follows the floor, softly when it is already on its way back.
      final still = _lift.value < 0.01;
      _floorPose = [
        for (var i = 0; i < 6; i++)
          still ? pose[i] : damp(_floorPose[i], pose[i], 0.08, dt),
      ];
    }

    // The lesson is over at the first touch or key, or once it has been shown.
    final teaching =
        playing &&
        !settings.hintSeen &&
        !_taught &&
        _lessonClock < 5.4 &&
        _sinceBegin > (touch ? 1.2 : 1.6);
    _lesson
      ..target = teaching ? 1 : 0
      ..update(dt);
    if (_lesson.value > 0.02) _lessonClock += dt;
    _brooch.update(dt);
    _needle.update(dt);
    _updateEyes(dt);
  }

  // The tally is cut where the lantern keeps it in sight, on one of a few
  // flagstones ahead of the keeper, and moves on only when another is well
  // nearer.
  static final List<Vector2> _sites = [
    for (final (radius, count) in const [(3.5, 8), (8.1, 14)])
      for (var i = 0; i < count; i++)
        Vector2(
          math.cos(i * math.pi * 2 / count) * radius,
          math.sin(i * math.pi * 2 / count) * radius,
        ),
  ];

  Vector2 _nearestSite() {
    final keeper = game.keeper.position;
    final ideal = Vector2(keeper.x * 0.8, keeper.y * 0.8 - (_tall ? 5.4 : 4.1));
    var best = _site;
    var nearest = _site.distanceTo(ideal) - 1.7;
    for (final site in _sites) {
      final away = site.distanceTo(ideal);
      if (away < nearest) (best, nearest) = (site, away);
    }
    return best;
  }

  static const double _tallySize = 2.5;

  // How the floor at the tally looks from here, as the axes and origin of a
  // flat drawing that would match it.
  List<double>? _poseOnFloor() {
    Vector2? at(double x, double y) =>
        world.onGlass(Vector3(_site.x + x, World.floorHeight, _site.y + y));
    final (origin, right, down) = (at(0, 0), at(1, 0), at(0, 1));
    if (origin == null || right == null || down == null) return null;
    return [
      right.x - origin.x, right.y - origin.y, //
      down.x - origin.x, down.y - origin.y, origin.x, origin.y,
    ];
  }

  void _updateEyes(double dt) {
    final wanted = List.filled(_eyes.length, 0.0);
    if (game.phase == Phase.playing) {
      for (final shade in game.shades) {
        if (shade.fading) continue;
        final spot = world.onGlass(
          Vector3(shade.position.x, 0.6, shade.position.y),
        );
        if (spot == null) continue;
        final (dx, dy) = (spot.x / (_w / 2), spot.y / (_h / 2));
        if (dx.abs() < 1 && dy.abs() < 1) continue;
        final turn = (math.atan2(dy, dx) / (math.pi * 2)) % 1;
        final slot = (turn * wanted.length).floor() % wanted.length;
        final away = shade.position.distanceTo(game.keeper.position);
        wanted[slot] = math.max(wanted[slot], smoothstep(13, 5, away));
      }
    }
    for (final (i, target) in wanted.indexed) {
      _eyes[i] = damp(_eyes[i], target, 0.11, dt);
    }
  }

  void _updatePage(double dt) {
    final tier = world.look.tier.index;
    final chosen = settings.quality;
    // Out of sight everything is already where it was left, so the page never
    // opens on values still on their way.
    final hidden = _page.value < 0.004 && sheet != Sheet.settings;
    void ease(Spring spring, double target) {
      spring.target = target;
      hidden ? spring.snap(target) : spring.update(dt);
    }

    ease(_judge, chosen == null ? 1 : 0);
    for (final (i, candle) in _candles.indexed) {
      // The lantern's own choice burns low, the player's burns full.
      final lit = i <= (chosen?.index ?? tier);
      ease(candle, lit ? (chosen == null ? 0.62 : 1) : 0);
    }
    ease(_marker, _rates.indexOf(settings.frameRate).toDouble());
    // A lyre that is strung again is tried with a stroke over its strings.
    _strummed += dt;
    if (settings.sound && _taut.target == 0 && !hidden) _strummed = 0;
    ease(_taut, settings.sound ? 1 : 0);
    ease(_seal, settings.haptics ? 1 : 0);
    final said = {
      _qualityCaption(),
      _paceCaption(),
      _voicesCaption(),
      _handCaption(),
    };
    for (final caption in said) {
      _captions[caption] ??= Spring.withResponse(response: 0.6);
    }
    _captions.forEach(
      (caption, spring) => ease(spring, said.contains(caption) ? 1 : 0),
    );
    _captions.removeWhere(
      (caption, spring) => !said.contains(caption) && spring.value < 0.004,
    );
  }

  // --- Light ---

  // How much of the lantern reaches a place on the glass, from 0 to 1.
  double _warmth(double x, double y) {
    final lamp = _lamp;
    final (dx, dy) = (x - lamp.x, y - lamp.y);
    final reach = 0.62 * math.max(_h, _w * 0.6);
    final near = math.exp(-(dx * dx + dy * dy) / (reach * reach));
    return near * (0.25 + 0.75 * world.life);
  }

  // [ink] as the lantern shows it at a place, never darker than [least].
  Rgba _seen(Rgba ink, double x, double y, {double least = 0.4}) {
    final light = least + (1 - least) * _warmth(x, y);
    final cold = Rgba(
      ink.r * 0.22 + _inks.shadeBlue.r * 0.1,
      ink.g * 0.24 + _inks.shadeBlue.g * 0.1,
      ink.b * 0.34 + _inks.shadeBlue.b * 0.13,
      ink.a,
    );
    return blend(cold, ink, light);
  }

  Rgba Function(double, double) _plain(Rgba ink) =>
      (_, _) => ink;

  // The print is cut bolder and set larger, since it has fewer pixels.
  double get _bold => 1 + 0.6 * saturate(_print.value);
  double get _voice => 1 + 0.14 * saturate(_print.value);

  // Writes a line in the book's quiet voice.
  void _say(
    DrawList2D list,
    String text,
    double x,
    double y,
    double size,
    Rgba Function(double x, double y) ink, {
    double shown = 1,
    double align = 0.5,
    bool still = true,
  }) {
    if (shown <= 0.001) return;
    final k = _voice;
    list
      ..save()
      ..translate(x, y)
      ..scale(k);
    type.write(
      list,
      text,
      0,
      0,
      const Face.running(),
      size.roundToDouble(),
      (dx, dy) => ink(x + dx * k, y + dy * k),
      shown: shown,
      align: align,
      still: still,
    );
    list.restore();
  }

  // --- On the glass ---

  void _drawGlass(DrawList2D list) {
    final title = saturate(_title.value);
    if (title > 0.004) {
      _drawCorners(list, title);
      _drawTitleFoot(list, title);
    }
    if (_play.value > 0.004 || _play.target > 0) {
      _drawEyes(list);
      _drawBracket(list);
      _drawShutterRing(list);
    }
    _drawChapter(list);
    _drawLesson(list);
    if (_brooch.value > 0.01) {
      _drawBrooch(list, _broochAt.x, _broochAt.y, _brooch.value, _needle.value);
    }
    if (_over.value > 0.004) _drawOver(list, saturate(_over.value));
    if (_iris.value > 0.002) _drawIris(list);
    if (_page.value > 0.004) _drawPage(list);
    _drawBlot(list);
  }

  // A flame standing on its base at ([x], [y]). [level] from 0 to 1 is how
  // well it burns, and [seed] keeps two flames from beating together.
  void _drawFlame(
    DrawList2D list,
    double x,
    double y,
    double tall,
    double level,
    int seed,
  ) {
    if (level < 0.02) return;
    final beat = _clock * (5.2 + scatter(seed) * 1.6) + seed * 2.1;
    final lick = math.sin(beat) * 0.55 + math.sin(beat * 2.7) * 0.3;
    final height = tall * level * (1 + 0.09 * math.sin(beat * 1.9));
    final alpha = saturate(level * 2);
    CanvasPath tongue(double k, double lean) {
      final (w, h) = (tall * 0.27 * k * math.sqrt(level), height * k);
      return CanvasPath()
        ..moveTo(x + lean, y - h)
        ..cubicTo(
          x + lean * 0.7 + w * 0.2,
          y - h * 0.72, //
          x + w * 1.05,
          y - h * 0.5,
          x + w,
          y - h * 0.26,
        )
        ..cubicTo(x + w * 0.95, y - h * 0.05, x + w * 0.45, y, x, y)
        ..cubicTo(
          x - w * 0.45,
          y,
          x - w * 0.95,
          y - h * 0.05,
          x - w,
          y - h * 0.26, //
        )
        ..cubicTo(
          x - w * 1.05,
          y - h * 0.54, //
          x - w * 0.3 + lean * 0.5,
          y - h * 0.6,
          x + lean,
          y - h,
        )
        ..close();
    }

    final glow = 1 - _print.value;
    if (glow > 0.05) {
      list
        ..save()
        ..translate(x, y - height * 0.45)
        ..scale(tall * 1.5 * (0.7 + 0.3 * level) / 100)
        ..drawCircle(
          Vector2.zero(),
          100,
          Rgba(1, 1, 1, 0.34 * alpha * glow),
          gradient: _halo,
        )
        ..restore();
    }
    final lean = lick * tall * 0.13;
    list
      ..drawCanvasPath(
        tongue(1, lean),
        blend(_inks.vermilion, _inks.amber, 0.72).withAlpha(alpha),
      )
      ..drawCanvasPath(
        tongue(0.66, lean * 0.6),
        blend(_inks.amber, _inks.gold, 0.6).withAlpha(alpha),
      )
      ..drawCanvasPath(
        tongue(0.36, lean * 0.3),
        blend(_inks.vellum, _inks.gold, 0.15).withAlpha(alpha),
      );
  }

  static final CanvasGradient _halo = CanvasGradient.radial(
    Vector2.zero(),
    100,
    const [Rgba(1, 0.62, 0.26), Rgba(1, 0.5, 0.2, 0.3), Rgba(1, 0.4, 0.1, 0)],
    stops: const [0, 0.38, 1],
  );

  // A wisp from a wick that has gone out, [age] seconds ago.
  void _drawWisp(DrawList2D list, double x, double y, double size, double age) {
    final t = age / 1.9;
    if (t >= 1) return;
    final curl = CanvasPath();
    for (var i = 0; i <= 16; i++) {
      final up = i / 16;
      final sway = math.sin(up * 5.4 - age * 4.2) * up * (0.3 + t);
      final at = Vector2(
        x + sway * size * 0.42,
        y - size * (0.2 * t + 1.75 * Ease.outQuad(t) * up),
      );
      i == 0 ? curl.moveTo(at.x, at.y) : curl.lineTo(at.x, at.y);
    }
    final alpha = 0.7 * math.sin(math.pi * math.sqrt(t));
    final smoke = blend(_inks.vellum, _inks.shadeBlue, 0.6);
    final width =
        (size * 0.1 * (1 - t) + 0.7) * (_frugal ? saturate(alpha * 2.5) : 1);
    if (!_frugal || width * _u > 1.05) {
      list.drawCanvasPath(
        curl,
        _frugal
            ? blend(Print.night, smoke, alpha).withAlpha(1)
            : smoke.withAlpha(alpha),
        strokeWidth: width,
        cap: StrokeCap2D.round,
      );
    }
    // The wick goes on glowing for a while.
    list.inkCircle(
      Vector2(x, y),
      size * 0.07,
      _inks.vermilion.withAlpha(1 - t),
    );
  }

  // --- In play ---

  static final Trace _ironwork = Trace(
    CanvasPath()
      ..moveTo(0, 62)
      ..cubicTo(-14, 70, -34, 70, -46, 60)
      ..curl(-46, 60, 9, -2.2, 1.15)
      ..moveTo(0, 62)
      ..cubicTo(14, 70, 34, 70, 46, 60)
      ..curl(46, 60, 9, -0.95, -1.15)
      ..moveTo(0, 62)
      ..cubicTo(-3, 72, -4, 77, 0, 86)
      ..cubicTo(4, 77, 3, 72, 0, 62),
  );

  static final CanvasPath _chains = () {
    final path = CanvasPath();
    for (final side in const [-22.0, 22.0]) {
      for (var link = 0; link < 7; link++) {
        path.addOval(_box(side, link * 10 - 6, link.isEven ? 5.5 : 2.4, 12));
      }
    }
    return path;
  }();

  // The three lives, candles on an iron bracket that is let down on its chains
  // and hauled up again.
  void _drawBracket(DrawList2D list) {
    final u = _u;
    final down = _play.value;
    final warm = blend(_inks.umber, _inks.amber, 0.28);
    list
      ..save()
      ..translate(0, _top - 128 * u * (1 - down))
      ..scale(u)
      ..rotate(_hang.value * 0.32);
    list.drawCanvasPath(_chains, warm, strokeWidth: 1.4);
    list.drawCanvasPath(
      _ironwork.whole,
      warm,
      strokeWidth: 3 * _bold,
      cap: StrokeCap2D.round,
      join: StrokeJoin2D.round,
    );
    for (var i = 0; i < Game.maxFlames; i++) {
      final x = (i - 1) * 45.0;
      final y = i == 1 ? 60.0 : 57.0;
      _drawCandle(list, x, y, 11, 15, i);
      _drawFlame(list, x, y - 18, 25, _flames[i].value, i);
      _drawWisp(list, x, y - 18, 25, _smoke[i]);
    }
    list.restore();
    _drawSparks(list);
  }

  // A stub of candle in its dish, its foot on [y].
  void _drawCandle(
    DrawList2D list,
    double x,
    double y,
    double wide,
    double tall,
    int seed, {
    Rgba? wax,
  }) {
    final body = wax ?? blend(_inks.vellum, _inks.umber, 0.24);
    final (l, r, t) = (-wide / 2, wide / 2, -tall);
    final drip = tall * (0.3 + 0.35 * scatter(seed, 3));
    final shape = (wide, tall, seed);
    list
      ..save()
      ..translate(x, y)
      ..drawCanvasPath(
        _kept((
          'dish',
          wide,
        ), (path) => path.addOval(_box(0, 1, wide * 2, wide * 0.44))),
        blend(_inks.umber, _inks.lampblack, 0.35),
      )
      ..drawCanvasPath(
        _kept(('wax', shape), (path) {
          path
            ..moveTo(l, 0)
            ..lineTo(l, t + 2)
            ..quadraticBezierTo(-wide * 0.2, t - 1.5, 0, t + 1.5)
            ..quadraticBezierTo(wide * 0.3, t - 1, r, t + 1)
            ..lineTo(r, t + drip)
            ..quadraticBezierTo(r + 2.6, t + drip + 4, r, t + drip + 5)
            ..lineTo(r, 0)
            ..close();
        }),
        body,
      )
      ..drawCanvasPath(
        _kept(('shade', shape), (path) {
          path
            ..moveTo(l + wide * 0.22, t + 5)
            ..lineTo(l + wide * 0.22, -2);
        }),
        blend(body, _inks.umber, 0.45),
        strokeWidth: 1.2 * _bold,
        cap: StrokeCap2D.round,
      )
      ..drawCanvasPath(
        _kept(('wick', tall), (path) {
          path
            ..moveTo(0, t + 1)
            ..lineTo(0.6, t - 4);
        }),
        _inks.ironGall,
        strokeWidth: 1.5 * _bold,
        cap: StrokeCap2D.round,
      )
      ..restore();
  }

  // Each candle catches from a spark that leaps off the lantern.
  void _drawSparks(DrawList2D list) {
    if (_sinceBegin > 1.6) return;
    final lamp = _lamp;
    for (var i = 0; i < Game.maxFlames; i++) {
      final t = (_sinceBegin - 0.2 - i * 0.2) / 0.55;
      if (t <= 0 || t >= 1) continue;
      final to = Vector2((i - 1) * 45 * _u, _top + 40 * _u);
      final along = Ease.inOutSine(t);
      final x = lamp.x + (to.x - lamp.x) * along + math.sin(t * 9 + i) * 9 * _u;
      final y =
          lamp.y + (to.y - lamp.y) * along - 60 * _u * math.sin(math.pi * t);
      final bright = math.sin(math.pi * t);
      list
        ..inkCircle(
          Vector2(x, y),
          5.5 * _u * bright,
          _inks.vermilion.withAlpha(0.5 * bright),
        )
        ..inkCircle(Vector2(x, y), 2.6 * _u * bright, _inks.gold);
    }
  }

  // A small dark lantern on a ring. Pressing it draws its shutter down.
  void _drawShutterRing(DrawList2D list) {
    final box = _shutter.place();
    final (lit, push) = (_shutter.focus.value, _shutter.push.value);
    final u = _u * (1 + 0.08 * lit);
    final iron = _seen(
      blend(_inks.umber, _inks.gold, 0.25 + 0.6 * lit),
      box.center.x,
      box.center.y,
      least: 0.75,
    );
    final shut = saturate(0.34 + 0.66 * math.max(push, _iris.value));
    list
      ..save()
      ..translate(
        box.center.x,
        box.center.y - 8 * u - 120 * _u * (1 - _play.value),
      )
      ..scale(u)
      ..rotate(-_hang.value * 0.5)
      ..inkCircle(Vector2(0, -20), 6.5, iron, strokeWidth: 2)
      ..drawCanvasPath(_hood, iron)
      ..drawCanvasPath(_glass, blend(_inks.amber, _inks.gold, 0.4 + 0.4 * lit))
      ..inkRect(Rect2D.fromLTRB(-10.5, 2, 10.5, 2 + 23 * shut), _inks.soot);
    for (var i = 1; i <= 3; i++) {
      final y = 2 + 23 * shut * i / 3.4;
      list.inkLine(Vector2(-9, y), Vector2(9, y), iron, width: 1.1);
    }
    list
      ..drawCanvasPath(_glass, iron, strokeWidth: 2.2)
      ..inkLine(
        Vector2(-14, 27),
        Vector2(14, 27),
        iron,
        width: 3.4 * _bold,
        cap: StrokeCap2D.round,
      )
      ..restore();
  }

  static final CanvasPath _hood = CanvasPath()
    ..moveTo(-13, 2)
    ..quadraticBezierTo(-9, -8, -3, -14)
    ..lineTo(3, -14)
    ..quadraticBezierTo(9, -8, 13, 2)
    ..close();
  static final CanvasPath _glass = CanvasPath()
    ..moveTo(-11, 2)
    ..lineTo(11, 2)
    ..lineTo(11, 26)
    ..lineTo(-11, 26)
    ..close();

  // Shades out of view look in from the edge, their eyes opening as they near.
  void _drawEyes(DrawList2D list) {
    for (final (i, level) in _eyes.indexed) {
      if (level < 0.03) continue;
      final angle = (i + 0.5) * math.pi * 2 / _eyes.length;
      final (dx, dy) = (math.cos(angle), math.sin(angle));
      // The edge of the view in that direction, a little way in.
      final edge = math.min(
        (_w / 2 - 26) / math.max(0.001, dx.abs() * _w / 2),
        (_h / 2 - 24) / math.max(0.001, dy.abs() * _h / 2),
      );
      final drift = math.sin(_clock * 1.7 + i * 2.3) * 2;
      final x = dx * _w / 2 * edge - dx * 10 * level;
      final y = dy * _h / 2 * edge - dy * 8 * level + drift;
      final blink = math.pow(math.sin(_clock * 0.7 + i * 1.9), 40).toDouble();
      final open = level * (1 - 0.9 * blink);
      final size = 7.5 + 4 * level;
      list
        ..save()
        ..translate(x, y)
        ..rotate(math.sin(i * 3.1) * 0.12)
        ..inkOval(
          _box(0, 0, size * 5.2, size * 3.2),
          _inks.lampblack.withAlpha(0.62 * level),
        );
      for (final side in const [-1.0, 1.0]) {
        final (cx, rise) = (side * size * 1.05, side * size * 0.16);
        final lid = size * 0.62 * open;
        list
          ..drawCanvasPath(
            CanvasPath()
              ..moveTo(cx - size * 0.72, rise)
              ..quadraticBezierTo(cx, -lid * 1.5, cx + size * 0.72, -rise)
              ..quadraticBezierTo(cx, lid * 1.5, cx - size * 0.72, rise)
              ..close(),
            _inks.shadeBlue.withAlpha(saturate(level * 1.6)),
          )
          // The pupils keep to the keeper.
          ..inkOval(
            _box(cx - dx * size * 0.2, -dy * lid * 0.3, size * 0.26, lid * 1.1),
            _inks.lampblack.withAlpha(level),
          );
      }
      list.restore();
    }
  }

  // --- On the stone ---

  void _drawFloor(DrawList2D list) {
    _drawWaveNumeral(list);
    _drawTally(list);
    final wakings = world.wakings;
    for (final (i, waking) in wakings.indexed) {
      // A new one hushes the one before it.
      final next = i + 1 < wakings.length ? wakings[i + 1].age : 0.0;
      _drawWaking(list, waking, 1 - span(next, 0, 0.3));
    }
    _drawSteps(list);
  }

  // The number of a new wave across the middle stones, cut as the ring of
  // light passes and sinking back after.
  void _drawWaveNumeral(DrawList2D list) {
    final age = world.waveAge;
    if (age > 4 || game.phase == Phase.title) return;
    final cut =
        span(age, 0.05, 0.75) *
        (1 - span(age, 2.5, 3.5)) *
        span(_play.value, 0.3, 0.8);
    if (cut < 0.004) return;
    final text = roman(_chapter);
    // A long one is cut smaller, to stay on the middle stones.
    final size = math.min(4.6, 4.6 * 3.4 / Hand.width(text, 4.6));
    list
      ..save()
      ..translate(-Hand.width(text, size) / 2, size * Hand.rise / 2);
    final ink = world.look.ink.numeral;
    final kept = _frugal && cut >= 1;
    if (kept) list.saveLayer();
    inscribe(list, text, size, ink.withAlpha(_frugal ? 0.92 : 0.3), cut);
    if (kept) list.restore();
    list.restore();
  }

  // How many shades are turned, cut in the stone. The dark keeps it cold and
  // the lantern turns it to gold.
  void _drawTally(DrawList2D list) {
    final shown = saturate(_carved.value) * (1 - _handed);
    if (shown < 0.004) return;
    final lamp = Vector2(world.lanternAt.x, world.lanternAt.z);
    final near = smoothstep(6.6, 2.4, _site.distanceTo(lamp)) * world.life;
    final flat = saturate(_print.value);
    final cold = blend(_inks.shadeBlue, _inks.vellum, 0.35 + 0.5 * flat);
    final hot = world.look.ink.numeral;
    final ink = blend(cold, hot, near);
    final said = math.min(shown, saturate(_saying.value));
    final watch = 'turned in the ${ordinal(_saidWatch)} watch';
    void cut(double shift, Rgba number, Rgba words) {
      list
        ..save()
        ..translate(_site.x + shift, _site.y + shift);
      _tally.draw(list, _tallySize, number, shown: shown);
      type.write(
        list,
        watch,
        0,
        0.66,
        const Face.running(),
        0.58,
        _plain(words),
        shown: said,
        still: false,
      );
      list.restore();
    }

    // Printed stone is as light as the ink, so the print gives it a shadow.
    final black = _inks.lampblack.withAlpha(flat);
    if (_frugal && flat == 1 && said == 1 && _tally.isStill) {
      // Kept once cold and once lit, and the lantern fades between the two.
      list.saveLayer();
      cut(0.075, black, black);
      cut(0, cold, cold);
      list.restore();
      if (near < 0.004) return;
      list.saveLayer(opacity: near);
      cut(0, hot, hot);
      list.restore();
      return;
    }
    if (flat > 0.02) {
      cut(0.075, black, black);
    }
    cut(
      0,
      ink.withAlpha(math.max(0.58 + 0.24 * near, flat)),
      ink.withAlpha(math.max(0.55 + 0.35 * near, flat)),
    );
  }

  // The letter a growth wakes, cut in light at the keeper's feet with its name
  // and what it brings, and gone once the lantern has sent it to its stone.
  void _drawWaking(DrawList2D list, Waking waking, double voice) {
    final age = waking.age;
    final cut = voice * span(age, 0, 0.45) * (1 - span(age, 1.7, 2.5));
    if (cut < 0.004) return;
    final rune = futhorc[waking.index];
    final letter = _runeTraces[waking.index] ??= Trace(() {
      final path = CanvasPath();
      for (final stroke in rune.strokes) {
        for (final (i, (x, y)) in stroke.indexed) {
          final (px, py) = (x - rune.width / 2, -y);
          i == 0 ? path.moveTo(px, py) : path.lineTo(px, py);
        }
      }
      return path;
    }());
    final ink = world.look.ink.hot;
    list
      ..save()
      ..translate(waking.from.x, waking.from.z + 2.35)
      ..save()
      ..scale(1.5)
      ..drawCanvasPath(
        letter.part(cut),
        ink,
        strokeWidth: 0.1 * cut,
        cap: StrokeCap2D.round,
        join: StrokeJoin2D.round,
      )
      ..restore();
    final gloss = rune.gloss;
    for (final (y, words) in [
      (0.66, gloss == null ? rune.name : '${rune.name}, $gloss'),
      (1.28, _bringings[waking.brings]!),
    ]) {
      type.write(
        list,
        words,
        0,
        y,
        const Face.running(),
        0.56,
        _plain(world.look.ink.numeral),
        shown: voice * span(age, 0.15, 0.6) * (1 - span(age, 1.8, 2.5)),
        still: false,
      );
    }
    list.restore();
  }

  final Map<int, Trace> _runeTraces = {};

  static const Map<Growth, String> _bringings = {
    Growth.fasterBolts: 'the light strikes sooner',
    Growth.moreBolts: 'the light strikes more at once',
    Growth.widerLight: 'the light reaches further',
  };

  // How much of the tally the glass has taken over from the stone.
  double get _handed => span(_lift.value, 0, 0.12);

  // --- A new watch ---

  // The parts of the night as the English once named them, and what follows
  // when no morning comes.
  static const List<(String, String)> _watchNames = [
    ('Æfen', 'evening'),
    ('Niht', 'night'),
    ('Midniht', 'midnight'),
    ('Hancred', 'cockcrow'),
    ('Uhta', 'the time before dawn'),
    ('Dægred', 'daybreak'),
    ('Wyrd', 'fate, and no morning'),
  ];

  // Each watch opens like a chapter. An illuminated initial is drawn stroke by
  // stroke, the heading and a rule follow, and then the slip burns away.
  void _drawChapter(DrawList2D list) {
    final age = world.waveAge;
    if (game.phase != Phase.playing && _play.value < 0.02) return;
    if (age > 4.6) return;
    // A run that ends or restarts early burns the slip with it.
    final gone = game.phase == Phase.playing ? 0.0 : 1 - saturate(_play.value);
    final burn = math.max(span(age, 3.2, 4.4), gone);
    if (burn >= 1) return;
    final (name, gloss) =
        _watchNames[math.min(_chapter, _watchNames.length) - 1];
    final tale = '$gloss, the ${ordinal(_chapter)} watch';
    const cut = Face.cut(1.05);
    final words = math.max(
      type.wide(name.substring(1), cut, 58),
      type.wide(tale, const Face.running(), 22) * _voice,
    );
    final wide = 104 + words + 34;
    final left = -wide / 2;
    list
      ..save()
      ..translate(0, _h * (_tall ? -0.3 : 0.385))
      ..scale(_u);
    if (burn > 0) {
      _frugal
          ? list.saveLayer()
          : (list
              ..save()
              ..clipCanvasPath(_burntEdge(burn, wide, close: -1)));
    }
    // The strip is drawn out from behind the initial.
    final out = span(age, 0.1, 0.7);
    if (out > 0.004) {
      final strip = _deckled(wide - 40, 84);
      list
        ..save()
        ..translate(left + 40, -8)
        ..scale(out, 1)
        ..translate(3, 5)
        ..drawCanvasPath(strip, _inks.lampblack)
        ..translate(-3, -5)
        ..drawCanvasPath(strip, _seen(_inks.vellum, 0, 0, least: 0.86))
        ..restore();
    }
    _drawInitial(list, left + 48, -8, name[0], age);
    type.write(
      list,
      name.substring(1),
      left + 104,
      -5,
      cut,
      58,
      _plain(_inks.ironGall),
      shown: span(age, 0.55, 1.25),
      align: 0,
    );
    _say(
      list,
      tale,
      left + 105,
      23,
      22,
      _plain(blend(_inks.ironGall, _inks.vermilion, 0.55)),
      shown: span(age, 0.9, 1.7),
      align: 0,
    );
    final rule = span(age, 0.5, 1.5);
    _drawRule(list, 1.5, 53.5, wide * 0.7, rule, _inks.lampblack);
    _drawRule(list, 0, 52, wide * 0.7, rule, _inks.gold);
    if (burn > 0) {
      final edge = _burntEdge(burn, wide);
      final lit = _frugal ? 0.3 + 0.7 * span(burn, 0, 0.1) : span(burn, 0, 0.1);
      list.drawCanvasPath(
        edge,
        _inks.ironGall.withAlpha(0.7),
        strokeWidth: 16 * lit,
      );
      if (_frugal) {
        // A clip over the view costs it a stencil, so what has burnt is wiped
        // from the strip's own pixels.
        list
          ..blendMode = BlendMode2D.dstOut
          ..drawCanvasPath(_burntEdge(burn, wide, close: 1), _inks.lampblack)
          ..blendMode = BlendMode2D.srcOver;
      }
      list
        ..restore()
        ..drawCanvasPath(edge, _inks.vermilion, strokeWidth: 4.5 * lit);
      if (!_frugal || lit > 0.7) {
        list.drawCanvasPath(edge, _inks.gold, strokeWidth: 1.6 * lit);
      }
    }
    list.restore();
  }

  // Shapes worked out once and kept, since drawing one again is cheap and
  // building one is not.
  final Map<Object, CanvasPath> _shapes = {};

  CanvasPath _kept(Object key, void Function(CanvasPath path) build) {
    if (_shapes.length > 200) _shapes.clear();
    final kept = _shapes[key];
    if (kept != null) return kept;
    final path = _shapes[key] = CanvasPath();
    build(path);
    return path;
  }

  // A strip of vellum torn on every side, its left end on the origin.
  CanvasPath _deckled(double wide, double tall) =>
      _kept(('strip', wide.round(), tall), (path) {
        const step = 7.0;
        final (across, up) = ((wide / step).round(), (tall / step).round());
        double tear(int i, int side) =>
            2.6 * scatter(i, side) + 1.8 * math.sin(i * 0.7 + side * 2);
        for (var i = 0; i < across; i++) {
          final (x, y) = (wide * i / across, -tall / 2 + tear(i, 31));
          i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
        }
        for (var i = 0; i < up; i++) {
          path.lineTo(wide + 2 * tear(i, 32), tall * (i / up - 0.5));
        }
        for (var i = across; i > 0; i--) {
          path.lineTo(wide * i / across, tall / 2 + tear(i, 33));
        }
        for (var i = up; i > 0; i--) {
          path.lineTo(tear(i, 34), tall * (i / up - 0.5));
        }
        path.close();
      });

  // Words on a slip of vellum, ruled for the scribe, which unrolls from its
  // middle. [size] is the type's and [ink] its color.
  void _drawSlip(
    DrawList2D list,
    String says,
    double x,
    double y,
    double size,
    Rgba ink,
    double shown,
  ) {
    if (shown < 0.004) return;
    final wide = type.wide(says, const Face.running(), 20) * _voice + 62;
    final cloth = _seen(_inks.vellum, x, y, least: 0.86);
    final strip = _deckled(wide, 31);
    final marks = _kept(('marks', wide), (path) {
      for (final side in const [-1.0, 1.0]) {
        _triad(path, side * (wide / 2 - 15), 0, 2);
      }
    });
    final rules = _kept(('rules', wide), (path) {
      for (final y in const [-9.5, 9.5]) {
        path
          ..moveTo(-wide / 2 + 5, y)
          ..lineTo(wide / 2 - 5, y);
      }
    });
    list
      ..save()
      ..translate(x, y)
      ..scale(size / 20)
      ..save()
      ..scale(span(shown, 0, 0.8), 1)
      ..translate(-wide / 2 + 2, 3.5)
      ..drawCanvasPath(strip, _inks.lampblack)
      ..translate(-2, -3.5)
      ..drawCanvasPath(strip, cloth)
      ..translate(wide / 2, 0)
      ..drawCanvasPath(rules, blend(cloth, _inks.umber, 0.45), strokeWidth: 1)
      ..drawCanvasPath(marks, _inks.vermilion)
      ..restore();
    _say(list, says, 0, 6, 20, _plain(ink), shown: span(shown, 0.4, 1));
    list.restore();
  }

  // Three dots, the way scribes ended a thought.
  static void _triad(CanvasPath path, double x, double y, double dot) => path
    ..addCircle(x, y - dot * 1.5, dot)
    ..addCircle(x - dot * 1.5, y + dot * 1.1, dot)
    ..addCircle(x + dot * 1.5, y + dot * 1.1, dot);

  // The ragged line a fire leaves, moving from the right edge to the left. A
  // [close]d one goes on to hold what is left of it, or what is right of it.
  CanvasPath _burntEdge(double burn, double wide, {int close = 0}) {
    final x = wide / 2 + 22 - (wide + 62) * burn;
    final path = CanvasPath();
    final side = close * (wide / 2 + 90);
    if (close != 0) path.moveTo(side, -64);
    for (var i = 0; i <= 22; i++) {
      final y = -56 + i * 5.4;
      final bite =
          math.sin(i * 0.9 + _clock * 1.1) * 9 +
          (scatter(i, 7) - 0.5) * 17 +
          math.sin(i * 0.35) * 10;
      i == 0 && close == 0
          ? path.moveTo(x + bite, y)
          : path.lineTo(x + bite, y);
    }
    if (close != 0) {
      path
        ..lineTo(side, 68)
        ..close();
    }
    return path;
  }

  static final Trace _initialFrame = Trace(
    CanvasPath()
      ..moveTo(-44, 44)
      ..lineTo(-44, -44)
      ..lineTo(44, -44)
      ..lineTo(44, 44)
      ..close()
      ..moveTo(38, -38)
      ..lineTo(38, 38)
      ..lineTo(-38, 38)
      ..lineTo(-38, -38)
      ..close(),
  );

  // A wreath of interlace for a letter to stand on.
  static final Trace _initialKnot = Trace(wreath(27, 7.5, waves: 7));

  // The red dots around a great initial, set one after another. They are on
  // the letter's own scale.
  void _drawDots(DrawList2D list, Glyph letter, double shown, Rgba ink) {
    final set = letter.dots.length * shown;
    if (set < 0.01) return;
    CanvasPath dot(CanvasPath path) {
      for (var i = 0; i < set; i++) {
        final at = letter.dots[i];
        path.addCircle(at.x, at.y, 0.024 * math.min(1, set - i));
      }
      return path;
    }

    list.drawCanvasPath(
      shown < 1 ? dot(CanvasPath()) : _kept(('dots', letter), dot),
      ink,
    );
  }

  void _drawInitial(
    DrawList2D list,
    double x,
    double y,
    String letter,
    double age,
  ) {
    final rubbed = span(age, 0.35, 0.95);
    final frame = span(age, 0, 0.6);
    final knot = span(age, 0.2, 1.1);
    list
      ..save()
      ..translate(x, y);
    final ground = _seen(_inks.garnet, x, y, least: 0.8);
    if (rubbed > 0.004) {
      // The red is rubbed in from the middle out.
      final side = 88 * (_frugal ? rubbed : 0.3 + 0.7 * rubbed);
      list.inkRect(
        _box(0, 0, side, side),
        _frugal ? ground : ground.withAlpha(rubbed),
      );
    }
    list
      ..drawCanvasPath(
        _initialKnot.part(knot),
        blend(_inks.garnet, _inks.vermilion, 0.75),
        strokeWidth: 2.6 * _bold,
        cap: StrokeCap2D.round,
      )
      ..drawCanvasPath(
        _initialFrame.part(frame),
        _inks.gold,
        strokeWidth: 2.4 * _bold,
        cap: StrokeCap2D.round,
      );
    final glyph = Hand.glyph(letter)!;
    final cut = span(age, 0.45, 1.15);
    if (cut > 0.004) {
      const tall = 46.0;
      list
        ..translate(-glyph.width * tall / 2, tall / 2)
        ..scale(tall)
        ..translate(0.05, 0.05)
        ..drawCanvasPath(
          glyph.part(cut),
          blend(_inks.garnet, _inks.lampblack, 0.7),
        )
        ..translate(-0.05, -0.05)
        ..drawCanvasPath(glyph.part(cut), _gilt(0.4));
      _drawDots(list, glyph, span(age, 0.9, 1.7), _inks.vellum);
    }
    list.restore();
  }

  // Gold leaf, which flashes as the lantern swings past.
  Rgba _gilt(double at) {
    final glint = math.sin(world.swing.x * 5 + at * 4 + _clock * 0.6);
    return blend(
      _inks.gold,
      _inks.vellum,
      0.1 + 0.55 * smoothstep(0.3, 1, glint),
    );
  }

  // A rule that grows from its middle, a lozenge between two tapered cuts with
  // three dots over each.
  void _drawRule(
    DrawList2D list,
    double x,
    double y,
    double wide,
    double shown,
    Rgba ink,
  ) {
    if (shown < 0.004) return;
    final color = _seen(ink, x, y, least: 0.6);
    final gem = 6.5 * Ease.outBack(shown / 0.4);
    final path = CanvasPath()
      ..moveTo(x, y - gem)
      ..lineTo(x + gem, y)
      ..lineTo(x, y + gem)
      ..lineTo(x - gem, y)
      ..close();
    for (final side in const [-1.0, 1.0]) {
      final reach = wide / 2 * span(shown, 0.15, 1);
      if (reach < 13) continue;
      path
        ..moveTo(x + side * 12, y - 1.6)
        ..lineTo(x + side * reach, y)
        ..lineTo(x + side * 12, y + 1.6)
        ..close();
      final dot = 2.3 * span(shown, 0.45, 0.9);
      if (dot > 0.01) _triad(path, x + side * reach * 0.5, y - 9, dot);
    }
    list.drawCanvasPath(path, color);
  }

  // --- The brooch, and the lesson ---

  // One loop of the lesson, as where the ghost pushes and how firmly.
  static (double, double, double) _ghost(double at) {
    final t = at % 3.6;
    final press = Ease.smooth(t / 0.35) * (1 - Ease.smooth((t - 2.8) / 0.5));
    final way = Ease.inOutCubic((t - 0.4) / 0.8);
    final turn = Ease.inOutCubic((t - 1.4) / 1.0);
    return (way - 1.6 * turn, -0.75 * turn, press);
  }

  static final CanvasPath _garnets = _cells(0, 41, 0.3);
  static final CanvasPath _enamels = _cells(math.pi / 4, 30, 0.2);

  // Four cells of a brooch, splayed toward the rim.
  static CanvasPath _cells(double turn, double long, double splay) {
    final path = CanvasPath();
    for (var i = 0; i < 4; i++) {
      final angle = turn + i * math.pi / 2;
      for (final (k, (out, aside)) in [
        (11.0, 0.5),
        (long, splay),
        (long + 4, 0.0),
        (long, -splay),
        (11.0, -0.5),
      ].indexed) {
        final at = angle + aside;
        final (x, y) = (math.cos(at) * out, math.sin(at) * out);
        k == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      path.close();
    }
    return path;
  }

  // The beaded wire around its rim.
  static final CanvasPath _beads = () {
    final path = CanvasPath();
    for (var i = 0; i < 40; i++) {
      final angle = i * math.pi / 20;
      path.addCircle(math.cos(angle) * 52, math.sin(angle) * 52, 1.9);
    }
    return path;
  }();

  /// How far a thumb pushes for a full stride.
  static const double broochReach = 56;

  void _drawBrooch(
    DrawList2D list,
    double x,
    double y,
    double shown,
    Vector2 push,
  ) {
    final alpha = saturate(shown);
    // Lines over the view are mixed with their ground rather than let through.
    Rgba line(double level) => _frugal
        ? blend(_inks.lampblack, _inks.gold, level * alpha)
        : _inks.gold.withAlpha(level * alpha);
    list
      ..save()
      ..translate(x, y)
      ..scale(shown.clamp(0, 1.3))
      ..rotate((1 - shown) * 1.2)
      ..inkCircle(Vector2.zero(), 58, _inks.lampblack.withAlpha(0.5 * alpha))
      ..inkCircle(Vector2.zero(), 58, line(0.85), strokeWidth: 2 * _bold)
      ..drawCanvasPath(_beads, line(0.8));
    // Its cross leans the way it is pushed, and a needle runs ahead.
    list
      ..translate(push.x * 9, push.y * 9)
      ..drawCanvasPath(_enamels, _inks.verdigris.withAlpha(0.95 * alpha))
      ..drawCanvasPath(_garnets, _inks.garnet.withAlpha(0.95 * alpha))
      ..drawCanvasPath(_garnets, line(0.95), strokeWidth: 1.8 * _bold);
    final far = push.length;
    if (far > 0.02) {
      final (ux, uy) = (push.x / far, push.y / far);
      final tip = 20 + 30 * far;
      list.drawCanvasPath(
        CanvasPath()
          ..moveTo(ux * tip, uy * tip)
          ..lineTo(-uy * 7, ux * 7)
          ..lineTo(-ux * 14, -uy * 14)
          ..lineTo(uy * 7, -ux * 7)
          ..close(),
        _inks.vellum.withAlpha(alpha * saturate(far * 3)),
      );
    }
    list
      ..inkCircle(Vector2.zero(), 4.2, _inks.gold.withAlpha(alpha))
      ..restore();
  }

  // The first run teaches walking by showing it. A thumb gets a ghost of the
  // brooch, and a keyboard gets four lettered tiles that press themselves.
  void _drawLesson(DrawList2D list) {
    final shown = _lesson.value;
    if (shown < 0.01) return;
    final (x, y, press) = _ghost(_lessonClock);
    if (touch) {
      final at = Vector2(_tall ? 0 : _w * 0.26, _h * 0.24);
      if (_brooch.value < 0.3) {
        _drawBrooch(list, at.x, at.y, shown * press, Vector2(x, y));
      }
      return;
    }
    final u = _u;
    final (cx, cy) = (_w * (_tall ? 0 : 0.27), _h * (_tall ? 0.42 : 0.2));
    for (final (i, (letter, dx, dy, down)) in [
      ('W', 0.0, -1.0, saturate(-y * 1.8)),
      ('A', -1.0, 0.0, saturate(-x * 1.8)),
      ('S', 0.0, 0.0, 0.0),
      ('D', 1.0, 0.0, saturate(x * 1.8)),
    ].indexed) {
      // They are stood up one after another, and knocked over the same way.
      final up = span(shown, i * 0.13, 0.6 + i * 0.13);
      if (up < 0.004) continue;
      final fall = (1 - up) * (1 - up);
      list
        ..save()
        ..translate(
          cx + (dx * 54 + (i.isEven ? 30 : -30) * fall) * u,
          cy + (dy * 54 + 210 * fall) * u,
        )
        ..scale(u)
        ..rotate((i.isEven ? 1.5 : -1.5) * (1 - up));
      final seen = saturate(up * 2.5);
      if (_frugal) list.scale(seen);
      _drawTile(list, letter, down * press, _frugal ? 1 : seen);
      list.restore();
    }
  }

  // A small illuminated block like the ones that open each watch. It sinks as
  // it is pressed and its ground takes the red.
  void _drawTile(DrawList2D list, String letter, double down, double alpha) {
    list
      ..drawCanvasPath(
        _tileBody,
        blend(_inks.ironGall, _inks.lampblack, 0.5).withAlpha(alpha),
      )
      ..save()
      ..translate(0, 6 * down)
      ..scale(0.5)
      ..drawCanvasPath(
        _tileFace,
        blend(_inks.ironGall, _inks.garnet, down).withAlpha(alpha),
      );
    if (_print.value < 0.96) {
      list.drawCanvasPath(
        _initialKnot.whole,
        blend(
          _inks.umber,
          blend(_inks.vermilion, _inks.vellum, 0.5),
          down,
        ).withAlpha(alpha),
        strokeWidth: 3 * (1 - saturate(_print.value)),
        cap: StrokeCap2D.round,
      );
    }
    list.drawCanvasPath(
      _initialFrame.whole,
      blend(_inks.umber, _inks.gold, 0.45 + 0.55 * down).withAlpha(alpha),
      strokeWidth: 3.2 * _bold,
    );
    type.write(
      list,
      letter,
      0,
      21,
      const Face.cut(1.1),
      68,
      _plain(blend(_inks.gold, _inks.vellum, 0.35).withAlpha(alpha)),
      still: down == 0,
    );
    list.restore();
  }

  static final CanvasPath _tileBody = CanvasPath()
    ..moveTo(-22, -20)
    ..lineTo(22, -20)
    ..lineTo(23, 30)
    ..lineTo(-23, 30)
    ..close();
  static final CanvasPath _tileFace = CanvasPath()
    ..moveTo(-44, -44)
    ..lineTo(44, -44)
    ..lineTo(44, 44)
    ..lineTo(-44, 44)
    ..close();

  // A track of prints on the stone that goes where the ghost pushes.
  void _drawSteps(DrawList2D list) {
    final shown = saturate(_lesson.value);
    if (shown < 0.01) return;
    final keeper = game.keeper;
    var (x, y) = (keeper.xAt(game.blend), keeper.yAt(game.blend));
    const steps = 26;
    final now = _lessonClock % 3.6;
    for (var i = 0; i < steps; i++) {
      final (gx, gy, press) = _ghost(3.6 * i / steps);
      x += gx * 0.3 * press;
      y += gy * 0.3 * press;
      if (i.isOdd) continue;
      // A print is wet as the ghost passes and dries behind it.
      final since = now - 3.6 * i / steps;
      final wet = span(since, 0, 0.2) * (1 - span(since, 0.8, 2));
      if (wet * press < 0.01) continue;
      final heading = math.atan2(gy, gx);
      final side = i % 4 == 0 ? 0.13 : -0.13;
      list
        ..save()
        ..translate(x - math.sin(heading) * side, y + math.cos(heading) * side)
        ..rotate(heading)
        ..inkOval(
          const Rect2D.fromLTRB(-0.13, -0.06, 0.13, 0.06),
          world.look.ink.lit.withAlpha(shown * wet * saturate(press)),
        )
        ..restore();
    }
  }

  // --- The title page ---

  static const double _titleSize = 190;
  static const double _capitalSize = _titleSize * 1.5;
  static const double _titleTall = _capitalSize * Hand.rise;
  static final double _titleWide =
      Hand.width(_word[0], _capitalSize) +
      _titleSpace +
      Hand.width(_word.substring(1), _titleSize);
  static const double _titleSpace = 42;

  /// How far the title is drawn in on a narrow view.
  double get _titleFit => math.min(1, 800 * _w / _h * 0.8 / _titleWide);

  // The word stands behind the keeper, so the lantern swings in front of it.
  // The capital is cut, gilded and dotted, and the rest is written after it.
  void _drawTitle(DrawList2D list) {
    final shown = saturate(_title.value);
    if (shown < 0.004) return;
    final fit = _titleFit;
    // Once the lantern hangs still the page takes its light from where it rests,
    // so the words can be kept.
    final rest = _frugal ? span(_titleAge, 2, 5) : 0.0;
    final home = world.onGlass(World.lanternRest) ?? _lamp;
    final lamp = _lampOnSign * (1 - rest) + home * (800 / _h * rest);
    // How brightly the lantern shows a place on the page.
    double near(double x, double y) {
      final (dx, dy) = (x * fit - lamp.x, y * fit - 190 - lamp.y);
      return math.exp(-(dx * dx + dy * dy) / (330 * 330)) * world.life;
    }

    final capital = Hand.glyph(_word[0])!;
    final left = -_titleWide / 2;
    final warm = near(left + 60, -60);
    list
      ..save()
      ..translate(0, -190)
      ..scale(fit)
      ..save()
      ..translate(left + 52, -62)
      ..scale(3.1)
      ..drawCanvasPath(
        _initialKnot.part(span(shown, 0.15, 0.95)),
        blend(
          blend(_inks.lampblack, _inks.garnet, 0.8),
          blend(_inks.garnet, _inks.vermilion, 0.6),
          warm,
        ),
        strokeWidth: 2.3 * _bold,
        cap: StrokeCap2D.round,
      )
      ..restore();
    final gold = blend(
      blend(_inks.umber, _inks.gold, 0.35),
      _gilt(0.2),
      0.25 + 0.75 * warm,
    );
    final cut = span(shown, 0, 0.75);
    final letter = capital.part(cut);
    list
      ..save()
      ..translate(left, 30)
      ..scale(_titleTall);
    if (cut > 0.004) {
      list
        ..translate(0.035, 0.035)
        ..drawCanvasPath(letter, _inks.lampblack)
        ..translate(-0.035, -0.035)
        ..drawCanvasPath(letter, gold);
    }
    _drawDots(
      list,
      capital,
      span(shown, 0.5, 1),
      blend(
        blend(_inks.lampblack, _inks.vermilion, 0.6),
        blend(_inks.vermilion, _inks.amber, 0.3),
        warm,
      ),
    );
    // Garnets set down its stave.
    final set = span(shown, 0.6, 1);
    if (set > 0.004) {
      final gems = CanvasPath();
      for (var i = 0; i < 5; i++) {
        final size = span(set, i * 0.14, 0.44 + i * 0.14);
        final (x, y) = (0.078, -0.26 - i * 0.135);
        gems
          ..moveTo(x, y - 0.052 * size)
          ..lineTo(x + 0.037 * size, y)
          ..lineTo(x, y + 0.052 * size)
          ..lineTo(x - 0.037 * size, y)
          ..close();
      }
      list.drawCanvasPath(
        gems,
        blend(
          _inks.garnet,
          _inks.vermilion,
          0.15 + 0.35 * warm * (0.5 + 0.5 * math.sin(world.swing.x * 6)),
        ),
      );
    }
    list.restore();
    type.write(
      list,
      _word.substring(1),
      left + Hand.width(_word[0], _capitalSize) + _titleSpace,
      0,
      const Face.cut(),
      _titleSize,
      (x, y) => blend(
        blend(_inks.ironGall, _inks.shadeBlue, 0.22),
        blend(_inks.vellum, _inks.gold, 0.22),
        0.4 + 0.6 * near(x + 50, -60),
      ),
      shown: span(shown, 0.2, 0.9),
      align: 0,
      still: rest == 1,
    );
    type.write(
      list,
      'leohtfæt, a vessel for light',
      _titleSize * 0.25,
      74,
      const Face.running(),
      _tall ? 56 : 44,
      (x, y) => blend(
        blend(_inks.umber, _inks.shadeBlue, 0.3),
        _inks.vellum,
        0.3 + 0.7 * near(x, y),
      ),
      shown: span(shown, 0.45, 1),
      still: rest == 1,
    );
    list.restore();
  }

  // The lantern in the sign's own units, whose view is 800 of them tall.
  Vector2 get _lampOnSign => _lamp..scale(800 / _h);

  // As the title goes, each letter drops embers.
  void _shedTitle() {
    final going = _title.target == 0;
    for (var i = 0; i < _word.length; i++) {
      if (!going) _shed[i] = _title.value < 0.5;
      if (!going || _shed[i] || _title.value > 0.92 - i * 0.09) continue;
      _shed[i] = true;
      final width = _titleWide * _titleFit;
      world.shed((i + 0.5) / _word.length - 0.5, 230, width);
    }
  }

  // A band of interlace that turns the corner of a page, a beast's head at
  // either end of it.
  static final Trace _corner = Trace(() {
    final (bend, far, half) = (34.0, 168.0, 7.0);
    final arc = bend * math.pi / 2;
    final long = 2 * (far - bend) + arc;
    return interlace(waves: 13, (along, aside) {
      final went = along * long;
      final out = half * aside;
      if (went < far - bend) return Vector2(out, far - went);
      if (went > far - bend + arc) {
        return Vector2(went - arc - far + 2 * bend, out);
      }
      final turn = (went - far + bend) / bend;
      final reach = bend - out;
      return Vector2(
        bend - math.cos(turn) * reach,
        bend - math.sin(turn) * reach,
      );
    });
  }());

  // [beasts] is the color of the heads.
  void _growCorner(
    DrawList2D list,
    double shown,
    Rgba ink,
    Rgba beasts,
    double width,
  ) {
    list.drawCanvasPath(
      _corner.part(span(shown, 0, 0.9)),
      ink,
      strokeWidth: width * (1 + 0.25 * saturate(_print.value)),
      cap: StrokeCap2D.round,
      join: StrokeJoin2D.round,
    );
    final head = 0.72 * Ease.outBack(span(shown, 0.6, 1));
    if (head < 0.01) return;
    for (final flip in const [false, true]) {
      list
        ..save()
        ..transform(
          flip ? 0 : 1,
          flip ? 1 : 0,
          flip ? 1 : 0,
          flip ? 0 : 1,
          0,
          0,
        )
        ..translate(168, 0)
        ..scale(head)
        ..drawCanvasPath(beastHead, beasts)
        ..restore();
    }
  }

  void _drawCorners(DrawList2D list, double shown) {
    final u = _u * (_tall ? 0.6 : 0.95);
    // A tall page has its candle and book where the lower corners would be.
    for (final (sx, sy) in [
      (1.0, 1.0),
      (-1.0, 1.0),
      if (!_tall) (1.0, -1.0),
      if (!_tall) (-1.0, -1.0),
    ]) {
      final x = -sx * (_w / 2 - insets.left - 24 * _u);
      final y = sy > 0 ? _top + 24 * _u : _bottom - 24 * _u;
      final ink = _seen(_inks.gold, x * 0.72, y * 0.72, least: 0.42);
      list
        ..save()
        ..translate(x, y)
        ..scale(sx * u, sy * u);
      _growCorner(list, span(shown, 0.1, 1), ink, ink, 3.4);
      list.restore();
    }
  }

  void _drawTitleFoot(DrawList2D list, double shown) {
    final u = _u;
    for (final (i, (control, says)) in [
      (_light, 'Light the lantern'),
      (_titleBook, 'Open the book'),
    ].indexed) {
      final box = control.place();
      final (lit, push) = (control.focus.value, control.push.value);
      final up = span(shown, 0.45 + i * 0.12, 0.88 + i * 0.12);
      if (up < 0.004) continue;
      final (x, y) = (box.center.x, box.center.y);
      list
        ..save()
        ..translate(x, y + 14 * u + 150 * u * (1 - up))
        ..scale(u * (1 + 0.1 * lit - 0.08 * push));
      if (i == 0) {
        _drawCandle(list, 0, 0, 26, 40, 5);
        _drawFlame(list, 0, -44, 52, saturate(up) * (0.42 + 0.58 * lit), 11);
      } else {
        _drawBook(list, lit);
      }
      list.restore();
      final ink = blend(_inks.ironGall, _inks.vermilion, saturate(lit));
      _drawSlip(list, says, x, y + 48 * u, 21 * u, ink, up);
    }
    if (game.best <= 0) return;
    _drawSlip(
      list,
      'The longest night so far, ${game.best} turned',
      0,
      _bottom - 21 * u,
      17 * u,
      _inks.ironGall,
      span(shown, 0.6, 1),
    );
  }

  // A bound book lying shut, its cover lifting as [lit] grows.
  void _drawBook(DrawList2D list, double lit) {
    final lift = 13 * lit;
    final cover = blend(
      blend(_inks.garnet, _inks.vermilion, 0.2 + 0.25 * saturate(lit)),
      _inks.lampblack,
      0.25 - 0.2 * saturate(lit),
    );
    CanvasPath board(double rise) => CanvasPath()
      ..moveTo(-30, -26)
      ..lineTo(28, -30 - rise)
      ..lineTo(32, 0 - rise)
      ..lineTo(-32, 6)
      ..close();
    list
      ..drawCanvasPath(
        CanvasPath()
          ..moveTo(-32, 6)
          ..lineTo(32, 0)
          ..lineTo(33, 11)
          ..lineTo(-30, 18)
          ..quadraticBezierTo(-39, 12, -32, 6)
          ..close(),
        blend(cover, _inks.lampblack, 0.45),
      )
      ..drawCanvasPath(
        CanvasPath()
          ..moveTo(-28, 5)
          ..lineTo(31, 0 - lift * 0.55)
          ..lineTo(31, 8)
          ..lineTo(-28, 14)
          ..close(),
        _inks.vellum,
      );
    for (var i = 0; i < 3; i++) {
      final k = (i + 1) / 4;
      list.inkLine(
        Vector2(-27, 5 + 9 * k),
        Vector2(31, -lift * 0.55 * (1 - k) + 8 * k),
        _inks.umber,
        width: 0.9 * _bold,
      );
    }
    list
      ..drawCanvasPath(board(lift), cover)
      ..drawCanvasPath(
        board(lift),
        blend(_inks.umber, _inks.gold, 0.4 + 0.6 * saturate(lit)),
        strokeWidth: 1.8 * _bold,
        join: StrokeJoin2D.round,
      )
      ..drawCanvasPath(
        CanvasPath()
          ..moveTo(-1, -23 - lift * 0.5)
          ..lineTo(9, -14 - lift * 0.6)
          ..lineTo(1, -4 - lift * 0.5)
          ..lineTo(-9, -12 - lift * 0.4)
          ..close(),
        _gilt(0.7),
      );
  }

  // --- The light gone out ---

  void _drawOver(DrawList2D list, double shown) {
    final u = _u;
    final voice = blend(_inks.vellum, _inks.gold, 0.12);
    final small = 26 * u;
    _say(
      list,
      'Gæð a wyrd swa hio scel',
      0,
      -184 * u,
      36 * u,
      _plain(voice),
      shown: span(shown, 0.4, 0.8),
    );
    _say(
      list,
      'Fate goes ever as she must',
      0,
      -148 * u,
      23 * u,
      _plain(blend(_inks.vellum, _inks.vermilion, 0.42)),
      shown: span(shown, 0.5, 0.9),
    );
    _drawRule(
      list,
      0,
      -124 * u,
      300 * u,
      span(shown, 0.25, 0.7),
      _inks.vermilion,
    );
    _drawLifted(list);
    for (final (i, words) in [
      _final == 1 ? 'nihtgenga, a night walker' : 'nihtgengan, night walkers',
      _watches == 1
          ? 'turned away in a single watch'
          : 'turned away in ${_count(_watches)} watches',
    ].indexed) {
      _say(
        list,
        words,
        0,
        (54 + 28 * i) * u,
        small,
        _plain(voice),
        shown: span(shown, 0.4 + 0.05 * i, 0.85),
      );
    }
    if (_best) {
      const cut = Face.cut(1.1);
      final wide = type.wide('The longest night yet', cut, 40 * u);
      type.write(
        list,
        'The longest night yet',
        0,
        130 * u,
        cut,
        40 * u,
        _plain(blend(_inks.vermilion, _inks.amber, 0.25)),
        shown: span(shown, 0.55, 0.95),
      );
      list
        ..save()
        ..translate(0, 143 * u)
        ..scale(wide / 240)
        ..drawCanvasPath(
          _flourish.part(span(shown, 0.65, 1)),
          _inks.gold,
          strokeWidth: 2.6 * _bold,
          cap: StrokeCap2D.round,
          join: StrokeJoin2D.round,
        )
        ..restore();
    } else {
      _say(
        list,
        'The longest night stands at ${game.best}',
        0,
        124 * u,
        22 * u,
        _plain(blend(_inks.vellum, _inks.vermilion, 0.42)),
        shown: span(shown, 0.55, 0.95),
      );
    }
    _drawEmber(list, span(shown, 0.6, 1));
    final corner = _overBook.place().center;
    final up = span(shown, 0.7, 1);
    list
      ..save()
      ..translate(corner.x, corner.y + 6 * u + 130 * u * (1 - up))
      ..scale(0.86 * u * (1 + 0.12 * _overBook.focus.value));
    _drawBook(list, _overBook.focus.value);
    list.restore();
    _say(
      list,
      'The book',
      corner.x,
      corner.y + 36 * u,
      20 * u,
      _plain(blend(voice, _inks.gold, _overBook.focus.value)),
      shown: up,
    );
  }

  static String _count(int n) => n < 10
      ? const [
          'no',
          'one',
          'two',
          'three',
          'four',
          'five',
          'six',
          'seven',
          'eight',
          'nine',
        ][n]
      : '$n';

  static final Trace _flourish = Trace(plait(-112, 4, 224, 5, waves: 9));

  // The tally comes up off the stone it was cut in and stands to face us.
  void _drawLifted(DrawList2D list) {
    if (_handed < 0.004) return;
    final t = _lift.value;
    final size = 168 * _u / _tallySize;
    final stands = [size, 0.0, 0.0, size, 0.0, 14 * _u];
    final pose = [
      for (var i = 0; i < 6; i++)
        _floorPose[i] + (stands[i] - _floorPose[i]) * t,
    ];
    list
      ..save()
      ..transform(pose[0], pose[1], pose[2], pose[3], pose[4], pose[5]);
    final ink = blend(
      blend(_inks.shadeBlue, _inks.vellum, 0.35),
      _gilt(0.5),
      t,
    );
    _epitaph.draw(list, _tallySize, ink.withAlpha(_handed));
    list.restore();
  }

  // The last ember in the lantern's dish. Breath brings the flame back.
  void _drawEmber(DrawList2D list, double shown) {
    if (shown < 0.004) return;
    final u = _u;
    final y = _overFoot;
    final (lit, push) = (_blow.focus.value, _blow.push.value);
    final breath = 0.5 + 0.5 * math.sin(_clock * 1.7);
    final heat = 0.45 + 0.25 * breath + 0.3 * lit;
    const wide = 30.0;
    list
      ..save()
      ..translate(0, y - 14 * u)
      ..scale(u * shown);
    if (_print.value < 0.5) {
      list
        ..save()
        ..scale((52 + 30 * heat) / 100)
        ..drawCircle(
          Vector2.zero(),
          100,
          Rgba(1, 1, 1, 0.5 * heat),
          gradient: _halo,
        )
        ..restore();
    }
    list
      ..inkOval(
        _box(0, 5, wide * 2, 15),
        blend(_inks.umber, _inks.lampblack, 0.5),
      )
      ..inkOval(_box(0, 3, wide * 1.6, 10), _inks.ironGall);
    for (final (i, (x, size)) in const [
      (-9.0, 5.0),
      (7.0, 6.0),
      (0.0, 7.5),
    ].indexed) {
      final glow = saturate(heat + 0.2 * math.sin(_clock * 2.6 + i * 2));
      list.inkOval(
        _box(x, 1, size * 2, size * 1.4),
        blend(_inks.vermilion, _inks.amber, glow),
      );
    }
    _drawFlame(list, 0, 0, 40, 0.5 * lit + 0.9 * push, 21);
    list.restore();
    _say(
      list,
      'Blow on the ember to begin again',
      0,
      y + 26 * u,
      22 * u,
      _plain(blend(blend(_inks.vellum, _inks.umber, 0.3), _inks.gold, lit)),
      shown: shown,
    );
  }

  // --- The shutter ---

  final _Shutter _iron = _Shutter();

  // Soot lies thicker on the leaves the further they are from the flame.
  static final List<CanvasGradient> _sooted = [
    for (final near in const [Rgba(0.15, 0.125, 0.14), Rgba(0.19, 0.155, 0.16)])
      CanvasGradient.radial(
        Vector2.zero(),
        820,
        [near, blend(Inks.lit.soot, near, 0.25), Inks.lit.lampblack],
        stops: const [0.12, 0.45, 1],
      ),
  ];

  // The shutter's leaves turn in around the lantern until only a hole is left,
  // and for the book they close it.
  void _drawIris(DrawList2D list) {
    final shut = _iris.value;
    final lamp = _lamp;
    final far =
        math.sqrt(
          math.pow(_w / 2 + lamp.x.abs(), 2) +
              math.pow(_h / 2 + lamp.y.abs(), 2),
        ) /
        math.cos(math.pi / _Shutter.count);
    final hole = 128 * _u;
    final open = shut <= 1
        ? hole + (far - hole) * (1 - shut)
        : hole * math.max(0.0, 1 - (shut - 1) / 0.17);
    _iron.forge(open, far, shut * 0.92, _u);
    final lit = 1 - saturate(_print.value);
    list
      ..save()
      ..translate(lamp.x, lamp.y);
    for (final (i, leaf) in _iron.leaves.indexed) {
      list.drawCanvasPath(
        leaf,
        blend(_inks.lampblack, _inks.soot, i.isEven ? 0.25 : 0.62),
      );
      if (lit < 0.01) continue;
      list.drawCanvasPath(leaf, Rgba(1, 1, 1, lit), gradient: _sooted[i % 2]);
    }
    list
      ..drawCanvasPath(_iron.scores, _inks.lampblack, strokeWidth: 2.4 * _u)
      ..drawCanvasPath(_iron.bevels, blend(_inks.soot, _inks.umber, 0.62))
      ..drawCanvasPath(_iron.rivets, blend(_inks.soot, _inks.umber, 0.42))
      ..drawCanvasPath(_iron.glints, blend(_inks.umber, _inks.gold, 0.3))
      ..drawCanvasPath(
        _iron.rim,
        blend(_inks.umber, _inks.gold, 0.7 * span(shut, 0.4, 0.9)),
        strokeWidth: 3.2 * _u,
        join: StrokeJoin2D.round,
      )
      ..restore();
    final written = span(shut, 0.72, 1) * (1 - span(_page.value, 0, 0.35));
    if (written < 0.004) return;
    _drawBeam(list, written, lamp, open);
    if (game.phase == Phase.playing) _drawMargins(list, written, lamp);
    for (final (i, (control, says)) in [
      (_resume, 'Open the shutter'),
      (_again, 'Begin the night again'),
      (_pauseBook, 'Turn to the book'),
    ].indexed) {
      _drawLine(list, control, says, i, span(written, i * 0.16, 0.6 + i * 0.2));
    }
  }

  // What the night has come to, scratched on the shutter beside the hole.
  void _drawMargins(DrawList2D list, double shown, Vector2 lamp) {
    final aside = _tall ? 0.0 : 330 * _u;
    final ink = blend(_inks.shadeBlue, _inks.vellum, 0.45);
    for (final (side, figure, note) in [
      (-1, '$_toldWatches', _toldWatches == 1 ? 'watch kept' : 'watches kept'),
      (
        1,
        '$_told',
        _told == 1 ? 'night walker turned' : 'night walkers turned',
      ),
    ]) {
      final x = lamp.x + side * (_tall ? 78 * _u : aside);
      final y = _tall ? lamp.y - 226 * _u : lamp.y + 10 * _u;
      type.write(
        list,
        figure,
        x,
        y,
        const Face.cut(),
        (76 * _u).roundToDouble(),
        _plain(blend(ink, _inks.gold, 0.5)),
        shown: shown,
      );
      _say(list, note, x, y + 30 * _u, 23 * _u, _plain(ink), shown: shown);
    }
  }

  // Light leans out of the hole to the line that has the focus. The shutter
  // behind it is one flat ink, so the beam is opaque and costs no blending.
  void _drawBeam(DrawList2D list, double shown, Vector2 lamp, double open) {
    final lean = _leaning.value * span(shown, 0.5, 1);
    if (lean < 0.02) return;
    final to = _lean.value;
    final (y, half) = (to.y + 24 * _u, 190 * _u * lean);
    final path = CanvasPath()
      ..moveTo(lamp.x - open * 0.5, lamp.y + open * 0.86)
      ..lineTo(lamp.x + open * 0.5, lamp.y + open * 0.86)
      ..lineTo(to.x + half, y - 22 * _u)
      ..quadraticBezierTo(to.x + half * 0.9, y + 8 * _u, to.x, y + 9 * _u)
      ..quadraticBezierTo(
        to.x - half * 0.9,
        y + 8 * _u,
        to.x - half,
        y - 22 * _u,
      )
      ..close();
    list.drawCanvasPath(path, blend(_inks.soot, _inks.umber, 0.36 * lean));
  }

  void _drawLine(
    DrawList2D list,
    Control control,
    String says,
    int i,
    double shown,
  ) {
    if (shown < 0.004) return;
    final u = _u;
    final (lit, push) = (saturate(control.focus.value), control.push.value);
    final cold = blend(_inks.shadeBlue, _inks.soot, 0.38);
    final ink = blend(cold, blend(_inks.vellum, _inks.gold, 0.25), lit);
    const face = Face.cut();
    final size = (37 * u).roundToDouble();
    final wide = type.wide(says, face, size) + 54 * u;
    final (x, y) = (-wide / 2, control.place().center.y);
    list
      ..save()
      ..translate(x + 18 * u, y)
      ..scale(u * shown * (1 + 0.14 * control.focus.value - 0.12 * push));
    switch (i) {
      case 0:
        // Two leaves of the shutter, parting over a flame.
        final gap = 3 + 6 * control.focus.value;
        _drawFlame(list, 0, 11, 21, lit, 31);
        for (final side in const [-1.0, 1.0]) {
          list.drawCanvasPath(
            CanvasPath()
              ..moveTo(side * gap, -14)
              ..quadraticBezierTo(side * (gap + 13), -12, side * (gap + 12), 0)
              ..quadraticBezierTo(side * (gap + 13), 12, side * gap, 14)
              ..close(),
            ink,
          );
        }
      case 1:
        // A moon that wanes back to new.
        final bite = 5 + 5 * control.focus.value;
        list.drawCanvasPath(
          CanvasPath()
            ..moveTo(4, -14)
            ..cubicTo(-18, -13, -18, 13, 4, 14)
            ..cubicTo(-14 + bite, 7, -14 + bite, -7, 4, -14)
            ..close(),
          ink,
        );
      case _:
        list
          ..scale(0.52)
          ..translate(0, 6);
        _drawBook(list, control.focus.value);
    }
    list.restore();
    type.write(
      list,
      says,
      x + 54 * u,
      y + 11 * u,
      face,
      size,
      _plain(ink),
      shown: shown,
      align: 0,
    );
  }

  // --- The book ---

  String _qualityCaption() => switch (settings.quality) {
    null => 'as the lantern judges',
    RenderQualityTier.low => 'one candle, low',
    RenderQualityTier.medium => 'two candles, medium',
    RenderQualityTier.high => 'three candles, high',
  };

  String _paceCaption() => switch (settings.frameRate) {
    null => 'as quick as it will go',
    30 => 'thirty, to spare the wax',
    _ => 'sixty, and steady',
  };

  String _voicesCaption() =>
      settings.sound ? 'the night is heard' : 'all is hushed';

  String _handCaption() => settings.haptics ? 'felt in the hand' : 'kept still';

  late CanvasPath _leaf;
  double _leafHalf = 0;
  double _leafTall = 0;

  // A leaf of vellum with a deckled edge.
  CanvasPath _pageShape() {
    if (_leafHalf == _pageHalf && _leafTall == _pageTall) return _leaf;
    _leafTall = _pageTall;
    _leafHalf = _pageHalf;
    final path = _leaf = CanvasPath();
    final (w, h) = (_pageHalf, _pageTall / 2);
    final points = <Vector2>[];
    void edge(Vector2 a, Vector2 b, int n, int salt) {
      final along = b - a;
      final out = Vector2(along.y, -along.x)..normalize();
      for (var i = 0; i < n; i++) {
        final bow = 3.4 * scatter(i, salt) - 1.7;
        points.add(a + along * (i / n) + out * bow);
      }
    }

    edge(Vector2(-w, -h), Vector2(w, -h), 17, 1);
    edge(Vector2(w, -h), Vector2(w, h), 23, 2);
    edge(Vector2(w, h), Vector2(-w, h), 17, 3);
    edge(Vector2(-w, h), Vector2(-w, -h), 5, 4);
    path.moveTo(points.first.x, points.first.y);
    for (final p in points.skip(1)) {
      path.lineTo(p.x, p.y);
    }
    path.close();
    return path;
  }

  // Old vellum browns toward its edges.
  static final CanvasGradient _aged = CanvasGradient.radial(
    Vector2(0, -60),
    440,
    const [
      Rgba(0.5, 0.33, 0.19, 0),
      Rgba(0.5, 0.33, 0.19, 0.08),
      Rgba(0.42, 0.26, 0.14, 0.62),
    ],
    stops: const [0, 0.5, 1],
  );

  // The settings are a page that turns over from its spine on the left.
  void _drawPage(DrawList2D list) {
    final u = _u;
    final turn = _page.value;
    final half = _pageHalf;
    list
      ..save()
      ..translate(-half * u, _pageY)
      // Foreshortened as it comes over, its free edge rising toward us.
      ..transform(
        u * turn,
        -0.32 * u * math.sin(math.pi * turn),
        0,
        // The first of it to show grows out of the middle of the spine.
        u * span(turn, 0, 0.14),
        half * u * turn,
        0,
      );
    final shade = 1 - span(turn, 0.3, 1);
    final skin = blend(_inks.vellum, _inks.umber, 0.75 * shade);
    list
      ..save()
      ..translate(7, 9)
      ..drawCanvasPath(_pageShape(), blend(_inks.umber, _inks.lampblack, 0.35))
      ..restore()
      ..drawCanvasPath(_pageShape(), skin);
    if (_print.value < 0.99) {
      list.drawCanvasPath(
        _pageShape(),
        Rgba(1, 1, 1, 1 - saturate(_print.value)),
        gradient: _aged,
      );
    }
    list.inkLine(
      Vector2(-half + 13, -_pageTall / 2 + 5),
      Vector2(-half + 13, _pageTall / 2 - 5),
      blend(skin, _inks.umber, 0.35),
      width: 2 * _bold,
    );
    final ink = _inks.ironGall;
    final wet = span(turn, 0.4, 0.95);
    type.write(
      list,
      'The keeper\u2019s book',
      0,
      -_pageTall / 2 + 68,
      const Face.cut(),
      math.min(50, (half * 2 - 104) / Hand.width('The keeper\u2019s book', 1)),
      _plain(ink),
      shown: wet,
    );
    list
      ..save()
      ..translate(0, -_pageTall / 2 + 86);
    _drawPageRule(list, wet);
    list.restore();
    // Beasts in the corners the hand has not filled.
    for (final (sx, sy) in const [
      (1.0, 1.0),
      (-1.0, 1.0),
      (1.0, -1.0),
      (-1.0, -1.0),
    ]) {
      list
        ..save()
        ..translate(-sx * (half - 27), -sy * (_pageTall / 2 - 21))
        ..scale(sx * 0.46, sy * 0.46);
      _growCorner(
        list,
        span(turn, 0.5, 1),
        _inks.verdigris,
        _inks.vermilion,
        4,
      );
      list.restore();
    }
    for (final y
        in _tall ? const [-72.0, 107.0, 203.0] : const [-62.0, 31.0, 123.0]) {
      _drawPageDivider(list, y, half - 58, span(turn, 0.55, 1));
    }
    for (final (i, (name, captions, control)) in [
      ('Quality', _qualityWords, _quality),
      ('Frame rate', _paceWords, _pace),
      ('Sound', _voicesWords, _voices),
      ('Vibration', _handWords, _hand),
    ].indexed) {
      final row = span(turn, 0.45 + i * 0.07, 0.9 + i * 0.03);
      final y = (_rowY(i) - _pageY) / u - 1.3 * _down(i);
      final x = -half + 60;
      type.write(
        list,
        name,
        x,
        y - 2,
        const Face.cut(1.1),
        35,
        _plain(_inks.vermilion),
        shown: row,
        align: 0,
      );
      // A new note is written over the old one as it dries out.
      for (final MapEntry(:key, :value) in _captions.entries) {
        if (!captions.contains(key)) continue;
        final said = span(value.value, value.target > 0 ? 0.35 : 0.5, 1);
        _say(
          list,
          key,
          x,
          y + 25,
          21,
          _plain(ink),
          shown: row * said,
          align: 0,
        );
      }
      _drawPointer(list, control, -half + 38, y + 1);
      if (row < 0.004) continue;
      // The narrow ones keep to the right, clear of their words.
      final aside = _tall && i > 1 ? half - 110 : _deviceX / u;
      list
        ..save()
        ..translate(aside, y + 2.3 * _down(i));
      switch (i) {
        case 0:
          _drawCandles(list, row);
        case 1:
          _drawMeasure(list, row);
        case 2:
          _drawLyre(list, row);
        case _:
          _drawSeal(list, row);
      }
      list.restore();
    }
    _drawRibbon(list, wet);
    list.restore();
  }

  static const Set<String> _qualityWords = {
    'as the lantern judges', 'one candle, low', 'two candles, medium', //
    'three candles, high',
  };
  static const Set<String> _paceWords = {
    'as quick as it will go',
    'thirty, to spare the wax',
    'sixty, and steady', //
  };
  static const Set<String> _voicesWords = {
    'the night is heard',
    'all is hushed',
  };
  static const Set<String> _handWords = {'felt in the hand', 'kept still'};

  // A hair of ink between two settings, swelling at its middle.
  void _drawPageDivider(DrawList2D list, double y, double half, double shown) {
    final reach = half * shown;
    if (reach < 1) return;
    list.drawCanvasPath(
      CanvasPath()
        ..moveTo(-reach, y)
        ..quadraticBezierTo(0, y - 2.6 * _bold, reach, y)
        ..quadraticBezierTo(0, y + 2.6 * _bold, -reach, y)
        ..close(),
      blend(_inks.umber, _inks.vellum, 0.35),
    );
  }

  void _drawPageRule(DrawList2D list, double shown) {
    if (shown < 0.004) return;
    list.drawCanvasPath(
      _flourish.part(shown),
      _inks.vermilion,
      strokeWidth: 2 * _bold,
      cap: StrokeCap2D.round,
      join: StrokeJoin2D.round,
    );
  }

  // An aestel, the jeweled pointer a reader follows the line with, lies in the
  // margin of the row that has the focus.
  void _drawPointer(DrawList2D list, Control control, double x, double y) {
    final lit = saturate(control.focus.value);
    if (lit < 0.01) return;
    final nudge = math.sin(_clock * 3.2) * 1.6;
    list
      ..save()
      ..translate(x - 16 * (1 - lit) + nudge - 5 * control.push.value, y - 10)
      ..scale(lit)
      ..inkLine(
        Vector2(4, 0),
        Vector2(17, 0),
        _inks.umber,
        width: 2.4 * _bold,
        cap: StrokeCap2D.round,
      )
      ..drawCanvasPath(_jewel, _inks.gold)
      ..drawCanvasPath(
        _jewel,
        _inks.ironGall,
        strokeWidth: 1.4 * _bold,
        join: StrokeJoin2D.round,
      )
      ..inkOval(_box(-8, 0, 9, 7), _inks.garnet)
      ..restore();
  }

  static final CanvasPath _jewel = CanvasPath()
    ..moveTo(7, 0)
    ..cubicTo(1, -3, -2, -9, -9, -9)
    ..cubicTo(-19, -8, -19, 8, -9, 9)
    ..cubicTo(-2, 9, 1, 3, 7, 0)
    ..close();

  // One, two or three candles of rising height, and beside them the lantern
  // that will choose for you.
  void _drawCandles(DrawList2D list, double shown) {
    final ink = _inks.ironGall;
    final awake = _judge.value;
    list
      ..save()
      ..translate(-96, 26)
      ..scale(1.35 * shown * (1 + 0.06 * awake))
      ..inkCircle(Vector2(0, -34), 6, ink, strokeWidth: 1.8)
      ..save()
      ..translate(0, -14)
      ..drawCanvasPath(_hood, ink)
      ..drawCanvasPath(
        _glass,
        blend(blend(_inks.vellum, _inks.umber, 0.35), _inks.amber, awake),
      );
    // Its eye is open when the choice is left to it.
    final lid = 6.5 * saturate(awake) + 0.4;
    list
      ..drawCanvasPath(
        CanvasPath()
          ..moveTo(-8, 14)
          ..quadraticBezierTo(0, 14 - lid * 1.6, 8, 14)
          ..quadraticBezierTo(0, 14 + lid * 1.6, -8, 14)
          ..close(),
        blend(_inks.vellum, ink, 1 - saturate(awake * 3)),
      )
      ..drawCanvasPath(
        CanvasPath()
          ..moveTo(-8, 14)
          ..quadraticBezierTo(0, 14 - lid * 1.6, 8, 14)
          ..quadraticBezierTo(0, 14 + lid * 1.6, -8, 14)
          ..close(),
        ink,
        strokeWidth: 1.3 * _bold,
        join: StrokeJoin2D.round,
      )
      ..inkCircle(Vector2(0, 14), 2.6 * saturate(awake), ink)
      ..drawCanvasPath(_glass, ink, strokeWidth: 2)
      ..inkLine(
        Vector2(-14, 27),
        Vector2(14, 27),
        ink,
        width: 3 * _bold,
        cap: StrokeCap2D.round,
      )
      ..restore()
      ..restore();
    for (var i = 0; i < 3; i++) {
      final x = i * 64 - 32.0;
      final tall = 22.0 + i * 15;
      final lit = _candles[i].value;
      _drawCandle(
        list,
        x,
        34,
        17,
        tall * shown,
        i + 8,
        wax: blend(
          blend(_inks.vellum, _inks.umber, 0.42),
          blend(_inks.vermilion, _inks.umber, 0.15),
          saturate(lit),
        ),
      );
      _drawFlame(list, x, 34 - tall * shown - 3, 33, lit * shown, 41 + i);
    }
  }

  // A ruler cut with three marks, and a brass marker that is moved along it.
  void _drawMeasure(DrawList2D list, double shown) {
    final ink = _inks.ironGall;
    final reach = 104 * shown;
    list.drawCanvasPath(
      CanvasPath()
        ..moveTo(-reach, -5)
        ..lineTo(reach, -7)
        ..lineTo(reach, 7)
        ..lineTo(-reach, 6)
        ..close(),
      blend(_inks.umber, _inks.vellum, 0.2),
    );
    for (var i = 0; i <= 16; i++) {
      final x = (i - 8) * 10.5;
      if (x.abs() > reach - 6) continue;
      list.inkLine(
        Vector2(x, -5),
        Vector2(x, i % 8 == 0 ? 5 : (i.isEven ? 1 : -1)),
        ink,
        width: i % 8 == 0 ? 2.2 : 1,
      );
    }
    for (final (i, mark) in const ['free', '30', '60'].indexed) {
      final near = saturate(1 - (_marker.value - i).abs());
      type.write(
        list,
        mark,
        (i - 1) * 84,
        33,
        const Face.cut(1.15),
        25,
        _plain(blend(blend(_inks.umber, ink, 0.3), _inks.vermilion, near)),
        shown: shown,
      );
    }
    // Leans into the way it is going.
    list
      ..save()
      ..translate((_marker.value - 1) * 84, -4)
      ..scale(shown)
      ..rotate(_marker.velocity * 0.03)
      ..drawCanvasPath(_brass, _inks.gold)
      ..drawCanvasPath(
        _brass,
        ink,
        strokeWidth: 1.8 * _bold,
        join: StrokeJoin2D.round,
      )
      ..inkCircle(Vector2(0, -19), 3.4, ink)
      ..restore();
  }

  static final CanvasPath _brass = CanvasPath()
    ..moveTo(0, 5)
    ..lineTo(-10, -11)
    ..cubicTo(-15, -30, 15, -30, 10, -11)
    ..close();

  // A lyre laid on its side. Strung, its strings run straight and shiver when
  // they are struck. Slackened, they hang and its gold goes dull.
  void _drawLyre(DrawList2D list, double shown) {
    final taut = _taut.value;
    final lit = saturate(taut);
    final ink = _inks.ironGall;
    final wood = blend(
      blend(_inks.umber, _inks.vellum, 0.28),
      blend(blend(_inks.umber, _inks.amber, 0.3), _inks.vellum, 0.14),
      lit,
    );
    final gilt = blend(blend(_inks.umber, _inks.vellum, 0.45), _inks.gold, lit);
    final strings = CanvasPath();
    for (var i = 0; i < _strings; i++) {
      final off = i - (_strings - 1) / 2;
      final (from, to) = (off * 2.8, off * 5.4);
      // The stroke reaches one string after another.
      final since = _strummed - 0.07 - i * 0.045;
      final ring = since <= 0
          ? 0.0
          : 4.2 * math.exp(-3.4 * since) * math.sin(since * (46 + 5 * i));
      // The upper ones have further to fall.
      final sag = (11 - 2.2 * i + 2 * scatter(i, 6)) * (1 - taut);
      strings
        ..moveTo(_tail, from)
        ..lineTo(_bridge, from * 1.3);
      for (var k = 1; k <= 14; k++) {
        final along = k / 14;
        final belly = math.sin(math.pi * along);
        strings.lineTo(
          _bridge + (_pegs - _bridge) * along,
          from * 1.3 + (to - from * 1.3) * along + belly * (sag + ring),
        );
      }
    }
    list
      ..save()
      ..rotate(-0.05 * lit)
      ..scale(shown * (1 + 0.1 * _voices.push.value))
      ..drawCanvasPath(
        _lyrePegs,
        ink,
        strokeWidth: 2.6 * _bold,
        cap: StrokeCap2D.round,
      )
      ..drawCanvasPath(_lyreFrame, wood)
      ..drawCanvasPath(
        _lyreFrame,
        ink,
        strokeWidth: 1.8 * _bold,
        join: StrokeJoin2D.round,
      )
      ..drawCanvasPath(
        strings,
        ink,
        strokeWidth: 1.3 * _bold,
        join: StrokeJoin2D.round,
      )
      ..inkLine(
        Vector2(_bridge, -9),
        Vector2(_bridge, 9),
        gilt,
        width: 4.4,
        cap: StrokeCap2D.round,
      )
      ..drawCanvasPath(_lyreMounts, gilt)
      ..drawCanvasPath(_lyreMounts, ink, strokeWidth: 1.2 * _bold)
      ..drawCanvasPath(
        _lyreGarnets,
        blend(blend(_inks.garnet, _inks.umber, 0.6), _inks.garnet, lit),
      )
      ..restore();
  }

  static const int _strings = 5;
  static const double _tail = -67, _bridge = -46, _pegs = 64;

  // A long sound box, whose far half is open between two arms and a yoke.
  static final CanvasPath _lyreFrame = CanvasPath()
    ..moveTo(-62, -20)
    ..cubicTo(-30, -24, 0, -20, 20, -19)
    ..cubicTo(40, -18, 52, -24, 64, -22)
    ..cubicTo(78, -18, 78, 18, 64, 22)
    ..cubicTo(52, 24, 40, 18, 20, 19)
    ..cubicTo(0, 20, -30, 24, -62, 20)
    ..cubicTo(-78, 16, -78, -16, -62, -20)
    ..close()
    ..moveTo(-16, -6)
    ..cubicTo(-22, -4, -22, 4, -16, 6)
    ..cubicTo(-10, 14, 2, 13, 14, 12)
    ..cubicTo(28, 11, 38, 15, 49, 15)
    ..cubicTo(57, 14, 57, -14, 49, -15)
    ..cubicTo(38, -15, 28, -11, 14, -12)
    ..cubicTo(2, -13, -10, -14, -16, -6)
    ..close();

  // A roundel where each arm meets the yoke, as on the lyres of kings.
  static final CanvasPath _lyreMounts = CanvasPath()
    ..addCircle(57, -18, 5.4)
    ..addCircle(57, 18, 5.4);
  static final CanvasPath _lyreGarnets = CanvasPath()
    ..addCircle(57, -18, 2.3)
    ..addCircle(57, 18, 2.3);
  // The pins the strings are wound on, which stand out past the yoke.
  static final CanvasPath _lyrePegs = () {
    final path = CanvasPath();
    for (var i = 0; i < _strings; i++) {
      final y = (i - (_strings - 1) / 2) * 5.8;
      path
        ..moveTo(70, y)
        ..lineTo(81, y * 1.12);
    }
    return path;
  }();

  // A wax seal, whole when the hand is to feel the game and snapped when not.
  void _drawSeal(DrawList2D list, double shown) {
    final whole = _seal.value;
    final apart = 1 - whole;
    final wax = blend(
      blend(_inks.vermilion, _inks.umber, 0.45),
      _inks.vermilion,
      whole,
    );
    final press = 1 + 0.12 * _hand.push.value;
    for (final side in const [-1.0, 1.0]) {
      list
        ..save()
        ..translate(side * 12 * apart, 4 * apart * side)
        ..rotate(side * 0.26 * apart)
        ..scale(shown * press)
        ..drawCanvasPath(side < 0 ? _sealLeft : _sealRight, wax)
        ..drawCanvasPath(
          side < 0 ? _stampLeft : _stampRight,
          blend(wax, _inks.lampblack, 0.42),
          strokeWidth: 2.6 * _bold,
          cap: StrokeCap2D.round,
          join: StrokeJoin2D.round,
        )
        ..restore();
    }
  }

  static final CanvasPath _sealLeft = _halfSeal(-1);
  static final CanvasPath _sealRight = _halfSeal(1);
  static final CanvasPath _stampLeft = _halfStamp(-1);
  static final CanvasPath _stampRight = _halfStamp(1);

  // Half a blob of wax. Both halves share the crack down the middle.
  static CanvasPath _halfSeal(double side) {
    const crack = [
      (0.0, -37.0),
      (5.0, -20.0),
      (-4.0, -6.0),
      (5.0, 9.0),
      (-3.0, 22.0),
      (0.0, 37.0),
    ];
    final path = CanvasPath()..moveTo(crack.first.$1, crack.first.$2);
    for (final (x, y) in crack.skip(1)) {
      path.lineTo(x, y);
    }
    for (var i = 1; i < 40; i++) {
      final angle = math.pi / 2 - side * math.pi * i / 40;
      final r =
          37 +
          math.sin(i * math.pi / 40) *
              (3.4 * math.sin(i * 0.62 + side) + 2 * math.sin(i * 0.27));
      path.lineTo(math.cos(angle) * r, math.sin(angle) * r);
    }
    return path..close();
  }

  // Half a ring and half a bell.
  static CanvasPath _halfStamp(double side) => CanvasPath()
    ..addArc(
      const Rect2D.fromLTRB(-28, -28, 28, 28),
      -math.pi / 2 + side * 0.25,
      side * (math.pi - 0.5),
    )
    ..moveTo(side * 5, -15)
    ..cubicTo(side * 11, -12, side * 9, 2, side * 15, 10)
    ..lineTo(side * 5, 10)
    ..moveTo(side * 6, 16)
    ..lineTo(side * 9, 15);

  // The bookmark hangs out of the foot of the page. Pulling it shuts the book.
  void _drawRibbon(DrawList2D list, double shown) {
    if (shown < 0.004) return;
    final (lit, push) = (_ribbon.focus.value, _ribbon.push.value);
    final y = _pageTall / 2 - 40;
    final wave = math.sin(_clock * 1.6) * 2;
    final drop = (44 + 7 * lit + 9 * push) * shown;
    final red = blend(
      blend(_inks.vermilion, _inks.lampblack, 0.24),
      _inks.vermilion,
      saturate(lit),
    );
    list.drawCanvasPath(
      CanvasPath()
        ..moveTo(-88, y)
        ..lineTo(88, y)
        ..quadraticBezierTo(92 + wave, y + drop * 0.5, 88 + wave, y + drop + 8)
        ..quadraticBezierTo(44, y + drop + 2, wave, y + drop - 6)
        ..quadraticBezierTo(-44, y + drop + 2, -88 + wave, y + drop + 8)
        ..quadraticBezierTo(-84 + wave, y + drop * 0.5, -88, y)
        ..close(),
      red,
    );
    _say(
      list,
      'Close the book',
      wave * 0.4,
      y + drop * 0.62,
      24,
      _plain(blend(_inks.vellum, _inks.gold, saturate(lit) * 0.6)),
      shown: shown,
      still: false,
    );
  }

  // A drop of wax that lands where something was pressed, spreads and dries.
  static const double _blotDry = 0.75;

  void _drawBlot(DrawList2D list) {
    if (_blotAge > _blotDry) return;
    final land = Ease.outBack(_blotAge / 0.2);
    final dry = 1 - Ease.inQuad((_blotAge - 0.2) / 0.55);
    final size = 15 * _u * land * dry;
    if (size < 0.2) return;
    final path = CanvasPath();
    for (var i = 0; i <= 18; i++) {
      final angle = i * math.pi / 9;
      final r = size * (0.82 + 0.42 * scatter(i % 18, _blotSeed));
      final (x, y) = (
        _blotAt.x + math.cos(angle) * r,
        _blotAt.y + math.sin(angle) * r,
      );
      i == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
    }
    list.drawCanvasPath(path..close(), _inks.vermilion);
    for (var i = 0; i < 6; i++) {
      final angle = scatter(i, _blotSeed + 9) * math.pi * 2;
      final away = size * (1.5 + 1.3 * scatter(i, _blotSeed + 4));
      list.inkCircle(
        _blotAt + Vector2(math.cos(angle), math.sin(angle)) * away,
        size * (0.1 + 0.16 * scatter(i, _blotSeed + 2)),
        _inks.vermilion,
      );
    }
  }
}

/// The shutter's iron leaves around a hole at the origin, worked out again
/// only when they move.
class _Shutter {
  static const int count = 8;

  final List<CanvasPath> leaves = [
    for (var i = 0; i < count; i++) CanvasPath(),
  ];

  /// Lines scored into each leaf along its inner edge.
  final CanvasPath scores = CanvasPath();

  /// Edges filed down where they face the light.
  final CanvasPath bevels = CanvasPath();
  final CanvasPath rivets = CanvasPath();
  final CanvasPath glints = CanvasPath();
  final CanvasPath rim = CanvasPath();
  Object? _pose;

  /// Sets the leaves with the hole's corners [open] away, turned by [twist].
  /// They reach past [far], and [u] is the size their work is done at.
  void forge(double open, double far, double twist, double u) {
    final pose = (open, far, twist, u);
    if (pose == _pose) return;
    _pose = pose;
    for (final path in [...leaves, scores, bevels, rivets, glints, rim]) {
      path.reset();
    }
    Vector2 at(double radius, double angle) =>
        Vector2(math.cos(angle) * radius, math.sin(angle) * radius);
    void plate(CanvasPath path, List<Vector2> corners) {
      path.moveTo(corners[0].x, corners[0].y);
      for (final corner in corners.skip(1)) {
        path.lineTo(corner.x, corner.y);
      }
      path.close();
    }

    for (var i = 0; i < count; i++) {
      final from = i * 2 * math.pi / count + twist;
      final to = from + 2 * math.pi / count;
      final (a, b) = (at(open, from), at(open, to));
      final (c, d) = (at(far * 2.2, to + 0.5), at(far * 2.2, from + 0.5));
      plate(leaves[i], [a, b, c, d]);
      final along = (d - a)..normalize();
      final aside = Vector2(-along.y, along.x);
      final over = (b - a)..normalize();
      final out = Vector2(over.y, -over.x);
      // The light runs out along the seam, and lies along the hole's edge.
      plate(bevels, [a, a + aside * (5 * u), a + along * (460 * u)]);
      plate(bevels, [a, b, b + out * (7 * u), a + out * (7 * u)]);
      for (final gap in [17 * u, 22 * u]) {
        final (p, q) = (a + out * gap, b + out * gap);
        scores
          ..moveTo(p.x, p.y)
          ..lineTo(q.x, q.y);
      }
      for (var k = 0; k < 7; k++) {
        final rivet = a + along * ((52 + 66 * k) * u) + aside * (19 * u);
        final glint = rivet - rivet.normalized() * (1.3 * u);
        rivets.addCircle(rivet.x, rivet.y, 4.2 * u);
        glints.addCircle(glint.x, glint.y, 1.7 * u);
      }
      i == 0 ? rim.moveTo(a.x, a.y) : rim.lineTo(a.x, a.y);
    }
    rim.close();
  }
}
