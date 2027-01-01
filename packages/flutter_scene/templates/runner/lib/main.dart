import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/kit.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';

import 'game.dart';
import 'interface.dart';
import 'shell.dart';
import 'sound.dart';
import 'world.dart';

void main() => runApp(
  WidgetsApp(
    title: 'Sundown Run',
    color: Enamel.tomato,
    debugShowCheckedModeBanner: false,
    pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
      settings: settings,
      pageBuilder: (context, _, _) => builder(context),
    ),
    home: const GameView(),
  ),
);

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
  // At full speed a line of shards rings over the one before it.
  late final Sound sound = Sound(world, SoloudAudioEngine(maxActiveVoices: 48));
  late final Shell shell = Shell(world, settings, onChanged: _refresh);

  /// Repaints the boot screen as the shaders get ready.
  final ValueNotifier<double> _warmth = ValueNotifier(0);

  bool _ready = false;
  RenderQualityTier? _quality;
  double _sinceBoot = 0;
  bool _booting = true, _pointing = false;
  Offset? _pressedAt;
  bool _swiped = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    settings.addListener(_applySettings);
    settings.load();
    _registerDevCommands();
    world
      ..touch =
          defaultTargetPlatform == TargetPlatform.android ||
          defaultTargetPlatform == TargetPlatform.iOS
      ..overlay = shell.draw;
    world.load().then((_) {
      if (!mounted) return;
      _ready = true;
      _applySettings();
    });
    // The sounds load meanwhile, so that the opening has its own.
    sound.load(world.scene.root);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    settings.removeListener(_applySettings);
    settings.dispose();
    sound.dispose();
    if (_ready) world.dispose();
    _warmth.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) return;
    if (run.phase == Phase.playing && shell.menu == Menu.none) shell.back();
  }

  void _applySettings() {
    run
      ..bestScore = settings.bestScore
      ..bestDistance = settings.bestDistance;
    // A player who turned the sound off hears none before that is read.
    sound.on = settings.loaded && settings.sound;
    world
      ..teachSides = !settings.knowsSides
      ..teachJump = !settings.knowsJump;
    // The player's own choice switches the governor off. A saved one may arrive
    // before the world, which starts with the governor on.
    if (_ready && settings.quality != _quality) {
      _quality = settings.quality;
      world.scene.renderQuality
        ..tier = _quality
        ..adaptive = _quality == null;
    }
    _refresh();
  }

  void _refresh() {
    if (mounted) setState(() {});
  }

  void _tick(Duration elapsed, double deltaSeconds) {
    final dt = deltaSeconds;
    // The interface keeps to real time through the slow motion of a crash,
    // which the update below may begin.
    final realTime = dt / world.scene.timeScale;
    world.paused = shell.freezes;
    if (!world.paused) run.advance(dt);
    world.update(dt);
    shell.update(realTime);
    sound.update(realTime);
    _sinceBoot += dt;
    if (_booting && _sinceBoot >= 0.7) setState(() => _booting = false);
    if (_booting) _warmth.value = 1 + _sinceBoot / 0.7;
  }

  void _onMoment(Moment moment) {
    shell.notice(moment);
    sound.notice(moment);
    if (moment == Moment.crash) {
      settings.update((settings) {
        settings
          ..bestScore = run.bestScore
          ..bestDistance = run.bestDistance;
      });
    }
    if (!settings.haptics) return;
    final buzz = switch (moment) {
      Moment.pickup => HapticFeedback.selectionClick,
      Moment.land => HapticFeedback.lightImpact,
      Moment.milestone || Moment.best => HapticFeedback.mediumImpact,
      Moment.crash => HapticFeedback.heavyImpact,
      Moment.step || Moment.jump || Moment.swerve => null,
    };
    buzz?.call();
  }

  void _begin() {
    final learning = !settings.knowsSides || !settings.knowsJump;
    shell.begin(seed: learning ? _lessonSeed : null);
  }

  /// Runs [action] during play. On the title and the ticket any input starts
  /// the next run instead.
  void _act(VoidCallback action) {
    if (!_ready || shell.menu != Menu.none) return;
    if (run.phase == Phase.playing) {
      action();
      _learn(jump: action == run.jump);
      return;
    }
    // A short guard keeps a swipe that came too late from skipping the ticket.
    final guard = run.phase == Phase.title ? 0.4 : 0.9;
    if (shell.phaseTime > guard) _begin();
  }

  // A lesson ends once its input has been used in play.
  void _learn({required bool jump}) {
    if (jump ? settings.knowsJump : settings.knowsSides) return;
    settings.update((settings) {
      jump ? settings.knowsJump = true : settings.knowsSides = true;
    });
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    if (key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyP) {
      if (event is KeyDownEvent) shell.back();
      return KeyEventResult.handled;
    }
    if (event is KeyDownEvent && shell.key(key)) return KeyEventResult.handled;
    if (shell.menu != Menu.none) return KeyEventResult.handled;
    final action = switch (key) {
      LogicalKeyboardKey.arrowLeft || LogicalKeyboardKey.keyA => run.left,
      LogicalKeyboardKey.arrowRight || LogicalKeyboardKey.keyD => run.right,
      LogicalKeyboardKey.arrowUp ||
      LogicalKeyboardKey.keyW ||
      LogicalKeyboardKey.space => run.jump,
      _ => null,
    };
    if (action == null) return KeyEventResult.ignored;
    world.touch = false;
    if (event is KeyDownEvent) _act(action);
    return KeyEventResult.handled;
  }

  void _onPointerDown(PointerDownEvent event) {
    if (!_ready) return;
    world.touch = event.kind == PointerDeviceKind.touch;
    _swiped = false;
    final taken = shell.pointerDown(event.localPosition);
    _pressedAt = taken ? null : event.localPosition;
  }

  // A swipe acts as soon as it is long enough, without waiting for the finger
  // to lift.
  void _onPointerMove(PointerMoveEvent event) {
    shell.pointerMove(event.localPosition);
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
    shell.pointerUp(event.localPosition);
    final from = _pressedAt;
    _pressedAt = null;
    if (from == null || _swiped) return;
    final third = from.dx / context.size!.width * 3;
    _act(third < 1 ? run.left : (third > 2 ? run.right : run.jump));
  }

  void _onHover(PointerHoverEvent event) {
    final pointing = _ready && shell.hover(event.localPosition);
    if (pointing != _pointing) setState(() => _pointing = pointing);
  }

  @override
  Widget build(BuildContext context) {
    final rate = settings.frameRate;
    world.viewSize = MediaQuery.sizeOf(context);
    shell.safe = MediaQuery.paddingOf(context);
    return PopScope(
      canPop: run.phase == Phase.title && shell.menu == Menu.none,
      onPopInvokedWithResult: (popped, _) {
        if (!popped) shell.back();
      },
      child: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: MouseRegion(
          cursor: _pointing ? SystemMouseCursors.click : MouseCursor.defer,
          onHover: _onHover,
          child: Listener(
            behavior: HitTestBehavior.opaque,
            onPointerDown: _onPointerDown,
            onPointerMove: _onPointerMove,
            onPointerUp: _onPointerUp,
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (_ready)
                  SceneView(
                    world.scene,
                    camera: world.camera,
                    onTick: _tick,
                    maxFrameRate: rate?.toDouble(),
                    // Compiles every tier's shaders, so a change of tier in
                    // the middle of a run never stalls a frame.
                    warmUp: true,
                    warmUpAllShadingTiers: true,
                    warmUpExtraNodes: world.spares,
                    onWarmUpProgress: (progress) =>
                        _warmth.value = progress.fraction,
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
                if (_ready) ..._described(),
                if (_booting)
                  ValueListenableBuilder(
                    valueListenable: _warmth,
                    builder: (context, warmth, _) => Opacity(
                      opacity: 1 - Ease.inOutQuad(warmth - 1),
                      child: CustomPaint(
                        painter: BootPainter(Ease.outCubic(warmth)),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // The interface is drawn, so screen readers get its controls from here.
  List<Widget> _described() => [
    for (final control in shell.controls)
      if (control.bounds.width > 0)
        Positioned(
          left: control.bounds.left,
          top: control.bounds.top,
          width: control.bounds.width,
          height: control.bounds.height,
          child: Semantics(
            button: true,
            label: control.name,
            value: control.value?.call(),
            onTap: control.onPress,
            child: const SizedBox.expand(),
          ),
        ),
  ];

  // Commands a terminal or a coding agent can call on the running game with
  // `dart run flutter_scene:dev call <name>`. Debug builds only.
  void _registerDevCommands() {
    Map<String, Object?> state() => {
      'phase': run.phase.name,
      'menu': shell.menu.name,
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
    SceneDevCommands.register(
      SceneDevCommand('game.sound', handler: (_) => sound.describe()),
    );
    final commands = <String, (List<SceneDevArgument>, _Command)>{
      'game.state': ([], (_) {}),
      'game.pause': ([], (_) => shell.back()),
      'game.settings': ([], (_) => shell.open(Menu.settings)),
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
          shell.open(Menu.none);
          final meters = (args['from'] as num? ?? 0).toDouble();
          world.start(seed: args['seed'] as int?, from: meters);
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
