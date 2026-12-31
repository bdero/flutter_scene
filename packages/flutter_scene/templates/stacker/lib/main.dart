import 'dart:ui' show FontFeature, PointerDeviceKind;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'world.dart';

void main() {
  runApp(
    const Directionality(textDirection: TextDirection.ltr, child: CairnApp()),
  );
}

/// How the player last talked to the game, so the prompts can match.
enum InputKind {
  touch('Tap'),
  mouse('Click'),
  keyboard('Press space');

  const InputKind(this.verb);
  final String verb;
}

class CairnApp extends StatefulWidget {
  const CairnApp({super.key});

  @override
  State<CairnApp> createState() => _CairnAppState();
}

class _CairnAppState extends State<CairnApp> {
  final Game _game = Game();
  World? _world;
  InputKind _input = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => InputKind.touch,
    _ => InputKind.mouse,
  };

  // What the overlays last showed. They rebuild only when this changes, not on
  // every frame.
  (Phase, int) _shown = (Phase.title, 0);

  @override
  void initState() {
    super.initState();
    _registerDevCommands();
    // Meshes and materials need the engine's shaders, which load once.
    Scene.initializeStaticResources().then((_) {
      if (mounted) setState(() => _world = World(_game));
    });
  }

  // Debug builds only. Tools and scripts drive the game through these.
  void _registerDevCommands() {
    void register(String name, String summary, void Function() action) {
      SceneDevCommands.unregister(name);
      SceneDevCommands.register(
        SceneDevCommand(
          name,
          summary: summary,
          handler: (_) {
            action();
            return _describe();
          },
        ),
      );
    }

    register('game.start', 'Begins a run from any phase.', _game.start);
    register('game.state', 'Returns the phase, score and slab.', () {});
  }

  Map<String, Object?> _describe() => {
    'phase': _game.phase.name,
    'score': _game.score,
    'best': _game.best,
    'streak': _game.streak,
    'width': _game.top.width,
    'depth': _game.top.depth,
    'speed': _game.speed,
    'reach': _game.reach,
    'offset': _game.offset,
    'velocity': _game.velocity,
  };

  void _press(InputKind kind) {
    _game.press();
    setState(() => _input = kind);
  }

  void _onPointerDown(PointerDownEvent event) => _press(
    event.kind == PointerDeviceKind.mouse ? InputKind.mouse : InputKind.touch,
  );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final isAction =
        event.logicalKey == LogicalKeyboardKey.space ||
        event.logicalKey == LogicalKeyboardKey.enter;
    if (!isAction) return KeyEventResult.ignored;
    // Holding the key down must not drop slab after slab.
    if (event is KeyDownEvent) _press(InputKind.keyboard);
    return KeyEventResult.handled;
  }

  void _onTick(double dt) {
    _game.advance(dt);
    _world?.update(dt);
    final current = (_game.phase, _game.score);
    if (current != _shown) setState(() => _shown = current);
  }

  @override
  Widget build(BuildContext context) {
    final world = _world;
    if (world == null) return const ColoredBox(color: GameOverlay.dawn);
    world.viewSize = MediaQuery.sizeOf(context);
    return Focus(
      autofocus: true,
      onKeyEvent: _onKey,
      child: Listener(
        behavior: HitTestBehavior.opaque,
        // Pointer down rather than a tap, since a drop has to feel immediate.
        onPointerDown: _onPointerDown,
        child: Stack(
          fit: StackFit.expand,
          children: [
            SceneView(
              world.scene,
              onTick: (_, dt) => _onTick(dt),
              loadingBuilder: (_, _) =>
                  const ColoredBox(color: GameOverlay.dawn),
            ),
            GameOverlay(game: _game, verb: _input.verb),
          ],
        ),
      ),
    );
  }
}

/// The title, the score and the ending, one of which shows at a time.
class GameOverlay extends StatelessWidget {
  const GameOverlay({super.key, required this.game, required this.verb});

  static const Color dawn = Color(0xFFE3C6BE);

  final Game game;
  final String verb;

  @override
  Widget build(BuildContext context) {
    final size = MediaQuery.sizeOf(context);
    return IgnorePointer(
      child: Padding(
        padding: MediaQuery.paddingOf(context),
        child: AnimatedSwitcher(
          duration: const Duration(milliseconds: 450),
          // Leaves quickly and arrives slowly, so words never overlap.
          switchInCurve: const Interval(0.4, 1, curve: Curves.easeOut),
          switchOutCurve: const Interval(0.6, 1, curve: Curves.easeIn),
          child: KeyedSubtree(
            key: ValueKey(game.phase),
            child: switch (game.phase) {
              Phase.title => _title(),
              Phase.playing => _score(),
              Phase.over => _ending(isPortrait: size.width < size.height),
            },
          ),
        ),
      ),
    );
  }

  Widget _title() => Column(
    children: [
      const Spacer(flex: 13),
      _words('CAIRN', 56, weight: FontWeight.w300, spacing: 26),
      const Spacer(flex: 72),
      _words('$verb to begin', 17, spacing: 1.5, opacity: 0.85),
      const SizedBox(height: 10),
      _words(
        game.best > 0 ? 'Best ${game.best}' : ' ',
        14,
        spacing: 1.2,
        opacity: 0.7,
      ),
      const Spacer(flex: 3),
    ],
  );

  Widget _score() => Align(
    alignment: const Alignment(0, -0.86),
    child: TweenAnimationBuilder<double>(
      // A new key per point restarts the settle.
      key: ValueKey(game.score),
      tween: Tween(begin: game.score == 0 ? 1 : 1.14, end: 1),
      duration: const Duration(milliseconds: 320),
      curve: Curves.easeOutCubic,
      builder: (_, scale, child) => Transform.scale(scale: scale, child: child),
      child: _words('${game.score}', 76, weight: FontWeight.w200, opacity: 0.8),
    ),
  );

  Widget _ending({required bool isPortrait}) {
    final result = [
      _words('STONES PLACED', 13, spacing: 4, opacity: 0.75),
      const SizedBox(height: 6),
      _words('${game.score}', 112, weight: FontWeight.w200),
      const SizedBox(height: 8),
      _words(
        game.isNewBest ? 'A new best' : 'Best ${game.best}',
        17,
        spacing: 1.2,
        opacity: 0.85,
      ),
    ];
    final prompt = _words(
      '$verb to build again',
      16,
      spacing: 1.2,
      opacity: 0.8,
    );
    // Above and below the cairn on a tall screen, beside it on a wide one.
    if (isPortrait) {
      return Column(
        children: [
          const Spacer(flex: 6),
          ...result,
          const Spacer(flex: 68),
          prompt,
          const Spacer(flex: 5),
        ],
      );
    }
    return Align(
      alignment: const Alignment(-0.6, 0),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [...result, const SizedBox(height: 40), prompt],
      ),
    );
  }
}

Widget _words(
  String words,
  double size, {
  FontWeight weight = FontWeight.w400,
  double spacing = 0,
  double opacity = 1,
}) => Padding(
  // Letter spacing also trails the last letter. An equal inset on the left puts
  // the words back on center.
  padding: EdgeInsets.only(left: spacing),
  child: Text(
    words,
    textAlign: TextAlign.center,
    style: TextStyle(
      color: const Color(0xFF4B3D55).withValues(alpha: opacity),
      fontSize: size,
      fontWeight: weight,
      letterSpacing: spacing,
      height: 1.1,
      fontFeatures: const [FontFeature.tabularFigures()],
    ),
  ),
);
