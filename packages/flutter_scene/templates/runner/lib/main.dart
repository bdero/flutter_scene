import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'world.dart';

void main() => runApp(
  const Directionality(textDirection: TextDirection.ltr, child: GameView()),
);

/// Shows the game and feeds it input.
class GameView extends StatefulWidget {
  const GameView({super.key});

  @override
  State<GameView> createState() => _GameViewState();
}

class _GameViewState extends State<GameView> {
  // A new track each launch. The dev command `game.start` can ask for one by
  // seed.
  final SundownRun run = SundownRun(
    seed: DateTime.now().millisecondsSinceEpoch % 100000,
  );
  late final World world = World(run);
  bool _ready = false;

  // The overlays rebuild only when what they show changes, not every frame.
  final ValueNotifier<({int meters, int shards})> _tally = ValueNotifier((
    meters: 0,
    shards: 0,
  ));
  Phase _phase = Phase.title;

  /// Whether the player is using a touch screen, which decides the prompts.
  bool _touch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Offset? _pressedAt;
  bool _swiped = false;

  @override
  void initState() {
    super.initState();
    _registerDevCommands();
    world.load().then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    _tally.dispose();
    super.dispose();
  }

  void _tick(Duration elapsed, double deltaSeconds) {
    run.advance(deltaSeconds);
    world
      ..aspect = context.size!.aspectRatio
      ..update(deltaSeconds);
    _tally.value = (meters: run.distance.floor(), shards: run.shards);
    if (_phase != run.phase) setState(() => _phase = run.phase);
  }

  /// Runs [action] during play. On the title and the score card any input
  /// starts the next run instead.
  void _act(VoidCallback action) {
    if (run.phase == Phase.playing) return action();
    if (run.canRestart) run.start();
  }

  void _useTouch(bool touch) {
    if (_touch != touch) setState(() => _touch = touch);
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final action = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.keyA => run.left,
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.keyD => run.right,
      LogicalKeyboardKey.arrowUp ||
      LogicalKeyboardKey.keyW ||
      LogicalKeyboardKey.space => run.jump,
      _ => null,
    };
    if (action == null) return KeyEventResult.ignored;
    _useTouch(false);
    if (event is KeyDownEvent) _act(action);
    return KeyEventResult.handled;
  }

  void _onPointerDown(PointerDownEvent event) {
    _useTouch(event.kind == PointerDeviceKind.touch);
    _pressedAt = event.localPosition;
    _swiped = false;
  }

  // A swipe acts as soon as it is long enough, without waiting for the finger
  // to lift.
  void _onPointerMove(PointerMoveEvent event) {
    final from = _pressedAt;
    if (from == null || _swiped) return;
    final moved = event.localPosition - from;
    if (moved.distance < 24) return;
    _swiped = true;
    if (moved.dx.abs() > moved.dy.abs()) {
      _act(moved.dx < 0 ? run.left : run.right);
    } else if (moved.dy < 0) {
      _act(run.jump);
    }
  }

  void _onPointerUp(PointerUpEvent event) {
    final from = _pressedAt;
    _pressedAt = null;
    if (from == null || _swiped) return;
    final third = from.dx / context.size!.width * 3;
    _act(third < 1 ? run.left : (third > 2 ? run.right : run.jump));
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const ColoredBox(color: Palette.haze);
    final overlay = switch (_phase) {
      Phase.title => SafeArea(
        child: _Title(best: run.bestScore, touch: _touch),
      ),
      Phase.playing => SafeArea(child: _Hud(tally: _tally)),
      Phase.over => _ScoreCard(run: run, touch: _touch),
    };
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        onPointerDown: _onPointerDown,
        onPointerMove: _onPointerMove,
        onPointerUp: _onPointerUp,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SceneView(world.scene, camera: world.camera, onTick: _tick),
            AnimatedSwitcher(
              duration: const Duration(milliseconds: 350),
              child: overlay,
            ),
          ],
        ),
      ),
    );
  }

  // Commands a terminal or a coding agent can call on the running game with
  // `dart run flutter_scene:dev call <name>`. Debug builds only.
  void _registerDevCommands() {
    Map<String, Object?> state() => {
      'phase': run.phase.name,
      'score': run.score,
      'best': run.bestScore,
      'distance': run.distance.floor(),
      'speed': run.speed.toStringAsFixed(1),
      'shards': run.shards,
      'lane': run.lane,
      'ahead': [
        for (final rock in run.obstacles)
          if (rock.at > run.distance && rock.at < run.distance + 60)
            {'kind': rock.kind.name, 'x': rock.x, 'at': rock.at.round()},
      ],
    };
    void add(
      String name,
      String summary,
      List<SceneDevArgument> arguments,
      void Function(Map<String, Object?> args) action,
    ) => SceneDevCommands.register(
      SceneDevCommand(
        name,
        summary: summary,
        arguments: arguments,
        handler: (args) {
          action(args);
          return state();
        },
      ),
    );

    const seed = SceneDevArgument('seed', SceneDevArgumentType.integer);
    const key = SceneDevArgument('action', SceneDevArgumentType.string);
    add('game.state', 'Reports the run and the rocks ahead.', [], (_) {});
    add('game.start', 'Begins a run, on a chosen track when given a seed.', [
      seed,
    ], (args) => run.start(seed: args['seed'] as int?));
    add('game.input', 'Presses left, right or jump.', [key], (args) {
      _act(switch (args['action']) {
        'left' => run.left,
        'right' => run.right,
        _ => run.jump,
      });
    });
  }
}

