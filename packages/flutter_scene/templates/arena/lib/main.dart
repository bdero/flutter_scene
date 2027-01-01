import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/scheduler.dart' show Ticker;
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart' show Spring;
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

import 'game.dart';
import 'interface.dart';
import 'shell.dart';
import 'sound.dart';
import 'world.dart';

const Color _dark = Color(0xFF05070D);
const Color _umber = Color(0xFF6E4D30);

void main() => runApp(
  WidgetsApp(
    title: 'Lantern',
    color: _dark,
    debugShowCheckedModeBanner: false,
    builder: (_, _) => const LanternGame(),
  ),
);

class LanternGame extends StatefulWidget {
  const LanternGame({super.key});

  @override
  State<LanternGame> createState() => _LanternGameState();
}

class _LanternGameState extends State<LanternGame> with WidgetsBindingObserver {
  final Game _game = Game();
  final Settings _settings = Settings(DeviceStore());
  late final World _world = World(_game);
  // Many shades can go out while the last ones still hiss.
  late final Sound _sound = Sound(
    _world,
    SoloudAudioEngine(maxActiveVoices: 48),
  );

  late final Interface _interface =
      Interface(
          _game,
          _world,
          _settings,
          Deeds(begin: _begin, restart: _restart, show: _show),
        )
        ..touch =
            defaultTargetPlatform == TargetPlatform.android ||
            defaultTargetPlatform == TargetPlatform.iOS;

  // Built once the world is, and again only for a new frame rate.
  late Widget _view = _buildView();
  int? _viewFrameRate;
  RenderQualityTier? _quality;
  Object? _chosen;

  final FocusNode _focus = FocusNode();
  Offset _anchor = Offset.zero;
  int? _pointer;
  bool _onControl = false;
  double _walked = 0;
  bool _ready = false;
  bool _opened = false;
  double _warmed = 0;
  bool _starting = false;

  // What a screen reader is told. It is rebuilt only when this changes.
  Object? _shown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _registerDevCommands();
    _settings.addListener(_applySettings);
    // What was saved is in place before anything shows, unless the device is
    // slow to say.
    final saved = _settings.load().timeout(
      const Duration(seconds: 1),
      onTimeout: () {},
    );
    Future.wait([saved, _world.load(), _interface.load()]).then((_) {
      // The world draws every event. These add the ink and the feel in the hand.
      final draw = _game.onEvent!;
      _game.onEvent = (event, at) {
        draw(event, at);
        _interface.onEvent(event, at);
        _sound.notice(event, at);
        _feel(event);
      };
      _world
        ..onStep = _sound.step
        ..onWoken = _sound.wake;
      _sound.load(_world.scene.root);
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.dispose();
    if (_ready) _sound.dispose();
    _focus.dispose();
    super.dispose();
  }

  Widget _buildView() => SceneView(
    _world.scene,
    warmUp: true,
    warmUpAllShadingTiers: true,
    warmUpExtraNodes: _world.unseen,
    maxFrameRate: _settings.frameRate?.toDouble(),
    loadingBuilder: (_, progress) {
      _warmed = progress;
      return const SizedBox.expand();
    },
    onTick: (_, dt) => _tick(dt),
  );

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _applySettings() {
    // A player who turned the sound off hears none before that is read.
    _sound.on = _settings.loaded && _settings.sound;
    final chosen = (
      _settings.quality,
      _settings.frameRate,
      _settings.sound,
      _settings.haptics,
    );
    if (_interface.sheet == Sheet.settings && chosen != _chosen) _sound.write();
    _chosen = chosen;
    _game.best = _settings.best > _game.best ? _settings.best : _game.best;
    if (_quality != _settings.quality) {
      _quality = _settings.quality;
      _world.scene.renderQuality.tier = _quality;
    }
    if (_viewFrameRate != _settings.frameRate) {
      _viewFrameRate = _settings.frameRate;
      if (_ready) _view = _buildView();
    }
    _refresh();
  }

  void _feel(GameEvent event) {
    switch (event) {
      case GameEvent.collected:
        _settings.buzz(HapticFeedback.selectionClick);
      case GameEvent.grew:
        _settings.buzz(HapticFeedback.lightImpact);
      case GameEvent.flameLost:
        _settings.buzz(HapticFeedback.mediumImpact);
      case GameEvent.lightDied:
        _settings
          ..buzz(HapticFeedback.heavyImpact)
          ..best = _game.best;
      case _:
        break;
    }
  }

  void _tick(double dt) {
    if (!_opened) {
      _opened = true;
      _world.open();
    }
    // The interface moves in real time while the clearing slows or stops.
    _game.advance(_world.pace(dt));
    _world.update(dt);
    _interface.update(dt);
    _sound.update(dt);
    // The drag is learned once it has carried the keeper a few steps.
    if (_game.phase == Phase.playing && !_settings.hintSeen) {
      _walked += _game.keeper.velocity.length * dt;
      if (_walked > 5) _settings.hintSeen = true;
    }
    final now = (_interface.sheet, _game.phase, _game.score, _game.wave);
    if (now != _shown) setState(() => _shown = now);
  }

  void _begin() {
    if (_interface.sheet != Sheet.none) return;
    if (_game.phase == Phase.title) return _game.start();
    if (_game.canRestart) _relight();
  }

  void _restart() {
    _show(Sheet.none);
    _relight();
  }

  // The keeper goes back to the middle behind a blink.
  void _relight() {
    if (_starting) return;
    _starting = true;
    _world.blink(() {
      _starting = false;
      _game.start();
    });
  }

  void _show(Sheet sheet) {
    if (sheet == _interface.sheet) return;
    _release();
    _settings.buzz(HapticFeedback.selectionClick);
    _sound.turn(_interface.sheet, sheet);
    setState(() => _interface.sheet = sheet);
    // Settings on the title leave the scene alive behind them.
    _world.paused = sheet != Sheet.none && _game.phase == Phase.playing;
  }

  // Escape, P and the system back gesture all go one screen back, or pause.
  bool _back() {
    switch (_interface.sheet) {
      case Sheet.settings:
        _show(_game.phase == Phase.playing ? Sheet.pause : Sheet.none);
      case Sheet.pause:
        _show(Sheet.none);
      case Sheet.none:
        if (_game.phase != Phase.playing) return false;
        _show(Sheet.pause);
    }
    return true;
  }

  @override
  Future<bool> didPopRoute() async => _back();

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final away = state != AppLifecycleState.resumed;
    if (away &&
        _interface.sheet == Sheet.none &&
        _game.phase == Phase.playing) {
      _show(Sheet.pause);
    }
  }

