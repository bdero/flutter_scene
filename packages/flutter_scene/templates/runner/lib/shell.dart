import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/canvas.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart' show RenderQualityTier;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:vector_math/vector_math.dart' hide Colors;

import 'game.dart';
import 'interface.dart';
import 'world.dart';

/// Where settings and scores are kept. Tests hand in a map.
abstract interface class Store {
  Future<Map<String, Object?>> load();
  Future<void> save(String key, Object value);
}

class PreferencesStore implements Store {
  @override
  Future<Map<String, Object?>> load() async {
    final saved = await SharedPreferences.getInstance();
    return {for (final key in saved.getKeys()) key: saved.get(key)};
  }

  @override
  Future<void> save(String key, Object value) async {
    final saved = await SharedPreferences.getInstance();
    await switch (value) {
      final bool on => saved.setBool(key, on),
      final int number => saved.setInt(key, number),
      final double number => saved.setDouble(key, number),
      _ => saved.setString(key, '$value'),
    };
  }
}

/// What the player chose and achieved. Everything has a default, so the game
/// never waits for storage and never breaks without it.
class Settings extends ChangeNotifier {
  Settings(this._store);

  final Store _store;

  /// Null leaves the choice to the engine's governor.
  RenderQualityTier? quality;

  /// Frames per second to hold to, or null for every refresh.
  int? frameRate;
  bool sound = true;
  bool haptics = true;
  bool knowsSides = false, knowsJump = false;
  int bestScore = 0;
  double bestDistance = 0;

  /// Whether what was saved has been read, or could not be.
  bool loaded = false;

  Future<void> load() async {
    try {
      final saved = await _store.load();
      quality = RenderQualityTier.values.asNameMap()[saved['quality']];
      frameRate = switch (saved['frameRate']) {
        final int rate when rate > 0 => rate,
        _ => null,
      };
      sound = saved['sound'] as bool? ?? sound;
      haptics = saved['haptics'] as bool? ?? haptics;
      knowsSides = saved['knowsSides'] as bool? ?? knowsSides;
      knowsJump = saved['knowsJump'] as bool? ?? knowsJump;
      // A run may have ended while the storage was still opening.
      bestScore = math.max(bestScore, saved['bestScore'] as int? ?? 0);
      bestDistance = math.max(
        bestDistance,
        (saved['bestDistance'] as num? ?? 0).toDouble(),
      );
    } catch (error) {
      debugPrint('Settings could not be read. $error');
    }
    loaded = true;
    notifyListeners();
  }

  /// Applies [change] and saves whatever it touched.
  void update(void Function(Settings settings) change) {
    final before = _values;
    change(this);
    _values.forEach((key, value) {
      if (value != before[key]) unawaited(_save(key, value));
    });
    notifyListeners();
  }

  Map<String, Object> get _values => {
    'quality': quality?.name ?? 'auto',
    'frameRate': frameRate ?? 0,
    'sound': sound,
    'haptics': haptics,
    'knowsSides': knowsSides,
    'knowsJump': knowsJump,
    'bestScore': bestScore,
    'bestDistance': bestDistance,
  };

  Future<void> _save(String key, Object value) async {
    try {
      await _store.save(key, value);
    } catch (error) {
      debugPrint('$key could not be saved. $error');
    }
  }
}

enum Menu { none, pause, settings }

/// What a run came to, kept for its ticket while the next one begins.
typedef Journey = ({
  double distance,
  int shards,
  int streak,
  int score,
  int best,
  bool newBest,
  String hour,
});

/// Everything drawn over the canyon, and what it answers to.
///
/// The counter pod hangs from the top edge during a run and prints the ticket
/// at its end. The pause menu is a chain of road signs, and the settings are a
/// dashboard. Each piece rides a spring of its own, so one called back halfway
/// turns around from where it is.
class Shell {
  Shell(this.world, this.settings, {required this.onChanged}) {
    Control sign(String name, void Function() onPress) =>
        Control(name, onPress: () => _press(onPress));
    _medal = sign('Settings, pause or title', _pressMedal);
    _go = sign('Keep running', back);
    _tune = sign('Settings', () => open(Menu.settings));
    _home = sign('Back to the start', quit);
    _done = sign('Done', back);
    _tuner = _choice(
      'Picture quality',
      const [null, ...RenderQualityTier.values],
      () => settings.quality,
      (tier) => settings.quality = tier,
      (tier) => tier?.name ?? 'auto',
    );
    _knob = _choice(
      'Frame rate',
      _rates,
      () => settings.frameRate,
      (rate) => settings.frameRate = rate,
      (rate) => '${rate ?? 'auto'}',
    );
    Control rocker(
      String name,
      bool Function() read,
      void Function(bool on) write,
    ) => _choice(
      name,
      const [false, true],
      read,
      write,
      (on) => on ? 'on' : 'off',
    );
    _sound = rocker('Sound', () => settings.sound, (on) => settings.sound = on);
    _buzz = rocker(
      'Vibration',
      () => settings.haptics,
      (on) => settings.haptics = on,
    );
  }

  static const List<int?> _rates = [null, 60, 30];
  static const List<String> _stations = ['Auto', 'Low', 'Medium', 'High'];

  final World world;
  final Settings settings;

  /// Called when a different set of controls is up, or one changed its value.
  final void Function() onChanged;

  /// The part of the view that notches and system bars cover.
  EdgeInsets safe = EdgeInsets.zero;

  Menu menu = Menu.none;
  double _clock = 0, _phaseTime = 0, _wipe = 1, _flagTime = 9;

  /// What happens once the bands of the wipe have shut.
  void Function()? _next;
  Phase _phase = Phase.title;
  Journey? _journey;
  String _flagText = '';
  bool _flagBest = false;
  void Function()? _flagNext;
  int _focused = 0;
  bool _focusShown = false;
  Control? _held;

  late final Control _medal, _go, _tune, _home, _done;
  late final Control _tuner, _knob, _sound, _buzz;
  late final Set<Control> _all = {
    ...[_medal, _go, _tune, _home, _done, _tuner, _knob, _sound, _buzz],
  };
  final SignPainter _p = SignPainter();

  static Spring _spring(double response, double ratio) =>
      Spring.withResponse(response: response, dampingRatio: ratio);

  // How far each piece has come in, 0 to 1.
  final Spring _pod = _spring(0.5, 0.62), _medalIn = _spring(0.5, 0.6);
  final Spring _signs = _spring(0.62, 0.62), _board = _spring(0.55, 0.72);
  final Spring _flag = _spring(0.42, 0.55), _again = _spring(0.5, 0.6);
  final Spring _dim = _spring(0.5, 1), _tear = _spring(0.45, 0.55);

  // Mechanisms.
  final Spring _podX = _spring(0.5, 0.85), _face = _spring(0.5, 0.7);
  final Spring _needle = _spring(0.4, 0.35), _count = _spring(0.24, 0.6);
  final Spring _jewel = _spring(0.34, 0.3), _flagSwing = _spring(0.9, 0.16);
  final Spring _jolt = _spring(0.22, 0.25), _float = _spring(0.95, 0.2);
  final Spring _tunerAt = _spring(0.42, 0.5), _knobAt = _spring(0.34, 0.45);
  final Spring _soundAt = _spring(0.2, 0.55), _buzzAt = _spring(0.2, 0.55);
  final List<Spring> _lamps = [for (var i = 0; i < 3; i++) _spring(0.3, 1)];
  final List<Spring> _sway = [
    for (var i = 0; i < 4; i++) _spring(0.8 + 0.1 * i, 0.16 + 0.08 * i),
  ];
  double _drop = 0, _ticketTime = 0, _odometer = 0, _rewind = 0, _night = 0;