/// All text shares one ink and a soft shadow that lifts it off the sky.
class _Label extends StatelessWidget {
  const _Label(
    this.text,
    this.size, {
    this.weight = FontWeight.w600,
    this.spacing = 0,
    this.color = const Color(0xFFFFF6E8),
  });

  final String text;
  final double size;
  final FontWeight weight;
  final double spacing;
  final Color color;

  @override
  Widget build(BuildContext context) => Text(
    text,
    style: TextStyle(
      color: color,
      fontSize: size,
      height: 1.2,
      fontWeight: weight,
      letterSpacing: spacing,
      fontFeatures: const [FontFeature.tabularFigures()],
      shadows: const [Shadow(color: Color(0x66401A20), blurRadius: 18)],
    ),
  );
}

/// The name of the game over the live canyon.
class _Title extends StatelessWidget {
  const _Title({required this.best, required this.touch});

  final int best;
  final bool touch;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(horizontal: 28, vertical: 40),
    child: Column(
      children: [
        const Spacer(flex: 2),
        const FittedBox(
          fit: BoxFit.scaleDown,
          // The padding balances the space after the last letter.
          child: Padding(
            padding: EdgeInsets.only(left: 20),
            child: _Label(
              'SUNDOWN RUN',
              64,
              weight: FontWeight.w300,
              spacing: 20,
            ),
          ),
        ),
        const Spacer(flex: 11),
        _Label(touch ? 'Tap to run' : 'Press space or click to run', 20),
        const SizedBox(height: 10),
        _Label(
          touch
              ? 'Swipe to change lanes, swipe up to jump'
              : 'Arrow keys or clicks to change lanes and jump',
          14,
          weight: FontWeight.w400,
        ),
        if (best > 0) ...[const SizedBox(height: 22), _Label('Best $best', 16)],
      ],
    ),
  );
}

/// Distance and shards, quiet enough to read without looking up.
class _Hud extends StatelessWidget {
  const _Hud({required this.tally});

  final ValueListenable<({int meters, int shards})> tally;

  @override
  Widget build(BuildContext context) => ValueListenableBuilder(
    valueListenable: tally,
    builder: (context, tally, mark) => Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: const EdgeInsets.only(top: 22),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            _Label('${tally.meters} m', 44, weight: FontWeight.w300),
            mark!,
            _Label('${tally.shards}', 22),
          ],
        ),
      ),
    ),
    child: Padding(
      padding: const EdgeInsets.only(left: 20, right: 9),
      child: Transform.rotate(
        angle: 0.785,
        child: const SizedBox.square(
          dimension: 11,
          child: ColoredBox(color: Palette.shard),
        ),
      ),
    ),
  );
}

/// What the run came to. It waits for the tumble to play before fading in.
class _ScoreCard extends StatelessWidget {
  const _ScoreCard({required this.run, required this.touch});

  final SundownRun run;
  final bool touch;

  @override
  Widget build(BuildContext context) => TweenAnimationBuilder(
    tween: Tween<double>(begin: 0, end: 1),
    duration: const Duration(milliseconds: 1100),
    curve: const Interval(0.45, 1, curve: Curves.easeOutCubic),
    builder: (context, shown, child) => Opacity(opacity: shown, child: child),
    child: Container(
      width: double.infinity,
      // Darkest behind the type, with no edge anywhere.
      decoration: const BoxDecoration(
        gradient: RadialGradient(
          center: Alignment(0, -0.35),
          radius: 0.8,
          colors: [Color(0xE0241326), Color(0x66241326)],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            const Spacer(flex: 5),
            _Label(
              run.newBest ? 'NEW BEST' : 'SCORE',
              13,
              spacing: 6,
              color: run.newBest ? Palette.shard : const Color(0xFFFFF6E8),
            ),
            _Label('${run.score}', 104, weight: FontWeight.w200),
            const SizedBox(height: 6),
            _Label(
              '${run.distance.floor()} m   ·   ${run.shards} shards   ·   '
              'best ${run.bestScore}',
              16,
              weight: FontWeight.w400,
            ),
            const Spacer(flex: 10),
            _Label(
              touch ? 'Tap to run again' : 'Press space or click to run again',
              16,
              weight: FontWeight.w400,
            ),
            const SizedBox(height: 44),
          ],
        ),
      ),
    ),
  );
}
