import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'shell.dart';
import 'world.dart';

void main() => runApp(
  WidgetsApp(
    title: 'Sundown Run',
    color: Palette.coral,
    debugShowCheckedModeBanner: false,
    pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (context, _, _) => builder(context),
    ),
    home: const GameView(),
  ),
);

enum Menu { none, pause, settings }

/// Shows the game, feeds it input, and lays the screens over it.
class GameView extends StatefulWidget {
  const GameView({super.key});

  @override
  State<GameView> createState() => _GameViewState();
}

class _GameViewState extends State<GameView> with WidgetsBindingObserver {
  /// A track whose first rocks ask for a move right, a move left and a jump.
  static const int _lessonSeed = 775;

  final Settings settings = Settings(PreferencesStore());
  final SundownRun run = SundownRun(
    seed: DateTime.now().millisecondsSinceEpoch % 100000,
  );
  late final World world = World(run)..onMoment = _onMoment;
  final FocusNode _focus = FocusNode();

  /// Repaints the screens every frame. They read their timing from here, so
  /// they keep to the scene's clock.
  final ValueNotifier<int> _beat = ValueNotifier(0);

  bool _ready = false;
  RenderQualityTier? _quality;
  double _warmth = 0, _sinceBoot = 0, _phaseTime = 0, _sheet = 0, _wipe = 1;
  final Spring _pop = Spring.withResponse(
    response: 0.3,
    dampingRatio: 0.4,
    value: 1,
  );
  final Spring _flag = Spring.withResponse(response: 0.5, dampingRatio: 0.6);
  double _flagTime = 9;
  String _flagText = '';
  Phase _phase = Phase.title;
  Menu _menu = Menu.none, _sheetMenu = Menu.pause;