  SundownRun get _run => world.run;
  double get _w => world.viewSize.width;
  double get _h => world.viewSize.height;
  bool get _narrow => _w < 600;

  /// Whether the dashboard has room for its controls in one row.
  bool get _wide => _w >= 680;

  /// What can be pressed now, in the order the keyboard walks it.
  List<Control> get controls => switch (menu) {
    Menu.pause => [_go, _tune, _home],
    Menu.settings =>
      _wide
          ? [_tuner, _knob, _sound, _buzz, _done]
          : [_tuner, _sound, _buzz, _knob, _done],
    Menu.none => [_medal],
  };

  /// Seconds since the current phase began, not counting pauses.
  double get phaseTime => _phaseTime;

  // --- Moving between screens ---

  void open(Menu next) {
    if (next == menu) return;
    // The signs dip before they are pulled up.
    if (menu == Menu.pause) _signs.impulse(1.6);
    if (next == Menu.pause) _sway.first.impulse(world.calm ? 0 : 1.1);
    menu = next;
    _focused = 0;
    _focusShown = next != Menu.none;
    _held = null;
    onChanged();
  }

  /// Closes what is open, or pauses the run.
  void back() {
    if (menu == Menu.none && _run.phase == Phase.over) return quit();
    final pause = _run.phase == Phase.playing && menu != Menu.pause;
    open(pause ? Menu.pause : Menu.none);
  }

  void quit() {
    _cut(world.showTitle);
    open(Menu.none);
  }

  void begin({int? seed}) {
    void start() => world.start(seed: seed);
    _run.phase == Phase.over ? _cut(start) : start();
  }

  // Makes a jump to another place behind bands of dusk.
  void _cut(void Function() jump) {
    if (_next != null) return;
    if (world.calm) return jump();
    _next = jump;
    _wipe = 0;
  }

  /// Whether the canyon holds still.
  bool get freezes =>
      menu != Menu.none || _next != null && _run.phase == Phase.playing;

  void _pressMedal() => switch (_run.phase) {
    Phase.title => open(Menu.settings),
    Phase.playing => open(Menu.pause),
    Phase.over => quit(),
  };

  void _press(void Function() act) {
    if (settings.haptics) HapticFeedback.selectionClick();
    act();
  }

  // A control that walks through [values], by step, by press or by drag.
  Control _choice<T>(
    String name,
    List<T> values,
    T Function() read,
    void Function(T value) write,
    String Function(T value) say,
  ) {
    void set(int index) {
      final value = values[index], was = values.indexOf(read());
      if (index == was) return;
      _press(() => settings.update((_) => write(value)));
      _float.impulse(world.calm ? 0 : 1.6 * (index - was).sign);
      onChanged();
    }

    return Control(
      name,
      value: () => say(read()),
      onPress: () => set((values.indexOf(read()) + 1) % values.length),
      onStep: (by) =>
          set((values.indexOf(read()) + by).clamp(0, values.length - 1)),
      onDrag: (across) =>
          set((across * values.length).floor().clamp(0, values.length - 1)),
    );
  }

  // --- Input ---

  Control? _under(Offset at) => controls
      .where((control) => control.bounds.containsPoint(at.dx, at.dy))
      .firstOrNull;

  /// Points at whatever is under a mouse, and returns whether it can be
  /// pressed.
  bool hover(Offset at) {
    final control = _under(at);
    if (control != null) {
      _focused = controls.indexOf(control);
      _focusShown = true;
    } else if (menu == Menu.none) {
      _focusShown = false;
    }
    return control != null;
  }

  /// Returns whether the interface took the touch.
  bool pointerDown(Offset at) {
    _held = _under(at);
    if (_held != null) hover(at);
    pointerMove(at);
    return _held != null || menu != Menu.none;
  }

  void pointerMove(Offset at) {
    if (_held != _tuner) return;
    final bounds = _tuner.bounds;
    _tuner.onDrag!((at.dx - bounds.left) / bounds.width);
  }

  void pointerUp(Offset at) {
    final held = _held;
    _held = null;
    if (held == null || held == _tuner || _under(at) != held) return;
    // The knob turns back when it is pressed on its left.
    final left = at.dx < held.bounds.left + held.bounds.width * 0.32;
    held == _knob && left ? held.onStep!(-1) : held.onPress!();
    // A finger leaves nothing pointed at.
    if (menu == Menu.none) _focusShown = false;
  }

  /// Walks and works the controls. Returns whether the key was used.
  bool key(LogicalKeyboardKey key) {
    final all = controls;
    void walk(int by) {
      _focused = _focusShown ? (_focused + by) % all.length : 0;
      _focusShown = true;
    }

    if (key == LogicalKeyboardKey.tab) {
      walk(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      return true;
    }
    final focused = _focusShown ? all[_focused] : null;
    final enter =
        key == LogicalKeyboardKey.enter || key == LogicalKeyboardKey.space;
    if (enter && focused != null) {
      focused.press.impulse(14);
      focused.onPress!();
      return true;
    }
    if (menu == Menu.none) return false;
    final step = switch (key) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.keyA => -1,
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.keyD => 1,
      _ => 0,
    };
    if (step != 0) {
      focused?.onStep == null ? walk(step) : focused!.onStep!(step);
    }
    if (key == LogicalKeyboardKey.arrowUp || key == LogicalKeyboardKey.keyW) {
      walk(-1);
    }
    if (key == LogicalKeyboardKey.arrowDown || key == LogicalKeyboardKey.keyS) {
      walk(1);
    }
    return true;
  }

  // --- Time ---

  void notice(Moment moment) {
    if (moment == Moment.crash) {
      _journey = (
        distance: _run.distance,
        shards: _run.shards,
        streak: _run.longestStreak,
        score: _run.score,
        best: _run.bestScore,
        newBest: _run.newBest,
        hour: world.hour.name,
      );
      _drop = _ticketTime = 0;
      _tear.snap(0);
    }
    if (moment != Moment.milestone && moment != Moment.best) return;
    final meters = (_run.distance / 100).round() * 100;
    // One that is still hanging goes back up first.
    _flagNext = () {
      _flagTime = 0;
      _flagBest = moment == Moment.best;
      _flagText = _flagBest ? 'New best!' : '$meters m';
      _flagSwing.impulse(world.calm ? 0 : 1.6);
    };
  }

