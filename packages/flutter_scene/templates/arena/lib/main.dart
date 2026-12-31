import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'world.dart';

/// The overlays use one warm off-white, dimmed for anything secondary.
const Color _bright = Color(0xFFFFF1DC);
const Color _quiet = Color(0xA6FFF1DC);

void main() => runApp(
  const Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: TextStyle(color: _bright, fontSize: 17, height: 1.2),
      child: LanternGame(),
    ),
  ),
);

class LanternGame extends StatefulWidget {
  const LanternGame({super.key});

  @override
  State<LanternGame> createState() => _LanternGameState();
}

class _LanternGameState extends State<LanternGame> {
  static const double _stickRadius = 56;

  final Game _game = Game();
  late final World _world = World(_game);

  // Built once, so a score change redraws the text and not the scene view.
  late final Widget _view = SceneView(
    _world.scene,
    warmUp: true,
    onTick: (_, dt) => _tick(dt),
  );

  // Where the drag is anchored and how far it pushes, or null with no drag.
  final ValueNotifier<(Offset, Offset)?> _stick = ValueNotifier(null);
  Offset _anchor = Offset.zero;
  int? _pointer;
  bool _ready = false;
  bool _touch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  // What the overlays show. They rebuild only when one of these changes.
  Object? _shown;

  @override
  void initState() {
    super.initState();
    _registerDevCommands();
    _world.load().then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _stick.dispose();
    super.dispose();
  }

  void _tick(double dt) {
    _game.advance(dt);
    _world.update(dt);
    final g = _game;
    final now = (g.phase, g.score, g.wave, g.flames, g.growths, g.canRestart);
    if (now != _shown) setState(() => _shown = now);
  }

  void _begin() {
    if (_game.phase == Phase.title || _game.canRestart) _game.start();
  }

  void _pointerDown(PointerDownEvent event) {
    if (_pointer != null) return;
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
    if (event.pointer != _pointer) return;
    _pointer = null;
    _stick.value = null;
    _game.move.setZero();
  }

  KeyEventResult _key(FocusNode node, KeyEvent event) {
    const start = [LogicalKeyboardKey.space, LogicalKeyboardKey.enter];
    const left = [LogicalKeyboardKey.keyA, LogicalKeyboardKey.arrowLeft];
    const right = [LogicalKeyboardKey.keyD, LogicalKeyboardKey.arrowRight];
    const up = [LogicalKeyboardKey.keyW, LogicalKeyboardKey.arrowUp];
    const down = [LogicalKeyboardKey.keyS, LogicalKeyboardKey.arrowDown];
    if (start.contains(event.logicalKey)) {
      if (event is KeyDownEvent) _begin();
      return KeyEventResult.handled;
    }
    final keys = {...left, ...right, ...up, ...down};
    if (!keys.contains(event.logicalKey)) return KeyEventResult.ignored;
    final held = HardwareKeyboard.instance.logicalKeysPressed;
    double on(List<LogicalKeyboardKey> keys) => keys.any(held.contains) ? 1 : 0;
    _game.move.setValues(on(right) - on(left), on(down) - on(up));
    return KeyEventResult.handled;
  }

  void _registerDevCommands() {
    void add(
      String name,
      String summary, [
      void Function(Map<String, Object?> args)? run,
      List<SceneDevArgument> arguments = const [],
    ]) => SceneDevCommands.register(
      SceneDevCommand(
        name,
        summary: summary,
        arguments: arguments,
        handler: (args) {
          run?.call(args);
          return _describe();
        },
      ),
    );

    const number = SceneDevArgumentType.number;
    add('game.state', 'Reads the phase, the score and the run.');
    add('game.start', 'Begins a run from any phase.', (_) => _game.start());
    add(
      'game.move',
      'Walks the keeper, x to the right and y down the screen.',
      (args) => _game.move.setValues(
        (args['x']! as num).toDouble(),
        (args['y']! as num).toDouble(),
      ),
      const [
        SceneDevArgument('x', number, required: true),
        SceneDevArgument('y', number, required: true),
      ],
    );
  }