  /// Whether the player is using a touch screen, which decides the prompts.
  bool _touch =
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;
  Offset? _pressedAt;
  bool _swiped = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settings.addListener(_applySettings);
    settings.load();
    _registerDevCommands();
    world.load().then((_) {
      if (!mounted) return;
      _applySettings();
      setState(() => _ready = true);
    });
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_applySettings);
    settings.dispose();
    if (_ready) world.dispose();
    _focus.dispose();
    _beat.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (run.phase == Phase.playing && _menu == Menu.none) _open(Menu.pause);
  }

  void _applySettings() {
    run
      ..bestScore = settings.bestScore
      ..bestDistance = settings.bestDistance;
    world
      ..teachSides = !settings.knowsSides
      ..teachJump = !settings.knowsJump;
    // The player's own choice switches the governor off.
    if (settings.quality != _quality) {
      _quality = settings.quality;
      world.scene.renderQuality
        ..tier = _quality
        ..adaptive = _quality == null;
    }
    if (mounted) setState(() {});
  }

  void _tick(Duration elapsed, double deltaSeconds) {
    final dt = deltaSeconds;
    world
      ..paused = _menu != Menu.none
      ..viewSize = context.size!;
    if (!world.paused) {
      run.advance(dt);
      _phaseTime += dt / world.scene.timeScale;
      _flagTime += dt;
    }
    world.update(dt);
    _sinceBoot += dt;
    _wipe = (_wipe + dt / 0.5).clamp(0, 1);
    _sheet = (_sheet + dt / (_menu == Menu.none ? -0.2 : 0.5)).clamp(0, 1);
    _pop.update(dt);
    _flag
      ..target = _flagTime < 1.8 ? 1 : 0
      ..update(dt);
    if (_phase != run.phase) {
      if (run.phase == Phase.over) {
        settings.update((settings) {
          settings
            ..bestScore = run.bestScore
            ..bestDistance = run.bestDistance;
        });
      }
      setState(() => _phase = run.phase);
      _phaseTime = 0;
    }
    _beat.value++;
  }

  void _onMoment(Moment moment) {
    if (moment == Moment.pickup) _pop.impulse(9);
    if (moment == Moment.milestone || moment == Moment.best) {
      _flagTime = 0;
      _flagText = moment == Moment.best
          ? 'NEW BEST DISTANCE'
          : '${(run.distance / 100).round() * 100} METERS';
    }
    if (!settings.haptics) return;
    final buzz = switch (moment) {
      Moment.pickup => HapticFeedback.selectionClick,
      Moment.land => HapticFeedback.lightImpact,
      Moment.milestone || Moment.best => HapticFeedback.mediumImpact,
      Moment.crash => HapticFeedback.heavyImpact,
    };
    buzz();
  }

  void _begin({int? seed, double from = 0}) {
    if (run.phase == Phase.over) _wipe = 0;
    final learning = !settings.knowsSides || !settings.knowsJump;
    world.start(seed: seed ?? (learning ? _lessonSeed : null), from: from);
  }

  /// Runs [action] during play. On the title and the ticket any input starts
  /// the next run instead.
  void _act(VoidCallback action) {
    if (!_ready || _menu != Menu.none) return;
    if (run.phase == Phase.playing) {
      action();
      _learn(jump: action == run.jump);
      return;
    }
    // A short guard keeps a swipe that came too late from skipping the ticket.
    final guard = run.phase == Phase.title ? 0.4 : 0.9;
    if (_phaseTime > guard) _begin();
  }

  // A lesson ends once its input has been used in play.
  void _learn({required bool jump}) {
    if (jump ? settings.knowsJump : settings.knowsSides) return;
    settings.update((settings) {
      jump ? settings.knowsJump = true : settings.knowsSides = true;
    });
  }

  void _open(Menu menu) => setState(() {
    _menu = menu;
    if (menu != Menu.none) _sheetMenu = menu;
    if (menu == Menu.none) _focus.requestFocus();
  });

  /// Escape, P and the system back gesture. It closes what is open, or
  /// pauses the run.
  void _back() {
    final playing = run.phase == Phase.playing;
    if (_menu == Menu.none && run.phase == Phase.over) return _quit();
    final pause = playing && _menu != Menu.pause;
    _open(pause ? Menu.pause : Menu.none);
  }

  void _quit() {
    _open(Menu.none);
    _phaseTime = 0;
    _wipe = 0;
    world.showTitle();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyP) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    if (_menu != Menu.none) return KeyEventResult.ignored;
    final action = switch (key) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.keyA => run.left,
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.keyD => run.right,
      LogicalKeyboardKey.arrowUp ||
      LogicalKeyboardKey.keyW ||
      LogicalKeyboardKey.space => run.jump,
      _ => null,
    };
    if (action == null) return KeyEventResult.ignored;
    _touch = false;
    if (event is KeyDownEvent) _act(action);
    return KeyEventResult.handled;
  }

  void _onPointerDown(PointerDownEvent event) {
    _touch = event.kind == PointerDeviceKind.touch;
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
    final rate = settings.frameRate;
    return PopScope(
      canPop: _phase == Phase.title && _menu == Menu.none,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) _back();
      },
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (_ready)
              Listener(
                behavior: HitTestBehavior.opaque,
                onPointerDown: _onPointerDown,
                onPointerMove: _onPointerMove,
                onPointerUp: _onPointerUp,
                child: SceneView(
                  world.scene,
                  camera: world.camera,
                  onTick: _tick,
                  maxFrameRate: rate?.toDouble(),
                  // Compiles every tier's shaders, so a change of tier in the
                  // middle of a run never stalls a frame.
                  warmUp: true,
                  warmUpAllShadingTiers: true,
                  warmUpExtraNodes: world.spares,
                  onWarmUpProgress: (progress) {
                    _warmth = progress.fraction;
                    _beat.value++;
                  },
                  loadingBuilder: (_, _) => const SizedBox.expand(),
                  children: [
                    Builder(
                      builder: (context) {
                        world.calm = SceneScope.reducedMotionOf(context);
                        return const SizedBox.shrink();
                      },
                    ),
                  ],
                ),
              ),
            ValueListenableBuilder(
              valueListenable: _beat,
              builder: (context, _, _) =>
                  Stack(fit: StackFit.expand, children: _screens()),
            ),
          ],
        ),
      ),
    );
  }

  List<Widget> _screens() {
    final booted = saturate(_sinceBoot / 0.7);
    final warmth = _sinceBoot > 0 ? 1.0 : Ease.outCubic(_warmth);
    return [
      switch (_phase) {
        Phase.title => _title(),
        Phase.playing => _score(),
        Phase.over => _ending(),
      },
      if (_wipe < 1)
        IgnorePointer(child: CustomPaint(painter: WipePainter(_wipe))),
      if (_sheet > 0)
        MenuSheet(
          shown: _sheet,
          settings: settings,
          showSettings: _sheetMenu == Menu.settings,
          tier: world.scene.renderQuality.effectiveTier,
          onClose: _back,
          onSettings: () => _open(Menu.settings),
          onQuit: _quit,
        ),
      if (booted < 1)
        IgnorePointer(
          child: Opacity(
            opacity: 1 - Ease.inOutQuad(booted),
            child: CustomPaint(painter: BootPainter(warmth)),
          ),
        ),
    ];
  }

  String _prompt(String action) =>
      _touch ? 'Tap to $action' : 'Press space or click to $action';

  Widget _title() {
    double shown(double from) =>
        world.calm ? 1 : Ease.outCubic((_phaseTime - from) / 0.7);
    final beat = 0.9 + 0.1 * Ease.inOutSine(pingPong(_phaseTime));
    final best = 'Best ${run.bestScore}   ·   ${run.bestDistance.floor()} m';
    return SafeArea(
      // Beside the runner on a wide view, below it on a tall one.
      child: Align(
        alignment: Alignment(world.tall > 0 ? 0 : -1, 1),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: world.tall > 0
                ? CrossAxisAlignment.center
                : CrossAxisAlignment.start,
            spacing: 12,
            children: [
              IgnorePointer(
                child: Opacity(
                  opacity: shown(2.6) * beat,
                  child: Label(_prompt('run'), 20),
                ),
              ),
              if (run.bestScore > 0)
                Opacity(opacity: shown(2.6), child: Label(best, 14)),
              Opacity(
                opacity: shown(2.9),
                child: PosterButton('Settings', () => _open(Menu.settings)),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _score() {
    final arrive = Ease.outBack((_phaseTime - 0.2) / 0.7);
    final flag = _flag.value;
    final tally = Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        RollingNumber(run.viewDistance, 46),
        const SizedBox(width: 22),
        Transform.rotate(
          angle: 0.785 + (_pop.value - 1) * 1.2,
          child: Transform.scale(
            scale: _pop.value,
            child: Container(width: 12, height: 12, color: Palette.gold),
          ),
        ),
        const SizedBox(width: 10),
        RollingNumber(run.shards, 24),
      ],
    );
    return SafeArea(
      minimum: const EdgeInsets.all(14),
      child: Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: Transform.translate(
              offset: Offset(0, -90 * (1 - arrive)),
              child: Column(
                children: [
                  tally,
                  // A banner for milestones, which spreads as it arrives.
                  if (flag > 0.01)
                    Opacity(
                      opacity: saturate(flag),
                      child: Label(_flagText, 15, spacing: 8 * flag),
                    ),
                ],
              ),
            ),
          ),
          Align(
            alignment: Alignment.topRight,
            child: PosterButton('II', () => _open(Menu.pause)),
          ),
        ],
      ),
    );
  }

  Widget _ending() {
    final dark = remap(_phaseTime, 0.7, 1.5, 0, 0.5, clamp: true);
    final shown = saturate((_phaseTime - 2.4) / 0.5);
    final beat = 0.75 + 0.25 * math.sin(_phaseTime * 3);
    return IgnorePointer(
      child: ColoredBox(
        color: Palette.night.withValues(alpha: dark),
        child: SafeArea(
          child: Column(
            children: [
              // High enough that the fallen runner shows below it.
              const Spacer(),
              RunTicket(run, t: _phaseTime, hour: world.hour.name),
              const Spacer(flex: 6),
              Opacity(
                opacity: shown * beat,
                child: Label(_prompt('run again'), 16),
              ),
              const SizedBox(height: 40),
            ],
          ),
        ),
      ),
    );
  }

  // Commands a terminal or a coding agent can call on the running game with
  // `dart run flutter_scene:dev call <name>`. Debug builds only.
  void _registerDevCommands() {
    Map<String, Object?> state() => {
      'phase': run.phase.name,
      'menu': _menu.name,
      'hour': world.hour.name,
      'tier': world.scene.renderQuality.effectiveTier.name,
      'score': run.score,
      'best': run.bestScore,
      'distance': run.distance.floor(),
      'speed': run.speed.toStringAsFixed(1),
      'shards': run.shards,
      'streak': run.streak,
      'lane': run.lane,
      'learned': [settings.knowsSides, settings.knowsJump],
      'ahead': [
        for (final rock in run.obstacles)
          if (rock.at > run.distance && rock.at < run.distance + 60)
            {'kind': rock.kind.name, 'x': rock.x, 'at': rock.at.round()},
      ],
    };
    const seed = SceneDevArgument('seed', SceneDevArgumentType.integer);
    const from = SceneDevArgument('from', SceneDevArgumentType.number);
    const key = SceneDevArgument('action', SceneDevArgumentType.string);
    final commands = <String, (List<SceneDevArgument>, _Command)>{
      'game.state': ([], (_) {}),
      'game.pause': ([], (_) => _back()),
      'game.input': (
        [key],
        (args) => _act(switch (args['action']) {
          'left' => run.left,
          'right' => run.right,
          _ => run.jump,
        }),
      ),
      // Any track from any distance, so every hour is one call away.
      'game.start': (
        [seed, from],
        (args) {
          _open(Menu.none);
          final meters = (args['from'] as num? ?? 0).toDouble();
          _begin(seed: args['seed'] as int?, from: meters);
        },
      ),
    };
    for (final MapEntry(key: name, value: (arguments, run))
        in commands.entries) {
      SceneDevCommands.register(
        SceneDevCommand(
          name,
          arguments: arguments,
          handler: (args) {
            run(args);
            return state();
          },
        ),
      );
    }
  }
}

typedef _Command = void Function(Map<String, Object?> args);