  void update(double dt) {
    _clock += dt;
    final phase = _run.phase, playing = phase == Phase.playing;
    final over = phase == Phase.over;
    if (phase != _phase) {
      // A new run lets go of the ticket.
      if (!over && _journey != null) _drop = 1e-6;
      _phase = phase;
      _phaseTime = 0;
      onChanged();
    }
    final clear = menu == Menu.none && _next == null;
    if (clear) {
      _phaseTime += dt;
      _flagTime += dt;
    }
    final t = _phaseTime, before = _ticketTime;
    if (over) _ticketTime += dt;
    // The drums wind back when a new run starts from an old distance.
    final there = _run.reached;
    if ((there - _odometer).abs() > 5) _rewind += _odometer - there;
    _odometer = there;
    _rewind = damp(_rewind, 0, 0.09, dt);
    _night = _clock == dt
        ? world.hour.night
        : damp(_night, world.hour.night, 0.15, dt);
    world.shine = damp(world.shine, world.fidelity.printed ? 0 : 1, 0.12, dt);
    // The stamps shake the paper as they land.
    for (final hit in [_punchAt, _stampAt, if (_run.newBest) _bestAt]) {
      if (before < hit && _ticketTime >= hit) _jolt.impulse(26);
    }
    if (_drop > 0) _drop += dt;
    if (_drop > 1) {
      _journey = null;
      _drop = 0;
    }
    if (_next != null) {
      _wipe += dt / 0.3;
      if (_wipe >= 1) {
        _next!();
        _next = null;
        _wipe = 0;
      }
    } else {
      _wipe = math.min(1, _wipe + dt / 0.55);
    }
    if (_flagNext != null && _flag.value < 0.01) {
      _flagNext!();
      _flagNext = null;
    }

    double when(bool shown) => shown ? 1 : 0;
    _pod.target = when(
      clear && (playing && t > 0.35 || over && t < _tearAt + 0.1),
    );
    final medal = playing ? t > 0.6 : (over ? t > _tearAt + 0.3 : t > 2.6);
    _medalIn.target = when(clear && medal);
    _face.target = phase.index.toDouble();
    _signs.target = when(menu == Menu.pause);
    _board.target = when(menu == Menu.settings);
    _flag.target = when(
      clear && playing && _flagNext == null && _flagTime < 1.9,
    );
    _again.target = when(clear && over && t > _bestAt + 0.1);
    _dim.target = clear ? (over && t > 0.7 ? 0.42 : 0) : 0.5;
    if (_ticketTime > _tearAt) _tear.target = 1;

    final centered = !_narrow || over;
    _podX.target = centered ? _w / 2 : safe.left + 8 + 190 * _podScale;
    // Out of sight it is already where it will come in.
    if (_pod.value < 0.01) _podX.snap(_podX.target);

    final landed = (_run.shards - _flying.length).toDouble();
    if (landed > _count.target) _jewel.impulse(16);
    _count.target = landed;
    _needle.target = math.min(1, _run.streak / 12);
    final quality = settings.quality;
    _tunerAt.target = quality == null ? 0 : quality.index + 1;
    _knobAt.target = _rates.indexOf(settings.frameRate) - 1;
    _soundAt.target = when(settings.sound);
    _buzzAt.target = when(settings.haptics);
    // The compass leans with the dashboard's own motion.
    _float.target = world.calm ? 0 : _board.velocity * -0.04;
    for (final (i, lamp) in _lamps.indexed) {
      lamp.target = when(world.fidelity.tier.index == i);
    }
    for (var i = 0; i < _sway.length; i++) {
      final idle = world.calm ? 0.0 : 0.008 * math.sin(_clock * 1.1 - i * 0.6);
      _sway[i].target = i == 0 ? idle : _sway[i - 1].value * 0.6 + idle;
    }
    for (final spring in [
      ...[_pod, _medalIn, _signs, _board, _flag, _again, _dim, _tear],
      ...[_podX, _face, _needle, _count, _jewel, _flagSwing, _jolt, _float],
      ...[_tunerAt, _knobAt, _soundAt, _buzzAt, ..._lamps, ..._sway],
    ]) {
      spring.update(dt);
      // The last of the way is too short to see, and moving would keep
      // anything drawn with it from being reused.
      if (spring.isSettled(epsilon: 1e-4)) spring.snap(spring.target);
    }
    final up = controls;
    for (final control in _all) {
      final index = up.indexOf(control);
      control.update(
        dt,
        focused: _focusShown && index == _focused,
        held: control == _held,
      );
    }
    world.showOverlay(shown: _showing);
  }

  bool get _wiping => _wipe < 1 || _next != null;

  /// Whether anything here would draw.
  bool get _showing =>
      _wiping ||
      _journey != null && _ticketTime >= _printFrom ||
      [
        ...[_again, _pod, _medalIn, _signs, _board],
        if (world.shine >= 0.01) _dim,
      ].any((spring) => spring.value > 0.004) ||
      _flying.isNotEmpty;

  // --- Drawing, in logical pixels from the top left of the view ---

  void draw(DrawList2D list) {
    final plain = world.fidelity.plain;
    _p
      ..list = list
      ..time = world.calm ? 0 : _clock
      // Kept pixels last as long as their colors, so the evening comes in steps
      // too small to see.
      ..night = plain ? (_night * 64).round() / 64 : _night
      ..plain = plain
      ..shine = world.shine < 0.01 ? 0 : world.shine;
    final wiping = _wiping;
    if (wiping) {
      _drawSparks();
      _drawWipe();
    }
    // The flat look keeps to opaque shapes, so it goes without a veil.
    if (!_p.flat && _dim.value > 0.004) {
      list.drawRect(
        Rect2D.fromLTWH(0, 0, _w, _h),
        _p.paint(Enamel.plum, _dim.value * _p.shine),
      );
    }
    if (_journey != null) _drawTicket(_journey!);
    if (_again.value > 0.004) _drawAgain();
    if (_pod.value > 0.004) {
      _drawFlag();
      _drawPod();
    }
    if (!wiping) _drawSparks();
    if (_medalIn.value > 0.004) _drawMedal();
    if (_signs.value > 0.004) _drawSigns();
    if (_board.value > 0.004) _drawBoard();
  }

  // Bands that shut over a cut and open again, like the slits in the sun.
  void _drawWipe() {
    const dawn = Color(0xFFFFB56B), dusk = Color(0xFF7A3357);
    final height = _h / 9;
    for (var i = 0; i < 9; i++) {
      final part = Ease.inOutCubic((_wipe - i * 0.045) / 0.6);
      final shut = _next == null ? 1 - part : part;
      if (shut <= 0) continue;
      final top = _next == null ? 0.0 : height * (1 - shut);
      final Color(:r, :g, :b) = Color.lerp(dawn, dusk, i / 8)!;
      _p.list.drawRect(
        Rect2D.fromLTWH(0, i * height + top, _w, height * shut + 0.5),
        Rgba(r, g, b),
      );
    }
  }

  // --- The counter pod ---

  double get _podScale => math.min(1, (_w - 78) / 380);
  static final Outline _podShape = Outline(const [
    (-190, -90, 1),
    (190, -90, 1),
    (184, 62, 34),
    (118, 90, 34),
    (-118, 90, 34),
    (-184, 62, 34),
  ]);

  Vector2 get _podAt =>
      Vector2(_podX.value, safe.top - 150 * _podScale * (1 - _pod.value));

  void _onPod(void Function() draw) => _p.at(_podAt.x, _podAt.y, () {
    _p.list.scale(_podScale);
    draw();
  });

  void _drawPod() => _onPod(() {
    final p = _p;
    p
      ..still(
        _drawPodFace,
        settled:
            _pod.isSettled(epsilon: 1e-4) && _podX.isSettled(epsilon: 1e-4),
        // Only what hangs into the view.
        bounds: Rect2D.fromLTRB(-196, -safe.top / _podScale, 196, 100),
      )
      ..drums(
        math.max(0, _odometer + _rewind),
        4,
        -6,
        44,
        40,
        50,
        last: Enamel.mustard,
      )
      ..drums(
        math.max(0, _count.value),
        3,
        144,
        44,
        18,
        28,
        drum: Enamel.plum,
        ink: Enamel.cream,
      );
    _drawTachometer(-138, 43);
    _drawGem(100, 44, 11 * (1 + _jewel.value * 0.5), _jewel.value * 0.9);
  });

