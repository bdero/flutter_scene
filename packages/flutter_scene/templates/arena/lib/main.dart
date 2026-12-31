import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'shell.dart';
import 'world.dart';

void main() => runApp(
  WidgetsApp(
    title: 'Lantern',
    color: amber,
    debugShowCheckedModeBanner: false,
    builder: (_, _) => const LanternGame(),
  ),
);

/// The screen laid over the game, if any.
enum Sheet { none, pause, settings }

class LanternGame extends StatefulWidget {
  const LanternGame({super.key});

  @override
  State<LanternGame> createState() => _LanternGameState();
}

class _LanternGameState extends State<LanternGame> with WidgetsBindingObserver {
  static const double _stickRadius = 56;

  final Game _game = Game();
  final Settings _settings = Settings(DeviceStore());
  late final World _world = World(_game);

  // Built once the world is, and again only for a new frame rate, so a score
  // change redraws the text and not the scene view.
  late Widget _view = _buildView();
  int? _viewFrameRate;
  RenderQualityTier? _quality;

  // Where the drag is anchored and how far it pushes, or null with no drag.
  final ValueNotifier<(Offset, Offset)?> _stick = ValueNotifier(null);
  final FocusNode _focus = FocusNode();
  Offset _anchor = Offset.zero;
  int? _pointer;
  double _walked = 0;
  bool _ready = false;
  bool _opened = false;
  Sheet _sheet = Sheet.none;
  bool _touch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  // What the overlays show. They rebuild only when one of these changes.
  Object? _shown;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _registerDevCommands();
    _settings
      ..addListener(_applySettings)
      ..load();
    _world.load().then((_) {
      _world.scene.renderQuality.changes.addListener(_refresh);
      // The world draws every event. This adds the feel in the hand.
      final draw = _game.onEvent!;
      _game.onEvent = (event, at) {
        draw(event, at);
        _feel(event);
      };
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _settings.dispose();
    _stick.dispose();
    _focus.dispose();
    super.dispose();
  }

  Widget _buildView() => SceneView(
    _world.scene,
    warmUp: true,
    warmUpAllShadingTiers: true,
    warmUpExtraNodes: _world.unseen,
    maxFrameRate: _settings.frameRate?.toDouble(),
    loadingBuilder: (_, progress) => _Kindling(progress),
    onTick: (_, dt) => _tick(dt),
  );

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _applySettings() {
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
    _game.advance(dt);
    _world.update(dt);
    // The drag is learned once it has carried the keeper a few steps.
    if (_game.phase == Phase.playing && !_settings.hintSeen) {
      _walked += _game.keeper.velocity.length * dt;
      if (_walked > 5) _settings.hintSeen = true;
    }
    final now = (
      _game.phase,
      _game.score,
      _game.wave,
      _game.canRestart,
      _world.isTitled,
      _world.isSummed,
    );
    if (now != _shown) setState(() => _shown = now);
  }

  void _begin() {
    if (_sheet != Sheet.none) return;
    if (_game.phase == Phase.title || _game.canRestart) _game.start();
  }

  void _show(Sheet sheet) {
    if (sheet == _sheet) return;
    _release();
    _settings.buzz(HapticFeedback.selectionClick);
    setState(() => _sheet = sheet);
    // Settings on the title leave the scene alive behind them.
    _world.paused = sheet != Sheet.none && _game.phase == Phase.playing;
    // Letting go of focus lets the first button of a menu take it.
    sheet == Sheet.none
        ? _focus.requestFocus()
        : FocusManager.instance.primaryFocus?.unfocus();
  }

  // Escape, P and the system back gesture all go one screen back, or pause.
  bool _back() {
    switch (_sheet) {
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
    if (away && _sheet == Sheet.none && _game.phase == Phase.playing) {
      _show(Sheet.pause);
    }
  }

  // --- Input ---

  void _pointerDown(PointerDownEvent event) {
    if (_pointer != null || _sheet != Sheet.none) return;
    _pointer = event.pointer;
    _anchor = event.localPosition;
    setState(() => _touch = event.kind == PointerDeviceKind.touch);
    _begin();
  }

  // The stick appears wherever the drag begins. Its center trails a long
  // drag, so turning around never means dragging all the way back.
  void _pointerMove(PointerMoveEvent event) {
    if (event.pointer != _pointer || _game.phase != Phase.playing) return;
    var push = event.localPosition - _anchor;
    if (push.distance > _stickRadius) {
      push = push / push.distance * _stickRadius;
      _anchor = event.localPosition - push;
    }
    _stick.value = (_anchor, push);
    // Ignore the jitter of a resting thumb.
    final walk = push.distance < 7 ? Offset.zero : push / _stickRadius;
    _game.move.setValues(walk.dx, walk.dy);
  }

  void _pointerUp(PointerEvent event) {
    if (event.pointer == _pointer) _release();
  }

  void _release() {
    _pointer = null;
    _stick.value = null;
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
    if (back.contains(key)) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    if (_sheet != Sheet.none) {
      // Arrows walk through a menu the way Tab does.
      final next = down.contains(key) || right.contains(key);
      final previous = up.contains(key) || left.contains(key);
      if (!next && !previous) return KeyEventResult.ignored;
      final focused = FocusManager.instance.primaryFocus;
      if (event is! KeyUpEvent) {
        next ? focused?.nextFocus() : focused?.previousFocus();
      }
      return KeyEventResult.handled;
    }
    if (start.contains(key)) {
      if (!_focus.hasPrimaryFocus) return KeyEventResult.ignored;
      if (event is KeyDownEvent) _begin();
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
    'sheet': _sheet.name,
    'score': _game.score,
    'best': _game.best,
    'wave': _game.wave,
    'flames': _game.flames,
    'time': _game.time,
    'growths': _game.growths,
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
    final insets = MediaQuery.paddingOf(context);
    _world
      ..view = Size2D(size.width, size.height)
      ..topInset = insets.top
      ..calm = MediaQuery.disableAnimationsOf(context)
      ..hinting = !_settings.hintSeen;
    final phase = _game.phase;
    final covered = _sheet != Sheet.none;
    return DefaultTextStyle(
      style: const TextStyle(color: bright, fontSize: 17),
      child: ColoredBox(
        color: const Color(0xFF05070D),
        child: Focus(
          focusNode: _focus,
          autofocus: true,
          onKeyEvent: _key,
          child: Stack(
            fit: StackFit.expand,
            children: [
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _pointerDown,
                onPointerMove: _pointerMove,
                onPointerUp: _pointerUp,
                onPointerCancel: _pointerUp,
                child: _ready ? _view : const _Kindling(0),
              ),
              IgnorePointer(child: CustomPaint(painter: _StickPainter(_stick))),
              Padding(
                padding: insets + const EdgeInsets.fromLTRB(28, 24, 28, 24),
                child: Stack(
                  children: [
                    Rising(
                      shown: phase == Phase.playing,
                      align: CrossAxisAlignment.start,
                      children: [
                        RollingNumber(_game.score),
                        label('Wave ${_game.wave}', size: 15, color: quiet),
                      ],
                    ),
                    Align(
                      alignment: Alignment.topRight,
                      child: _corner(phase, covered),
                    ),
                    Align(
                      alignment: const Alignment(0, 0.94),
                      child: _prompt(phase, covered),
                    ),
                  ],
                ),
              ),
              IgnorePointer(
                ignoring: !covered,
                child: AnimatedOpacity(
                  opacity: covered ? 1 : 0,
                  duration: const Duration(milliseconds: 260),
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onTap: _back,
                    child: const ColoredBox(color: Color(0xCC05070D)),
                  ),
                ),
              ),
              SafeArea(
                child: Center(
                  child: PauseScreen(
                    shown: _sheet == Sheet.pause,
                    onResume: () => _show(Sheet.none),
                    onSettings: () => _show(Sheet.settings),
                    onRestart: () {
                      _show(Sheet.none);
                      _game.start();
                    },
                  ),
                ),
              ),
              SafeArea(
                child: Center(
                  child: SettingsScreen(
                    shown: _sheet == Sheet.settings,
                    settings: _settings,
                    tier: _world.scene.renderQuality.effectiveTier,
                    onBack: _back,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  // Pause while playing, settings everywhere else.
  Widget _corner(Phase phase, bool covered) {
    if (!_world.isTitled || covered) return const SizedBox.shrink();
    final playing = phase == Phase.playing;
    return InkButton(
      playing ? 'Pause' : 'Settings',
      key: ValueKey(playing),
      size: 15,
      onPressed: () => _show(playing ? Sheet.pause : Sheet.settings),
    );
  }

  // The title and the summary are drawn in the scene, so what they say is
  // repeated here for screen readers.
  Widget _prompt(Phase phase, bool covered) {
    final over = phase == Phase.over;
    final spoken = over
        ? 'The light went out. ${_game.score} shades banished. '
              'Best ${_game.best}.'
        : 'Lantern. Keep the light alive.';
    final act = over ? 'light it again' : 'begin';
    return IgnorePointer(
      child: Rising(
        shown:
            !covered &&
            (over ? _world.isSummed : phase == Phase.title && _world.isTitled),
        children: [
          Semantics(
            label: spoken,
            child: label(
              _touch ? 'Touch to $act' : 'Click or press space to $act',
              size: 18,
            ),
          ),
          if (!over) const SizedBox(height: 8),
          if (!over && _game.best > 0)
            label('Best ${_game.best}', size: 15, color: quiet),
        ],
      ),
    );
  }
}

/// The first thing on screen while shaders warm up, a spark that a ring of
/// light closes around. It sits where the lantern is about to catch.
class _Kindling extends StatelessWidget {
  const _Kindling(this.progress);

  final double progress;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder<double>(
    tween: Tween(end: progress),
    duration: const Duration(milliseconds: 400),
    curve: Curves.easeOut,
    builder: (_, drawn, _) =>
        CustomPaint(size: Size.infinite, painter: _KindlingPainter(drawn)),
  );
}

class _KindlingPainter extends CustomPainter {
  _KindlingPainter(this.drawn);

  final double drawn;

  @override
  void paint(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final spark = Paint()
      ..color = amber.withValues(alpha: 0.35 + 0.65 * drawn)
      ..maskFilter = MaskFilter.blur(BlurStyle.normal, 2 + 6 * drawn);
    canvas.drawCircle(center, 3 + 5 * drawn, spark);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: 34),
      -1.5708,
      6.2832 * drawn,
      false,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.4
        ..color = bright.withValues(alpha: 0.6),
    );
  }

  @override
  bool shouldRepaint(_KindlingPainter old) => old.drawn != drawn;
}

/// A faint ring where the drag began, with a dot showing the push.
class _StickPainter extends CustomPainter {
  _StickPainter(this.drag) : super(repaint: drag);

  final ValueNotifier<(Offset, Offset)?> drag;

  @override
  void paint(Canvas canvas, Size size) {
    final (center, push) = drag.value ?? (null, Offset.zero);
    if (center == null) return;
    final paint = Paint()..color = bright.withValues(alpha: 0.5);
    canvas.drawCircle(center + push, 9, paint);
    paint
      ..style = PaintingStyle.stroke
      ..color = bright.withValues(alpha: 0.25);
    canvas.drawCircle(center, _LanternGameState._stickRadius, paint);
  }

  @override
  bool shouldRepaint(_StickPainter old) => old.drag != drag;
}