  // --- Input ---

  // Pointers in the interface's space, which starts in the middle of the view.
  Vector2 _place(PointerEvent event) => Vector2(
    event.localPosition.dx - _world.view.width / 2,
    event.localPosition.dy - _world.view.height / 2,
  );

  void _pointerDown(PointerDownEvent event) {
    if (_pointer != null || !_ready) return;
    _pointer = event.pointer;
    _interface.touch = event.kind == PointerDeviceKind.touch;
    _onControl = _interface.down(_place(event));
    if (_onControl || _interface.sheet != Sheet.none) return;
    _anchor = event.localPosition;
    if (_game.phase == Phase.playing) _interface.learned();
    _begin();
  }

  // The brooch appears wherever the drag begins. Its center trails a
  // long drag, so turning around never means dragging all the way back.
  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _onControl) return;
    if (_game.phase != Phase.playing || _interface.sheet != Sheet.none) return;
    const reach = Interface.broochReach;
    var push = event.localPosition - _anchor;
    if (push.distance > reach) {
      push = push / push.distance * reach;
      _anchor = event.localPosition - push;
    }
    // Ignore the jitter of a resting thumb.
    final walk = push.distance < 7 ? Offset.zero : push / reach;
    _game.move.setValues(walk.dx, walk.dy);
    if (!_interface.touch) return;
    final middle = _world.view;
    _interface.hold(
      Vector2(_anchor.dx - middle.width / 2, _anchor.dy - middle.height / 2),
      _game.move,
    );
  }

  void _pointerUp(PointerEvent event) {
    if (event.pointer != _pointer) return;
    if (_onControl) {
      event is PointerUpEvent
          ? _interface.up(_place(event))
          : _interface.cancel();
    }
    _release();
  }

  void _release() {
    _pointer = null;
    _onControl = false;
    _interface.release();
    _game.move.setZero();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    const start = [LogicalKeyboardKey.space, LogicalKeyboardKey.enter];
    const back = [LogicalKeyboardKey.escape, LogicalKeyboardKey.keyP];
    const left = [LogicalKeyboardKey.keyA, LogicalKeyboardKey.arrowLeft];
    const right = [LogicalKeyboardKey.keyD, LogicalKeyboardKey.arrowRight];
    const up = [LogicalKeyboardKey.keyW, LogicalKeyboardKey.arrowUp];
    const down = [LogicalKeyboardKey.keyS, LogicalKeyboardKey.arrowDown];
    final key = event.logicalKey;
    if (event is KeyDownEvent && _game.phase == Phase.playing) {
      _interface.learned();
    }
    if (back.contains(key)) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    final pressed = event is! KeyUpEvent;
    if (key == LogicalKeyboardKey.tab) {
      if (pressed) {
        _interface.walk(HardwareKeyboard.instance.isShiftPressed ? -1 : 1);
      }
      return KeyEventResult.handled;
    }
    if (start.contains(key)) {
      if (event is KeyDownEvent && !_interface.choose()) _begin();
      return KeyEventResult.handled;
    }
    // Off the field, up and down walk the lines and sideways turns a value.
    if (_interface.sheet != Sheet.none || _game.phase != Phase.playing) {
      final aside = right.contains(key) ? 1 : (left.contains(key) ? -1 : 0);
      final along = down.contains(key) ? 1 : (up.contains(key) ? -1 : 0);
      if (aside == 0 && along == 0) return KeyEventResult.ignored;
      if (pressed && (aside == 0 || !_interface.adjust(aside))) {
        _interface.walk(aside + along);
      }
      return KeyEventResult.handled;
    }
    if (![...left, ...right, ...up, ...down].contains(key)) {
      return KeyEventResult.ignored;
    }
    final held = HardwareKeyboard.instance.logicalKeysPressed;
    double on(List<LogicalKeyboardKey> keys) => keys.any(held.contains) ? 1 : 0;
    _game.move.setValues(on(right) - on(left), on(down) - on(up));
    return KeyEventResult.handled;
  }

  // --- Tools ---

  void _registerDevCommands() {
    void add(
      String name,
      String summary, [
      void Function(Map<String, Object?> args)? run,
      List<String> numbers = const [],
    ]) => SceneDevCommands.register(
      SceneDevCommand(
        name,
        summary: summary,
        arguments: [
          for (final argument in numbers)
            SceneDevArgument(argument, SceneDevArgumentType.number),
        ],
        handler: (args) {
          run?.call(args);
          return _describe();
        },
      ),
    );
    double number(Object? value) => ((value ?? 0) as num).toDouble();

    add('game.state', 'Reads the phase, the score, the run and the tier.');
    SceneDevCommands.register(
      SceneDevCommand(
        'game.sound',
        summary: 'Reads the level of every bus and the last sounds played.',
        handler: (_) => _sound.describe(),
      ),
    );
    add('game.start', 'Begins a run from any phase.', (_) => _game.start());
    add('game.pause', 'Pauses, or goes back a screen.', (_) => _back());
    add(
      'game.move',
      'Walks the keeper, x to the right and y down the screen.',
      (args) => _game.move.setValues(number(args['x']), number(args['y'])),
      ['x', 'y'],
    );
    add(
      'game.showcase',
      'Plays a fixed run on to a busy moment of a wave, the same every time.',
      (args) => _showcase(args['wave'] == null ? 5 : number(args['wave'])),
      ['wave'],
    );
  }

  void _showcase(double wave) {
    _game
      ..start(seed: 7)
      ..skipTo(wave: wave.round(), growths: wave.round() * 2);
    for (var i = 0; i < 6.4 * 60; i++) {
      // Safe until the end, so the moment never lands on a finished run.
      _game.safeTime = 1;
      final (x, y) = (_game.keeper.position.x, _game.keeper.position.y);
      _game.move.setValues(-y * 0.3 - x * 0.1 + 0.4, x * 0.3 - y * 0.1);
      _game.step(1 / 60);
    }
    _game
      ..seed = null
      ..move.setZero();
  }

  Map<String, Object?> _describe() => {
    'phase': _game.phase.name,
    'sheet': _interface.sheet.name,
    'score': _game.score,
    'best': _game.best,
    'wave': _game.wave,
    'flames': _game.flames,
    'time': _game.time,
    'growths': _game.growths,
    'embers': _game.embers.length,
    'chain': _game.chain,
    'shades': _game.shades.length,
    'keeper': [_game.keeper.position.x, _game.keeper.position.y],
    'tier': _world.scene.renderQuality.effectiveTier.name,
    'hintSeen': _settings.hintSeen,
    'calm': _world.calm,
  };

  // --- Screens ---

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    _world
      ..view = Size2D(size.width, size.height)
      ..calm = MediaQuery.disableAnimationsOf(context);
    _interface.insets = MediaQuery.paddingOf(context);
    return ColoredBox(
      color: _dark,
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _key,
        child: Stack(
          fit: StackFit.expand,
          children: [
            MouseRegion(
              onHover: (event) => _interface
                ..touch = false
                ..hover(_place(event)),
              child: Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _pointerDown,
                onPointerMove: _pointerMove,
                onPointerUp: _pointerUp,
                onPointerCancel: _pointerUp,
                child: _ready ? _view : null,
              ),
            ),
            IgnorePointer(
              child: _Kindling(
                progress: () => _ready ? 0.4 + 0.6 * _warmed : 0.3,
                done: () => _opened,
              ),
            ),
            if (_ready) ..._spoken(size),
          ],
        ),
      ),
    );
  }

  // The interface is drawn in the scene, so what it says and does is repeated
  // here for screen readers.
  Iterable<Widget> _spoken(Size size) sync* {
    yield Semantics(
      liveRegion: true,
      label: switch (_game.phase) {
        Phase.title => 'Lantern. Leohtfæt, a vessel for light.',
        Phase.playing => 'Watch ${_game.wave}. ${_game.score} turned.',
        Phase.over =>
          'The light went out. ${_game.score} night walkers turned away. '
              'The longest night is ${_game.best}.',
      },
      child: const SizedBox.expand(),
    );
    for (final control in _interface.controls) {
      final box = control.place();
      yield Positioned(
        left: box.left + size.width / 2,
        top: box.top + size.height / 2,
        width: box.width,
        height: box.height,
        child: Semantics(
          button: true,
          label: control.says(),
          onTap: () => _interface.press(control),
          onIncrease: _stepper(control, 1),
          onDecrease: _stepper(control, -1),
        ),
      );
    }
  }

  VoidCallback? _stepper(Control control, int by) {
    final adjust = control.adjust;
    return adjust == null ? null : () => adjust(by);
  }
}