  void _drawPodFace() => _p
    ..at(0, 5, () => _p.fill(_podShape.path, _p.paint(Enamel.plum)))
    ..fill(
      _podShape.path,
      _p.paint(Enamel.teal),
      gradient: _p.gloss(Enamel.teal, 0, 92),
    )
    ..stroke(_podShape.inset(6).path, _p.paint(Enamel.cream), 2.4)
    ..bolt(-104, 14)
    ..bolt(90, 14)
    ..disc(-138, 43, 36, _p.paint(Enamel.cream))
    ..disc(-138, 43, 33, _p.paint(Enamel.plum));

  static final Outline _gem = Outline.regular(4, 1, 0.06);
  static final CanvasPath _facet = CanvasPath()
    ..moveTo(0, -1)
    ..lineTo(0, 1)
    ..lineTo(-1, 0)
    ..close();

  void _drawGem(double x, double y, double size, double turn) =>
      _p.at(x, y, turn: turn, () {
        _p.list.scale(math.max(0.01, size));
        _p
          ..fill(_gem.path, _p.light(Enamel.mustard))
          ..fill(_facet, _p.light(Enamel.amber));
      });

  // The streak as a rev counter. Its bulbs light as the needle passes them.
  void _drawTachometer(double x, double y) {
    const sweep = 1.5 * math.pi, from = -0.75 * math.pi;
    final value = _needle.value;
    final hot = smoothstep(0.86, 1, value);
    _p.ring(
      x,
      y,
      31,
      from + sweep * 0.77 - math.pi / 2,
      sweep * 0.23,
      _p.light(Enamel.tomato),
      3.4,
    );
    for (var i = 0; i < 12; i++) {
      final angle = from + sweep * i / 11;
      final chase = 0.5 + 0.5 * math.sin(_p.time * 22 - i * 1.6);
      final lit = smoothstep(i - 0.2, i + 0.8, value * 12);
      final on = lit * (1 - hot * 0.6 * chase);
      _p.bulb(x + math.sin(angle) * 24, y - math.cos(angle) * 24, 2.7, on);
    }
    final shiver = hot * 0.03 * math.sin(_p.time * 60);
    final at = math.max(-0.03, value) + shiver;
    _p.needle(x, y, 19, from + sweep * at, Enamel.tomato);
  }

  static const double _flight = 0.55;

  // Shards that were taken and have not reached the counter.
  Iterable<Shard> get _flying => _run.track.where(
    (shard) => shard.taken && _run.time - shard.takenAt < _flight,
  );

  void _drawSparks() {
    final goal = _podAt + Vector2(100, 44) * _podScale;
    for (final shard in _flying) {
      final t = (_run.time - shard.takenAt) / _flight;
      final at = shard.position;
      final from = world.camera.worldToScreen(
        Vector3(at.x, at.y, -_run.viewDistance),
        Size2D(_w, _h),
      );
      if (from == null) continue;
      final bow = from + Vector2(at.x < 0 ? -130 : 130, -40);
      Vector2 along(double t) {
        final s = Ease.inOutQuad(t);
        return from * ((1 - s) * (1 - s)) +
            bow * (2 * s * (1 - s)) +
            goal * (s * s);
      }

      for (var i = 4; i > 0; i--) {
        final spot = along(math.max(0, t - i * 0.035));
        _p.disc(spot.x, spot.y, 5 - i.toDouble(), _p.light(Enamel.amber));
      }
      final spot = along(t);
      _drawGem(spot.x, spot.y, 12 * math.min(1, t * 6), t * 7);
    }
  }

  static final Outline _flagShape = Outline.box(128, 42, 7);

  // A shingle on two chains that drops from under the pod.
  void _drawFlag() {
    if (_flag.value < 0.004) return;
    _onPod(
      () => _p.at(0, 78, turn: _flagSwing.value * 0.16, () {
        final y = 34 - 74 * (1 - _flag.value);
        for (final x in const [-44.0, 44.0]) {
          _p.chain(x, -10, y - 16);
        }
        _p.at(0, y, () {
          final color = _flagBest ? Enamel.mustard : Enamel.cream;
          final ink = _flagBest ? Enamel.tomato : Enamel.teal;
          _p
            ..plate(_flagShape, color, border: ink, margin: 5, stripe: 2)
            ..letter(Face.solid, _flagText, 0, 0, 21, _p.paint(ink));
          if (_flagBest) _p.marquee(_flagShape, 15, 3, speed: 2.4);
        });
      }),
    );
  }

  // --- The sign in the corner ---

  static final Outline _octagon = Outline.regular(8, 28, 2, flat: true);
  static final Outline _round = Outline.regular(12, 27, 14);
  static final Outline _tile = Outline.box(48, 46, 9);

  // One sign with a face for each place in the game. It flips on its chain.
  void _drawMedal() {
    final x = _w - safe.right - 42;
    final y = safe.top + 46 - 110 * (1 - _medalIn.value);
    _medal.bounds = Rect2D.fromLTWH(x - 30, safe.top + 16, 60, 60);
    final face = _face.value.round().clamp(0, 2);
    final flip = math.cos((_face.value - face) * math.pi);
    final size = 1 + 0.1 * _medal.focus.value - 0.12 * _medal.press.value;
    final turn = world.calm ? 0.0 : 0.03 * math.sin(_clock * 1.7);
    _p
      ..chain(x, y - 80, y - 24)
      ..at(x, y, turn: turn + 0.12 * _medal.press.value, () {
        _p.list.scale(size * math.max(0.03, flip), size);
        final cream = _p.paint(Enamel.cream), ink = _p.paint(Enamel.plum);
        final shape = [_round, _octagon, _tile][face];
        const colors = [Enamel.teal, Enamel.tomato, Enamel.mustard];
        _p.plate(shape, colors[face], thick: 4, margin: 3.5, stripe: 2);
        switch (face) {
          case 0:
            _p.gear(0, 0, 27, cream, _p.paint(Enamel.teal));
          case 1:
            _p.letter(Face.solid, 'Stop', 0, 0.5, 15.5, cream);
          default:
            _p.house(0, 0.5, 25, ink, _p.paint(Enamel.mustard));
        }
        _p.marquee(shape, 15, 2.6, alpha: saturate(_medal.focus.value));
      });
  }

  // --- The rest stop ---

  static final List<Outline> _signShapes = [
    Outline.box(324, 92, 12),
    Outline.box(344, 78, 12),
    Outline.box(300, 64, 10),
    Outline.box(270, 64, 10),
  ];