  Map<String, Object?> _describe() => {
    'phase': _game.phase.name,
    'score': _game.score,
    'best': _game.best,
    'wave': _game.wave,
    'flames': _game.flames,
    'time': _game.time,
    'growths': _game.growths,
    'shades': _game.shades.length,
    'keeper': [_game.keeper.position.x, _game.keeper.position.y],
  };

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const ColoredBox(color: Color(0xFF05070D));
    final size = MediaQuery.sizeOf(context);
    _world.aspect = size.isEmpty ? 1 : size.aspectRatio;
    return Focus(
      autofocus: true,
      onKeyEvent: _key,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _pointerDown,
        onPointerMove: _pointerMove,
        onPointerUp: _pointerUp,
        onPointerCancel: _pointerUp,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _view,
            CustomPaint(painter: _StickPainter(_stick)),
            Padding(
              padding: MediaQuery.paddingOf(context) + const EdgeInsets.all(28),
              child: AnimatedSwitcher(
                duration: const Duration(milliseconds: 500),
                reverseDuration: const Duration(milliseconds: 220),
                child: switch (_game.phase) {
                  Phase.title => _title(size.width < 600),
                  Phase.playing => _hud(),
                  Phase.over when _game.canRestart => _gameOver(),
                  Phase.over => const SizedBox.expand(),
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _title(bool narrow) {
    final spacing = narrow ? 13.0 : 24.0;
    return Column(
      key: const ValueKey('title'),
      children: [
        const Spacer(flex: 3),
        // Letter spacing also follows the last letter, so the padding puts
        // the word back in the middle.
        Padding(
          padding: EdgeInsets.only(left: spacing),
          child: _text('LANTERN', size: narrow ? 38 : 60, spacing: spacing),
        ),
        const SizedBox(height: 14),
        _text('Keep the light alive', color: _quiet),
        const Spacer(flex: 14),
        _text(_touch ? 'Touch to begin' : 'Click or press space to begin'),
        const SizedBox(height: 10),
        _text(
          _touch ? 'Drag anywhere to walk' : 'Walk with WASD, arrows or a drag',
          size: 14,
          color: _quiet,
        ),
        const Spacer(),
      ],
    );
  }

  Widget _hud() => Stack(
    key: const ValueKey('hud'),
    fit: StackFit.expand,
    children: [
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _text('${_game.score}', size: 44),
          const SizedBox(height: 4),
          _text('Wave ${_game.wave}', size: 15, color: _quiet),
        ],
      ),
      Align(
        alignment: Alignment.topRight,
        child: CustomPaint(
          size: const Size(24.0 * Game.maxFlames, 30),
          painter: _FlamesPainter(_game.flames),
        ),
      ),
      if (_game.growths > 0)
        Align(
          alignment: const Alignment(0, 0.86),
          // A new key restarts the fade each time the lantern grows.
          child: TweenAnimationBuilder<double>(
            key: ValueKey(_game.growths),
            tween: Tween(begin: 1, end: 0),
            duration: const Duration(milliseconds: 2200),
            curve: Curves.easeInCubic,
            builder: (_, opacity, child) =>
                Opacity(opacity: opacity, child: child),
            child: _text(switch (_game.lastGrowth) {
              Growth.fasterBolts => 'Faster bolts',
              Growth.moreBolts => 'One more bolt',
              Growth.widerLight => 'Wider light',
            }),
          ),
        ),
    ],
  );

  Widget _gameOver() {
    final seconds = (_game.time.floor() % 60).toString().padLeft(2, '0');
    final time = '${_game.time ~/ 60}:$seconds';
    return Column(
      key: const ValueKey('over'),
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        _text('The light went out', size: 15, color: _quiet),
        const SizedBox(height: 20),
        _text('${_game.score}', size: 104),
        _text(_game.score == 1 ? 'shade banished' : 'shades banished'),
        const SizedBox(height: 28),
        _text('Survived $time, best ${_game.best}', size: 15, color: _quiet),
        const SizedBox(height: 44),
        _text(
          _touch
              ? 'Touch to light it again'
              : 'Click or press space to relight',
        ),
      ],
    );
  }

  Widget _text(
    String text, {
    double size = 17,
    Color color = _bright,
    double spacing = 0.4,
  }) => Text(
    text,
    maxLines: 1,
    style: TextStyle(
      fontSize: size,
      color: color,
      letterSpacing: spacing,
      fontWeight: size > 30 ? FontWeight.w300 : FontWeight.w400,
    ),
  );
}

/// A faint ring where the drag began, with a dot showing the push.
class _StickPainter extends CustomPainter {
  _StickPainter(this.drag) : super(repaint: drag);

  final ValueNotifier<(Offset, Offset)?> drag;

  @override
  void paint(Canvas canvas, Size size) {
    final (center, push) = drag.value ?? (null, Offset.zero);
    if (center == null) return;
    final paint = Paint()..color = _bright.withValues(alpha: 0.5);
    canvas.drawCircle(center + push, 9, paint);
    paint
      ..style = PaintingStyle.stroke
      ..color = _bright.withValues(alpha: 0.25);
    canvas.drawCircle(center, _LanternGameState._stickRadius, paint);
  }

  @override
  bool shouldRepaint(_StickPainter old) => old.drag != drag;
}

/// The lives, small flames that burn down to an outline when they are lost.
class _FlamesPainter extends CustomPainter {
  _FlamesPainter(this.lit);

  final int lit;

  @override
  void paint(Canvas canvas, Size size) {
    final flame = Path()
      ..moveTo(9.3, 0)
      ..cubicTo(8.7, 5, 15, 8.7, 15, 15.2)
      ..cubicTo(15, 20.2, 11.4, 23, 7.5, 23)
      ..cubicTo(3.3, 23, 0, 20, 0, 14.7)
      ..cubicTo(0, 11.5, 1.5, 9.2, 2.7, 6.9)
      ..cubicTo(3.3, 9.7, 4.2, 10.6, 5.2, 10.6)
      ..cubicTo(4.8, 6.4, 6.3, 2.3, 9.3, 0)
      ..close();
    final fill = Paint()..color = const Color(0xFFFFC078);
    final outline = Paint()
      ..style = PaintingStyle.stroke
      ..color = _bright.withValues(alpha: 0.4);
    canvas.translate(9, 6);
    for (var i = 0; i < Game.maxFlames; i++) {
      canvas.drawPath(flame, i < lit ? fill : outline);
      canvas.translate(24, 0);
    }
  }

  @override
  bool shouldRepaint(_FlamesPainter old) => old.lit != lit;
}