/// The first thing on screen while shaders warm up, a wick whose flame grows
/// with the work done. When the scene opens it leaps and goes out over it.
class _Kindling extends StatefulWidget {
  const _Kindling({required this.progress, required this.done});

  final double Function() progress;
  final bool Function() done;

  @override
  State<_Kindling> createState() => _KindlingState();
}

class _KindlingState extends State<_Kindling>
    with SingleTickerProviderStateMixin {
  final Spring _level = Spring.withResponse(response: 0.7, dampingRatio: 0.6);
  final ValueNotifier<double> _clock = ValueNotifier(0);
  late final Ticker _ticker = createTicker(_tick);
  double _gone = 0;

  @override
  void initState() {
    super.initState();
    _ticker.start();
  }

  void _tick(Duration elapsed) {
    final now = elapsed.inMicroseconds / 1e6;
    final dt = (now - _clock.value).clamp(0.0, 0.05);
    _level
      ..target = widget.done() ? 1.5 : widget.progress()
      ..update(dt);
    if (widget.done()) _gone += dt / 0.6;
    _clock.value = now;
    if (_gone < 1) return;
    _ticker.stop();
    setState(() {});
  }

  @override
  void dispose() {
    _ticker.dispose();
    _clock.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => _gone >= 1
      ? const SizedBox.shrink()
      : CustomPaint(size: Size.infinite, painter: _KindlingPainter(this));
}

class _KindlingPainter extends CustomPainter {
  _KindlingPainter(this.of) : super(repaint: of._clock);

  final _KindlingState of;

  @override
  void paint(Canvas canvas, Size size) {
    final beat = of._clock.value * 6;
    final left = (1 - of._gone).clamp(0.0, 1.0);
    final level = math.max(0.0, of._level.value) * left;
    canvas
      ..drawColor(_dark.withValues(alpha: left), BlendMode.srcOver)
      ..translate(size.width / 2, size.height / 2);
    final paint = Paint();
    Paint ink(Color color) => paint..color = color.withValues(alpha: left);
    canvas
      ..drawOval(
        Rect.fromCenter(center: const Offset(0, 66), width: 84, height: 17),
        ink(const Color(0xFF3A2A20)),
      )
      ..drawPath(
        Path()
          ..moveTo(-15, 64)
          ..lineTo(-15, 11)
          ..quadraticBezierTo(-5, 6, 0, 10)
          ..quadraticBezierTo(7, 6, 15, 10)
          ..lineTo(15, 30)
          ..quadraticBezierTo(20, 38, 15, 41)
          ..lineTo(15, 64)
          ..quadraticBezierTo(0, 70, -15, 64),
        ink(const Color(0xFFC5AF86)),
      )
      ..drawLine(
        const Offset(0, 9),
        const Offset(1, -4),
        ink(_umber)
          ..strokeWidth = 3
          ..strokeCap = StrokeCap.round,
      );
    for (final (scale, color) in const [
      (1.0, Color(0xFFF08434)),
      (0.62, Color(0xFFE9B04E)),
      (0.32, Color(0xFFEBD8AE)),
    ]) {
      final tall = 82 * level * scale * (1 + 0.08 * math.sin(beat * 1.9));
      final wide = 20 * scale * math.sqrt(level);
      final lean = (math.sin(beat) + math.sin(beat * 2.7) * 0.5) * 4 * scale;
      canvas.drawPath(
        Path()
          ..moveTo(lean, -tall)
          ..cubicTo(wide * 0.6, -tall * 0.7, wide * 1.3, -tall * 0.1, 0, 0)
          ..cubicTo(
            -wide * 1.3,
            -tall * 0.1,
            -wide * 0.6,
            -tall * 0.6,
            lean,
            -tall,
          ),
        paint..color = color.withValues(alpha: left),
      );
    }
  }

  @override
  bool shouldRepaint(_KindlingPainter old) => false;
}