  // Four signs, each hung from the one above, so a push at the top runs down
  // the chain.
  void _drawSigns() {
    const gap = 20.0, tall = 92 + 78 + 64 + 64 + gap * 3;
    final scale = [1.12, (_w - 46) / 344, (_h - 70) / tall].reduce(math.min);
    final top = (_h - tall * scale) / 2;
    final away = (top + (tall + 40) * scale) * (1 - _signs.value);
    var at = Vector2(_w / 2, top - gap * scale - away);
    final controls = [null, _go, _tune, _home];
    for (final (i, shape) in _signShapes.indexed) {
      final angle = _sway[i].value;
      final (right, foot, _) = shape.corners[2];
      final height = foot * 2, hook = right * 0.72;
      final control = controls[i];
      final focus = control?.focus.value ?? 0;
      final press = control?.press.value ?? 0;
      _p.at(at.x, at.y, turn: angle, () {
        _p.list.scale(scale);
        for (final x in [-hook, hook]) {
          _p.chain(x, i == 0 ? -at.y / scale - 60 : -5, gap + 4);
        }
        _p.at(0, gap + foot, turn: press * 0.02, () {
          _p.list.scale(1 + 0.035 * focus - 0.05 * press);
          _drawSign(i, shape);
          for (final x in [-hook, hook]) {
            _p.bolt(x, 13 - foot);
          }
          _p.marquee(shape, 21, 4.6, alpha: saturate(focus));
        });
      });
      final down = Vector2(-math.sin(angle), math.cos(angle)) * scale;
      final middle = at + down * (gap + foot);
      control?.bounds = Rect2D.fromLTWH(
        middle.x - right * scale,
        middle.y - foot * scale,
        right * 2 * scale,
        height * scale,
      );
      at = at + down * (gap + height);
    }
  }

  void _drawSign(int index, Outline shape) {
    final p = _p;
    final cream = p.paint(Enamel.cream), plum = p.paint(Enamel.plum);
    switch (index) {
      case 0:
        final meters = _run.distance.floor();
        p
          ..plate(shape, Enamel.plum, border: Enamel.mustard)
          ..signage('Rest stop', 26, -12, 35, line: Enamel.mustard)
          ..letter(
            Face.quiet,
            '$meters meters down the road',
            26,
            24,
            20,
            cream,
          )
          ..at(-122, 24, () => p.setting(24));
      case 1:
        p
          ..plate(shape, Enamel.teal)
          ..laneArrow(-134, 0, 36, cream, 0)
          ..letter(Face.solid, 'Keep running', 22, 1, 28, cream);
      case 2:
        p
          ..plate(shape, Enamel.mustard, border: Enamel.plum)
          ..gear(-110, 0, 32, plum, p.paint(Enamel.mustard))
          ..letter(Face.solid, 'Settings', 20, 1, 26, plum);
      default:
        p
          ..plate(shape, Enamel.cream, border: Enamel.tomato)
          ..house(-98, 1, 30, p.paint(Enamel.tomato), cream)
          ..letter(Face.road, 'Back to the start', 20, 1, 29, plum);
    }
  }

  // --- The dashboard ---

  static final Outline _wideBoard = Outline(const [
    (-446, 66, 80),
    (-298, 0, 120),
    (298, 0, 120),
    (446, 66, 80),
    (462, 460, 1),
    (-462, 460, 1),
  ]);
  static final Outline _tallBoard = Outline(const [
    (-192, 46, 60),
    (-110, 0, 70),
    (110, 0, 70),
    (192, 46, 60),
    (196, 760, 1),
    (-196, 760, 1),
  ]);

  // Thread along the padded cowl.
  final Map<Outline, CanvasPath> _threads = {};
  CanvasPath _stitches(Outline shape) =>
      _threads[shape] ??= CanvasPath()
        ..addDashed(shape.inset(8).path, const [8, 5]);

  void _drawBoard() {
    final wide = _wide;
    final height = wide ? 252.0 : 545.0;
    final scale = [
      wide ? 1.2 : 1.1,
      _w / (wide ? 886 : 372),
      (_h - 20) / (height + 50),
    ].reduce(math.min);
    final shape = wide ? _wideBoard : _tallBoard;
    final rest = _h - safe.bottom - height * scale;
    final top = rest + (height * scale + safe.bottom + 90) * (1 - _board.value);
    final p = _p;
    void control(
      Control control,
      (double, double) at,
      (double, double) half,
      void Function() draw,
    ) {
      final (x, y) = at;
      final (across, down) = half;
      control.bounds = Rect2D.fromLTWH(
        _w / 2 + (x - across) * scale,
        rest + (y - down) * scale,
        across * 2 * scale,
        down * 2 * scale,
      );
      p.at(x, y, draw);
    }

    final still = _board.isSettled(epsilon: 1e-4);
    void legend(String text, double x, double y) =>
        p.still(() => _drawLegend(text, x, y), settled: still);

    p.at(_w / 2, top, () {
      p.list.scale(scale);
      final face = shape.inset(17);
      p.at(wide ? 284 : 104, wide ? -30 : -26, _drawCompass);
      p
        ..fill(shape.path, p.paint(Enamel.plum))
        ..fill(
          face.path,
          p.paint(Enamel.teal),
          gradient: p.gloss(Enamel.teal, 12, height + 40),
        )
        ..stroke(_stitches(shape), p.paint(Enamel.rose), 1.8)
        ..stroke(face.inset(6).path, p.paint(Enamel.cream), 2.6)
        ..stroke(face.inset(11).path, p.paint(Enamel.mustard), 1.2)
        ..at(0, wide ? 52 : 54, () {
          p.still(() => _drawBadge(wide ? 298 : 0), settled: still);
        });
      control(_tuner, wide ? (-238, 144) : (0, 138), (158, 46), _drawTuner);
      control(_knob, wide ? (14, 150) : (-84, 446), (62, 58), _drawKnob);
      for (final (rocker, at, name, x) in [
        (_sound, _soundAt, 'Sound', wide ? 138.0 : -84.0),
        (_buzz, _buzzAt, 'Vibration', wide ? 244.0 : 84.0),
      ]) {
        control(rocker, (x, wide ? 146 : 284), (44, 52), () {
          _drawRocker(rocker, at.value);
        });
        legend(name, x, wide ? 217 : 356);
      }
      control(_done, wide ? (358, 156) : (84, 446), (44, 44), _drawDone);
      legend('Picture quality', wide ? -238 : 0, wide ? 217 : 208);
      legend('Frame rate', wide ? 14 : -84, wide ? 217 : 514);
    });
  }

  static final Outline _badge = Outline(const [
    (-98, -17, 6),
    (98, -17, 6),
    (112, 0, 4),
    (98, 17, 6),
    (-98, 17, 6),
    (-112, 0, 4),
  ]);

  // The maker's badge between two rows of speaker slots.
  void _drawBadge(double reach) {
    final p = _p;
    for (final side in const [-1.0, 1.0]) {
      for (var i = 0; i < 3; i++) {
        final from = 126.0 + i * 5, y = i * 9.0 - 9;
        final to = reach - 12 + i * 12;
        if (to < from + 12) continue;
        p
          ..line(
            side * from,
            y + 1.6,
            side * to,
            y + 1.6,
            p.paint(Enamel.rose),
            3,
          )
          ..line(side * from, y, side * to, y, p.paint(Enamel.plum), 3.6);
      }
    }
    p
      ..plate(
        _badge,
        Enamel.mustard,
        border: Enamel.plum,
        thick: 3,
        margin: 3.5,
        stripe: 1.4,
      )
      ..letter(Face.solid, 'Settings', 0, 0.5, 23, p.paint(Enamel.plum))
      ..bolt(-97, 0, 2.6)
      ..bolt(97, 0, 2.6);
  }

  // An engraved legend screwed on under its control.
  void _drawLegend(String text, double x, double y) => _p.at(x, y, () {
    final p = _p;
    final half = Lettering.width(Face.road, text, 20) / 2 + 20;
    p
      ..box(-half, -12.4, half * 2, 27, p.paint(Enamel.rose), 5)
      ..box(-half, -14, half * 2, 27, p.paint(Enamel.plum), 5)
      ..disc(9 - half, -0.5, 2.2, p.paint(Enamel.rose))
      ..disc(half - 9, -0.5, 2.2, p.paint(Enamel.rose))
      // Lit from behind, so it stays bright at night.
      ..letter(Face.road, text, 0, -0.5, 20, p.light(Enamel.cream));
  });

  static final CanvasPath _globe = CanvasPath()..addCircle(0, 0, 26);
  static final CanvasPath _rim = CanvasPath()..addCircle(0, 0, 30.25);
  static final CanvasPath _bead = CanvasPath()..addCircle(0, 0, 27.25);

  // The shine on the glass as a shape, since a translucent stroke costs the
  // view a depth buffer too.
  static final CanvasPath _glint = CanvasPath()
    ..arcTo(const Rect2D.fromLTRB(-22.3, -22.3, 22.3, 22.3), -2.7, 0.9)
    ..arcTo(const Rect2D.fromLTRB(-19.7, -19.7, 19.7, 19.7), -1.8, -0.9)
    ..close();

  // A compass ball on the cowl. Its card floats, so it swings after every
  // jolt and never quite rests.
  void _drawCompass() {
    final p = _p, list = _p.list;
    final idle = world.calm ? 0.0 : 1.0;
    final tilt = _float.value * 0.5 + idle * 0.05 * math.sin(_clock * 1.3);
    final heading =
        _float.value * 0.8 +
        idle * (0.3 * math.sin(_clock * 0.42) + 0.12 * math.sin(_clock * 1.1));
    p
      ..box(-24, 18, 48, 22, p.paint(Enamel.plum), 6)
      ..disc(0, 0, 32, p.paint(Enamel.plum))
      ..disc(0, 0, 28.5, p.paint(Enamel.cream));
    // The rim painted over it trims the card where no clip does. A clip would
    // cost the whole view a depth buffer.
    list.save();
    if (!p.plain) list.clipCanvasPath(_globe);
    p
      ..disc(0, 0, 27, p.paint(p.blend(Enamel.teal, Enamel.plum, 0.7)))
      ..at(0, 3, turn: tilt, () {
        final reach = p.plain ? 27.0 : 34.0;
        p.box(-reach, -11, reach * 2, 22, p.light(Enamel.amber));
        for (var i = 0; i < 16; i++) {
          final angle = heading + i * math.pi / 8;
          final near = math.cos(angle);
          if (near < 0.12) continue;
          final x = math.sin(angle) * 26;
          final ink = p.paint(i == 0 ? Enamel.tomato : Enamel.plum);
          if (i % 4 != 0) {
            p.line(x, 4, x, 9, ink, 1.6 * near);
            continue;
          }
          p.at(x, 0, () {
            list.scale(near, 1);
            p.letter(Face.solid, 'NESW'[i ~/ 4], 0, 0, 17, ink);
          });
        }
      });
    list.restore();
    if (p.plain) {
      p
        ..stroke(_rim, p.paint(Enamel.plum), 3.5)
        ..stroke(_bead, p.paint(Enamel.cream), 2.5);
    }
    p.line(0, -24, 0, -8, p.light(Enamel.tomato), 2);
    p.plain
        ? p.fill(_glint, p.paint(Enamel.cream, 0.75))
        : p.ring(0, 0, 21, -2.7, 0.9, p.paint(Enamel.cream, 0.75), 2.6);
  }

  static final Outline _tunerShape = Outline.box(312, 88, 16);

  // A radio face behind dark glass. The needle slides to a station along a
  // lit band, and a lamp over a station shows which tier is playing, since
  // Auto picks one by itself.
  void _drawTuner() {
    final p = _p;
    const left = -156.0, step = 312 / 4;
    final needle = left + step * (_tunerAt.value + 0.5);
    p
      ..at(0, 3, () => p.fill(_tunerShape.path, p.paint(Enamel.plum)))
      ..fill(
        _tunerShape.path,
        p.paint(Enamel.cream),
        gradient: p.gloss(Enamel.cream, -44, 44),
      )
      ..fill(_tunerShape.inset(5).path, p.paint(Enamel.plum));
    // Light spills along the band from behind the needle.
    final dim = p.blend(Enamel.plum, Enamel.mustard, 0.4);
    const band = Rect2D.fromLTRB(-149, -15, 149, 15);
    p.list.drawRect(
      band,
      p.light(dim),
      gradient: CanvasGradient.linear(
        Vector2(needle - 120, 0),
        Vector2(needle + 120, 0),
        [p.light(dim), p.light(Enamel.amber), p.light(dim)],
      ),
    );
    final print = p.light(Enamel.amber);
    for (var i = 0; i <= 28; i++) {
      final x = left + 16 + i * 10;
      final long = i % 7 == 3;
      p.line(x, 19, x, long ? 27 : 23, print, long ? 2 : 1.2);
    }
    for (final (i, mark) in const ['54', '70', '100', '160'].indexed) {
      p.letter(Face.quiet, mark, left + step * (i + 0.5) + 14, 30, 13, print);
    }
    for (final (i, station) in _stations.indexed) {
      // The names are cut out of the light, or lit where it does not reach.
      final near = saturate(1 - (_tunerAt.value - i).abs());
      final ink = p.blend(Enamel.cream, Enamel.plum, near * 1.4);
      final x = left + step * (i + 0.5);
      p.letter(Face.road, station, x, 0, 23 + 2 * near, p.light(ink));
      if (i > 0) p.bulb(x, -27, 4, _lamps[i - 1].value);
    }
    if (!p.flat) {
      p.box(needle - 6, -37, 12, 74, p.light(Enamel.tomato, 0.25), 6);
    }
    p
      ..line(needle, -36, needle, 36, p.light(Enamel.tomato), 3)
      ..marquee(_tunerShape, 21, 4.6, alpha: saturate(_tuner.focus.value));
  }

  void _drawKnob() {
    final p = _p;
    final cream = p.paint(Enamel.cream), plum = p.paint(Enamel.plum);
    const notch = 0.95;
    for (final (i, mark) in const ['Auto', '60', '30'].indexed) {
      final angle = (i - 1) * notch;
      final near = saturate(1 - (_knobAt.value - (i - 1)).abs());
      final x = math.sin(angle), y = -math.cos(angle);
      p
        ..line(x * 37, y * 37, x * 43, y * 43, cream, 2.6)
        ..letter(
          Face.road,
          mark,
          x * 68,
          y * 55,
          20 + 3 * near,
          p.light(p.blend(Enamel.cream, Enamel.mustard, near)),
        );
    }
    p.at(0, 0, turn: _knobAt.value * notch, () {
      p.list.scale(1 - 0.06 * _knob.press.value);
      p.disc(0, 3, 33, plum);
      for (var i = 0; i < 14; i++) {
        final angle = i / 14 * 2 * math.pi;
        p.disc(math.sin(angle) * 29, math.cos(angle) * 29, 5, cream);
      }
      p
        ..disc(0, 0, 29, cream)
        ..disc(0, 0, 21, p.paint(Enamel.rose))
        ..disc(0, 0, 19, cream)
        ..line(0, -12, 0, -29, p.paint(Enamel.tomato), 5);
    });
    // Clear of the marks.
    _ringOfBulbs(_knob, 9, 0.52 * math.pi, 0.12 * math.pi);
  }

  void _ringOfBulbs(Control control, int count, double from, double step) {
    final focus = saturate(control.focus.value);
    if (focus < 0.01) return;
    for (var i = 0; i < count; i++) {
      final angle = from + step * i;
      final wave = 0.5 + 0.5 * math.cos((i / 3 - _p.time) * 2 * math.pi);
      _p.bulb(
        math.sin(angle) * 41,
        -math.cos(angle) * 41,
        4 * (0.4 + 0.6 * focus),
        0.2 + 0.8 * wave * wave,
        focus,
      );
    }
  }

  static final Outline _bezel = Outline.box(62, 84, 11);

  // A rocker switch. The half that is pushed in is short, and lit.
  void _drawRocker(Control rocker, double at) {
    final p = _p;
    final on = saturate(at), plum = p.paint(Enamel.plum);
    final split = 14 * (at - 0.5);
    Rgba lit(double t) =>
        p.light(p.blend(Enamel.clay, Enamel.amber, 0.15 + 0.85 * t));
    p
      ..fill(_bezel.path, plum)
      ..box(-24, 3 * on - 36, 48, 36 + split - 3 * on, lit(on), 5)
      ..box(-24, split + 1.5, 48, 34.5 - split - 3 * (1 - on), lit(1 - on), 5)
      ..letter(Face.solid, 'On', -6, (split - 35) / 2, 15, plum)
      ..letter(Face.solid, 'Off', 0, (split + 35) / 2, 15, plum)
      ..bulb(16, (split - 35) / 2, 4, on)
      ..marquee(_bezel, 20, 4.2, alpha: saturate(rocker.focus.value));
  }

  void _drawDone() {
    final p = _p;
    final sink = 4 * saturate(_done.press.value) - 2;
    p.list.scale(1 + 0.04 * _done.focus.value);
    p
      ..disc(0, 0, 41, p.paint(Enamel.cream))
      ..disc(0, 0, 38, p.paint(Enamel.plum))
      ..disc(0, sink, 33, p.paint(Enamel.tomato))
      ..ring(0, sink, 29, -2.7, 1.9, p.paint(Enamel.rose), 2.4)
      ..letter(Face.solid, 'Done', 0, sink + 1, 19, p.paint(Enamel.cream));
    _ringOfBulbs(_done, 15, 0, 2 * math.pi / 15);
  }

  // --- The ticket ---

  static const double _printFrom = 0.9, _tearAt = 2.45;
  static const double _punchAt = 3.35, _stampAt = 3.6, _bestAt = 3.95;
  static const double _paperWide = 340, _paperTall = 392, _fold = 300;

  // The road from the sun to the moon.
  static final CanvasPath _route = CanvasPath()
    ..moveTo(42, 214)
    ..cubicTo(90, 176, 108, 246, 160, 218)
    ..cubicTo(206, 192, 236, 244, 296, 206);

  // The printer pulls the paper through in jerks.
  static double _feed(double t) {
    const steps = 7;
    final pull = (t - _printFrom) / (_tearAt - 0.25 - _printFrom);
    final at = saturate(pull) * steps;
    final whole = at.floor();
    return (whole + Ease.inOutCubic((at - whole) / 0.75)) / steps;
  }

  static CanvasPath _cutPaper(Vector2 stop, double punch) {
    final path = CanvasPath(fillType: PathFillType2D.evenOdd)..moveTo(0, 0);
    // Torn along the top, cut clean along the foot.
    const teeth = 34, step = _paperWide / teeth, notch = 9.0;
    for (var i = 0; i < teeth; i++) {
      path
        ..lineTo((i + 0.5) * step, i % 3 == 0 ? -3.4 : -2.2)
        ..lineTo((i + 1) * step, 0);
    }
    Rect2D bite(double x) =>
        Rect2D.fromLTRB(x - notch, _fold - notch, x + notch, _fold + notch);
    path
      ..arcTo(bite(_paperWide), -math.pi / 2, -math.pi)
      ..lineTo(_paperWide, _paperTall)
      ..lineTo(0, _paperTall)
      ..arcTo(bite(0), math.pi / 2, -math.pi)
      ..close();
    for (var x = 20.0; x <= _paperWide - 20; x += 12) {
      path.addCircle(x, _fold, 2.1);
    }
    if (punch > 0) path.addCircle(stop.x, stop.y, punch);
    return path;
  }

  CanvasPath _paper = CanvasPath();
  (double, double)? _paperCut;
  final CanvasPath _inked = CanvasPath();

  void _drawTicket(Journey journey) {
    final t = _ticketTime;
    if (t < _printFrom) return;
    final slot = safe.top + 86 * _podScale;
    final room = _h - safe.top - safe.bottom - 100;
    final scale = [
      _podScale * 1.08,
      (_w - 30) / _paperWide,
      room / _paperTall,
    ].reduce(math.min);
    final tall = _paperTall * scale, tear = _tear.value;
    final rest = safe.top + (room - tall) * 0.4 + 14;
    final hung = slot - tall * (1 - _feed(t));
    final fall = 1500 * _drop * _drop - 160 * _drop;
    final y = hung + (rest - hung) * tear + fall + _jolt.value * 3;
    final turn = -0.03 * tear + 0.9 * _drop * _drop + _jolt.value * 0.006;
    final reach = _route.length * saturate(journey.distance / 1300);
    final stop = _route.pointAt(reach);
    final punch = 7.5 * saturate((t - _punchAt) / 0.05);
    if (_paperCut != (reach, punch)) {
      _paperCut = (reach, punch);
      _paper = _cutPaper(stop, punch);
    }
    final p = _p, list = _p.list, night = p.night;
    // Paper this close is lit by the signs, so little of the night dims it.
    p.night = night * 0.35;
    list.save();
    // It comes out of the slot, so nothing shows above until it is torn off.
    if (tear < 0.01) list.clipRect(Rect2D.fromLTWH(0, slot - 6, _w, _h));
    p.at(_w / 2, y + tall / 2, turn: turn, () {
      list
        ..scale(scale)
        ..translate(-_paperWide / 2, -_paperTall / 2);
      p.still(
        () => _drawPaper(journey, stop, reach, punch),
        settled:
            _drop == 0 &&
            t > _bestAt + 0.1 &&
            _tear.isSettled(epsilon: 1e-4) &&
            _jolt.isSettled(epsilon: 1e-4),
      );
    });
    // The punched disc flutters down.
    final age = t - _punchAt;
    if (_drop == 0 && age > 0 && age < 1.2) {
      final x = _w / 2 + (stop.x - _paperWide / 2) * scale + 34 * age;
      final drop = y + stop.y * scale + 90 * age + 620 * age * age;
      p.at(x, drop, turn: age * 9, () {
        list.scale(1, math.cos(age * 13));
        p.disc(0, 0, 7 * scale, p.paint(Enamel.cream));
      });
    }
    list.restore();
    p.night = night;
  }

  void _drawPaper(Journey journey, Vector2 stop, double reach, double punch) {
    final p = _p;
    final t = _ticketTime, lift = saturate(_tear.value);
    p
      ..at(5 + 3 * lift, 7 + 5 * lift, () {
        p.fill(_paper, p.paint(Enamel.plum, 0.4));
      })
      ..fill(_paper, p.paint(Enamel.cream));
    _printTicket(journey, stop, punch);
    _inkRoute(reach * Ease.inOutCubic((t - _tearAt - 0.1) / 0.75), punch);
    if (t > _stampAt - 0.12) _stampHour(journey, t);
    if (journey.newBest && t > _bestAt - 0.12) _stampBest(t);
  }

  static final CanvasPath _dashes = CanvasPath()
    ..addDashed(_route, const [3.5, 5.5]);

  void _inkRoute(double reach, double punch) {
    if (reach <= 0) return;
    final ink = _p.paint(Enamel.tomato);
    _inked
      ..reset()
      ..addTrimmed(_route, 0, reach);
    // It stops at the rim of the hole.
    final tip = _route.pointAt(reach);
    _p.stroke(_inked, ink, 5, cap: StrokeCap2D.butt);
    punch == 0
        ? _p.disc(tip.x, tip.y, 6, ink)
        : _p.disc(tip.x, tip.y, punch + 1.2, ink, 2.4);
  }

  void _printTicket(Journey run, Vector2 stop, double punch) {
    final p = _p;
    final ink = p.paint(Enamel.plum), quiet = p.paint(Enamel.clay);
    p
      ..box(0, 0, _paperWide, 58, p.paint(Enamel.teal))
      ..box(0, 61, _paperWide, 3, p.paint(Enamel.tomato))
      ..at(44, 50, () => p.setting(30))
      ..signage('Sundown Run', 196, 29, 28, line: Enamel.mustard)
      ..letter(
        Face.quiet,
        run.hour == 'golden hour'
            ? 'One way, golden hour all along'
            : 'One way, golden hour to ${run.hour}',
        170,
        84,
        20,
        ink,
      );
    final meters = '${run.distance.floor()}';
    final wide = Lettering.width(Face.solid, meters, 82);
    final left = (_paperWide - wide - 62) / 2;
    p
      ..signage(
        meters,
        left,
        139,
        82,
        face: Enamel.tomato,
        line: Enamel.cream,
        anchor: 0,
      )
      ..letter(Face.road, 'meters', left + wide + 14, 158, 25, ink, anchor: 0)
      ..stroke(_dashes, quiet, 2, cap: StrokeCap2D.butt)
      ..at(42, 220, () => p.setting(15))
      ..disc(302, 206, 13, p.paint(Enamel.teal))
      ..disc(307, 202, 10.5, p.paint(Enamel.cream));
    // A best is stamped in this place instead.
    const words = ['Good for one sunset.', 'Punched where you stopped.'];
    for (final (i, line) in words.indexed) {
      if (run.newBest) break;
      p.letter(Face.quiet, line, 32, 254.0 + 22 * i, 19, quiet, anchor: 0);
    }
    for (final (i, (label, value)) in [
      ('Shards', run.shards),
      ('In a row', run.streak),
      ('Score', run.score),
      ('Best', run.best),
    ].indexed) {
      final x = 50.0 + i * 80;
      p
        ..letter(Face.quiet, label, x, 326, 19, quiet)
        ..letter(Face.solid, '$value', x, 356, 25, ink);
    }
  }

  // How a rubber stamp comes down, as its size and how much ink has taken.
  static (double, double) _landing(double t, double at) {
    final fall = Ease.inQuad((t - at + 0.12) / 0.12);
    return (2.3 - 1.3 * fall, fall);
  }

  // Rubber never touches everywhere. The words go on after, so they stay whole.
  void _bareSpots(double width, double height, Rgba paper) {
    for (var i = 0; i < 10; i++) {
      final x = (i * 0.618 % 1 - 0.5) * width;
      final y = (i * 0.755 % 1 - 0.5) * height;
      _p.disc(x, y, 0.8 + i % 3 * 0.5, paper);
    }
  }

  void _stampHour(Journey run, double t) {
    final p = _p;
    final (size, inked) = _landing(t, _stampAt);
    final ink = p.paint(p.blend(Enamel.cream, Enamel.teal, 0.86), inked);
    p.at(272, 256, turn: -0.24, () {
      p.list.scale(size);
      p
        ..disc(0, 0, 35, ink, 3.2)
        ..disc(0, 0, 29.5, ink, 1.4);
      _bareSpots(62, 62, p.paint(Enamel.cream, inked));
      // A long word breaks in two, to stay large.
      final words = run.hour.replaceFirst('moonlight', 'moon light').split(' ');
      for (final (i, word) in words.indexed) {
        final y = (i - (words.length - 1) / 2) * 17;
        final fit = 50 / Lettering.width(Face.solid, word, 1);
        p.letter(Face.solid, word, 0, y, math.min(19, fit), ink);
      }
    });
  }

  static final Outline _bestShape = Outline.box(150, 42, 9);

  void _stampBest(double t) {
    final p = _p;
    final (size, inked) = _landing(t, _bestAt);
    final ink = p.paint(p.blend(Enamel.cream, Enamel.tomato, 0.92), inked);
    final paper = p.paint(Enamel.cream, inked);
    p.at(112, 262, turn: 0.1, () {
      p.list.scale(size);
      p
        ..fill(_bestShape.path, paper)
        ..frame(_bestShape, ink, 3.4)
        ..frame(_bestShape.inset(5), ink, 1.4);
      _bareSpots(150, 42, paper);
      p.letter(Face.solid, 'New best', 0, 0.5, 24, ink);
    });
  }

  static final Outline _arrow = Outline(const [
    (-150, -25, 7),
    (122, -25, 5),
    (154, 0, 5),
    (122, 25, 5),
    (-150, 25, 7),
  ]);

  void _drawAgain() {
    final y = _h - safe.bottom - 46 + 110 * (1 - _again.value);
    final beat = world.calm ? 0.0 : math.sin(_clock * 3.4);
    _p.at(_w / 2 + beat * 2.5, y, turn: 0.012 * beat, () {
      _p.list.scale(math.min(1, (_w - 40) / 310));
      _p
        ..plate(_arrow, Enamel.mustard, stripe: 0)
        ..marquee(_arrow.inset(6), 17, 2.8)
        ..letter(
          Face.road,
          world.touch ? 'Tap to run again' : 'Press space to run again',
          -8,
          0,
          25,
          _p.paint(Enamel.plum),
        );
    });
  }
}

/// The first thing on screen, painted before the scene can draw. The sun
/// comes up as the shaders get ready.
class BootPainter extends CustomPainter {
  const BootPainter(this.progress);

  final double progress;

  @override
  void paint(Canvas canvas, Size size) {
    const sky = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: [Color(0xFFB98A9E), Color(0xFFFFBC78)],
    );
    final cream = Paint()
      ..color = Enamel.cream
      ..strokeWidth = 2;
    final middle = size.width / 2, horizon = size.height * 0.6;
    final radius = size.shortestSide * 0.17;
    final center = Offset(middle, horizon + radius * (1.1 - 1.7 * progress));
    final reach = size.width * 0.32 * progress;
    canvas
      ..drawRect(
        Offset.zero & size,
        Paint()..shader = sky.createShader(Offset.zero & size),
      )
      ..drawLine(
        Offset(middle - reach, horizon),
        Offset(middle + reach, horizon),
        cream,
      );
    // The same slits the sun in the canyon wears.
    for (var i = 0; i < 9; i++) {
      final top = center.dy + radius * (i * 2 / 9 - 1);
      final foot = math.min(horizon, top + radius * (2 / 9 - i * 0.012));
      if (foot <= top) break;
      canvas
        ..save()
        ..clipRect(Rect.fromLTRB(0, top, size.width, foot))
        ..drawCircle(center, radius, cream)
        ..restore();
    }
  }

  @override
  bool shouldRepaint(BootPainter oldDelegate) =>
      progress != oldDelegate.progress;
}
