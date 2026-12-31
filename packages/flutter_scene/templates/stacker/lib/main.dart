import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';

import 'game.dart';
import 'shell.dart';
import 'world.dart';

void main() {
  runApp(
    WidgetsApp(
      title: 'Cairn',
      color: const Color(0xFFE3C6BE),
      debugShowCheckedModeBanner: false,
      pageRouteBuilder: <T>(settings, builder) => PageRouteBuilder<T>(
        settings: settings,
        pageBuilder: (context, _, _) => builder(context),
      ),
      home: const CairnApp(),
    ),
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

enum Menu { none, pause, settings }

class CairnApp extends StatefulWidget {
  const CairnApp({super.key});

  @override
  State<CairnApp> createState() => _CairnAppState();
}

class _CairnAppState extends State<CairnApp> with WidgetsBindingObserver {
  final Game _game = Game();
  final SaveData _save = SaveData();
  final FocusNode _focus = FocusNode();
  final Map<Menu, FocusScopeNode> _scopes = {
    for (final menu in [Menu.pause, Menu.settings]) menu: FocusScopeNode(),
  };
  World? _world;
  QualityChoice? _quality;
  double _warmth = 0;

  Menu _menu = Menu.none;
  final Entrance _pauseSheet = Entrance(8);
  final Entrance _settingsSheet = Entrance(8);
  final Entrance _prompt = Entrance();

  InputKind _input = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => InputKind.touch,
    _ => InputKind.mouse,
  };

  // What the overlays last showed. They rebuild only when this changes, not on
  // every frame.
  (Phase?, int) _shown = (null, 0);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _registerDevCommands();
    _save
      ..addListener(_applySave)
      ..load();
    _buildWorld();
  }

  Future<void> _buildWorld() async {
    // Meshes and materials need the engine's shaders, which load once.
    await Scene.initializeStaticResources();
    await Scene.preload(canvas: true);
    final type = await Lettering.paint();
    if (!mounted) return;
    setState(() {
      _world = World(_game, type)..onImpact = _feel;
      _world!.scene.renderQuality.changes.addListener(_onQualityChanged);
    });
    _applySave();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    for (final node in [_focus, ..._scopes.values]) {
      node.dispose();
    }
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isAway =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (isAway) _pause();
  }

  void _onQualityChanged() {
    if (mounted) setState(() {});
  }

  // The player's choice wins. Only Auto lets the engine move the tier.
  void _applySave() {
    if (!mounted) return;
    setState(() {});
    if (_save.best > _game.best) _game.best = _save.best;
    final world = _world;
    if (world == null) return;
    if (_quality != _save.quality) {
      _quality = _save.quality;
      world.scene.renderQuality
        ..tier = _quality!.tier
        ..adaptive = _quality == QualityChoice.auto;
    }
    if (_game.phase == Phase.title) world.bestToBeat = _save.best;
  }

  // --- Dev commands, in debug builds only ---

  void _registerDevCommands() {
    void register(
      String name,
      String summary,
      void Function(Map<String, Object?> args) action, [
      List<SceneDevArgument> arguments = const [],
    ]) {
      SceneDevCommands.unregister(name);
      SceneDevCommands.register(
        SceneDevCommand(
          name,
          summary: summary,
          arguments: arguments,
          handler: (args) {
            action(args);
            return _describe();
          },
        ),
      );
    }

    register('game.start', 'Begins a run from any phase.', (_) => _start());
    register('game.pause', 'Opens or closes the pause menu.', (_) => _back());
    register('game.state', 'Returns the phase, score and slab.', (_) {});
    register(
      'game.showcase',
      'Plays a run up to a height, with a few mistakes, or 0 for the opening.',
      (args) => _playTo((args['slabs']! as num).toInt()),
      const [
        SceneDevArgument('slabs', SceneDevArgumentType.integer, required: true),
      ],
    );
  }

  Map<String, Object?> _describe() => {
    'phase': _game.phase.name,
    'menu': _menu.name,
    'tier': _world?.look.tier.name,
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

  // Plays by the same rules as anyone, one fixed step at a time.
  void _playTo(int slabs) {
    if (slabs == 0) {
      _quit();
      _prompt
        ..close()
        ..update(1);
      _shown = (null, 0);
      return _world?.replayOpening();
    }
    _start();
    for (var i = 0; i < slabs; i++) {
      final aim = i % 5 == 1 ? 0.2 * (i % 10 == 1 ? 1 : -1) : 0.0;
      while ((_game.offset - aim).abs() > 0.04) {
        _game.step(Game.fixedStep);
      }
      _game.drop();
    }
  }

  // --- Flow ---

  void _start() {
    _closeMenus();
    _world?.bestToBeat = _game.best;
    _game.start();
  }

  void _press(InputKind kind) {
    if (_menu != Menu.none) return;
    if (_input != kind) setState(() => _input = kind);
    if (_game.phase != Phase.playing) _world?.bestToBeat = _game.best;
    _game.press();
  }

  void _pause() {
    if (_menu != Menu.none || _game.phase != Phase.playing) return;
    _open(Menu.pause);
  }

  void _open(Menu menu) {
    setState(() => _menu = menu);
    _world?.isPaused = menu != Menu.none;
    menu == Menu.pause ? _pauseSheet.open() : _pauseSheet.close();
    menu == Menu.settings ? _settingsSheet.open() : _settingsSheet.close();
    final scope = _scopes[menu];
    if (scope == null) return _focus.requestFocus();
    // The sheet only takes focus once it has been built as the open one.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _menu != menu) return;
      scope.requestFocus();
      if (scope.focusedChild == null) scope.nextFocus();
    });
  }

  void _closeMenus() => _open(Menu.none);

  /// Escape, P and the system's back gesture all mean one step out.
  void _back() {
    switch (_menu) {
      case Menu.settings:
        _open(_game.phase == Phase.playing ? Menu.pause : Menu.none);
      case Menu.pause:
        _closeMenus();
      case Menu.none when _game.phase == Phase.playing:
        _pause();
      case Menu.none when _game.phase == Phase.over:
        _quit();
      case Menu.none:
        break;
    }
  }

  void _quit() {
    _closeMenus();
    _game.quit();
  }

  void _feel(Drop drop) {
    final isMiss = _game.phase == Phase.over;
    if (!isMiss && !_save.hasLearned) _save.hasLearned = true;
    if (!_save.haptics) return;
    if (isMiss) {
      HapticFeedback.heavyImpact();
    } else if (drop.isPerfect) {
      HapticFeedback.lightImpact();
    } else {
      HapticFeedback.mediumImpact();
    }
  }

  void _onPointerDown(PointerDownEvent event) => _press(
    event.kind == PointerDeviceKind.mouse ? InputKind.mouse : InputKind.touch,
  );

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final isBack =
        key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyP;
    if (isBack) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    final isAction =
        key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter;
    // Arrows walk through a menu. The web binds them to scrolling otherwise.
    final step = switch (key) {
      LogicalKeyboardKey.arrowDown || LogicalKeyboardKey.arrowRight => 1,
      LogicalKeyboardKey.arrowUp || LogicalKeyboardKey.arrowLeft => -1,
      _ => 0,
    };
    if (_menu != Menu.none && step != 0) {
      final focused = FocusManager.instance.primaryFocus;
      if (event is! KeyUpEvent) {
        step > 0 ? focused?.nextFocus() : focused?.previousFocus();
      }
      return KeyEventResult.handled;
    }
    // In a menu these keys belong to whichever button has the focus.
    if (!isAction || _menu != Menu.none) return KeyEventResult.ignored;
    // Holding the key down must not drop slab after slab.
    if (event is KeyDownEvent) _press(InputKind.keyboard);
    return KeyEventResult.handled;
  }

  void _onTick(double dt) {
    final world = _world!;
    if (_menu == Menu.none) _game.advance(dt);
    world
      ..showHint = !_save.hasLearned
      ..reducedMotion = MediaQuery.disableAnimationsOf(context)
      ..update(dt);
    for (final entrance in [_pauseSheet, _settingsSheet, _prompt]) {
      entrance.update(dt);
    }
    final (phase, _) = _shown;
    if (_game.phase != phase) _onPhase(isFirst: phase == null);
    final ink = world.ink.toARGB32();
    if ((_game.phase, ink) != _shown) {
      setState(() => _shown = (_game.phase, ink));
    }
  }

  void _onPhase({required bool isFirst}) {
    switch (_game.phase) {
      case Phase.title:
        _world!.bestToBeat = _game.best;
        _prompt.open(delay: isFirst ? 2.3 : 1);
      case Phase.playing:
        _prompt.close();
      case Phase.over:
        _prompt.open(delay: 2.6);
        if (_game.best > _save.best) _save.best = _game.best;
    }
  }

  // --- Widgets ---

  @override
  Widget build(BuildContext context) {
    final world = _world;
    if (world == null) return const Opening(progress: 0);
    world.viewSize = MediaQuery.sizeOf(context);
    final isAtRest = _menu == Menu.none && _game.phase == Phase.title;
    return PopScope(
      canPop: isAtRest,
      onPopInvokedWithResult: (didPop, _) => didPop ? null : _back(),
      child: Focus(
        focusNode: _focus,
        autofocus: true,
        onKeyEvent: _onKey,
        child: Stack(
          fit: StackFit.expand,
          children: [
            Listener(
              behavior: HitTestBehavior.opaque,
              // Pointer down rather than a tap, since a drop has to feel
              // immediate.
              onPointerDown: _onPointerDown,
              child: SceneView(
                world.scene,
                onTick: (_, dt) => _onTick(dt),
                maxFrameRate: _save.frameRate.limit,
                // Compiles what every tier draws, so changing quality later
                // never stalls a frame.
                warmUp: true,
                warmUpAllShadingTiers: true,
                onWarmUpProgress: (progress) => _warmth = progress.fraction,
                loadingBuilder: (_, _) => Opening(progress: _warmth),
              ),
            ),
            ..._overlays(world),
          ],
        ),
      ),
    );
  }

  List<Widget> _overlays(World world) {
    final ink = world.ink;
    final safe = MediaQuery.paddingOf(context);
    final isPlaying = _game.phase == Phase.playing;
    return [
      IgnorePointer(
        child: Align(
          alignment: const Alignment(0, 0.93),
          child: ListenableBuilder(
            listenable: _prompt,
            builder: (_, child) => Opacity(
              opacity: _prompt[0],
              child: Transform.translate(
                offset: Offset(0, 14 * (1 - _prompt[0])),
                child: child,
              ),
            ),
            child: Words(
              '${_input.verb} to '
              '${_game.phase == Phase.over ? 'build again' : 'begin'}',
              17,
              color: ink,
            ),
          ),
        ),
      ),
      Positioned(
        top: safe.top + 8,
        right: safe.right + 24,
        child: WordButton(
          isPlaying ? 'Pause' : 'Settings',
          size: 15,
          color: ink,
          onPressed: () => isPlaying ? _pause() : _open(Menu.settings),
        ),
      ),
      if (_menu != Menu.none)
        // A press beside a sheet closes it instead of dropping a stone.
        GestureDetector(behavior: HitTestBehavior.opaque, onTap: _back),
      _sheet(Menu.pause, 'PAUSED', _pauseSheet, [
        for (final (label, action) in [
          ('Resume', _closeMenus),
          ('Start over', _start),
          ('Settings', () => _open(Menu.settings)),
          ('Leave', _quit),
        ])
          WordButton(
            label,
            color: ink,
            onPressed: action,
            autofocus: label == 'Resume',
          ),
      ]),
      _sheet(Menu.settings, 'SETTINGS', _settingsSheet, [
        Choices(
          // What Auto chose is news, a tier picked by hand is not.
          _save.quality == QualityChoice.auto
              ? 'Quality, now ${world.scene.renderQuality.effectiveTier.name}'
              : 'Quality',
          {for (final choice in QualityChoice.values) choice: choice.label},
          chosen: _save.quality,
          color: ink,
          onChosen: (choice) => _save.quality = choice,
        ),
        Choices(
          'Frames a second',
          {for (final choice in FrameRateChoice.values) choice: choice.label},
          chosen: _save.frameRate,
          color: ink,
          onChosen: (choice) => _save.frameRate = choice,
        ),
        Choices(
          'Haptics',
          const {true: 'On', false: 'Off'},
          chosen: _save.haptics,
          color: ink,
          onChosen: (isOn) => _save.haptics = isOn,
        ),
        WordButton('Done', color: ink, onPressed: _back, autofocus: true),
      ]),
    ];
  }

  // A sheet on its way out takes no input and no focus.
  Widget _sheet(
    Menu menu,
    String title,
    Entrance entrance,
    List<Widget> children,
  ) => IgnorePointer(
    ignoring: _menu != menu,
    child: ExcludeFocus(
      excluding: _menu != menu,
      child: FocusScope(
        node: _scopes[menu],
        child: Sheet(
          entrance: entrance,
          paper: _world!.paper,
          ink: _world!.ink,
          title: title,
          children: children,
        ),
      ),
    ),
  );
}
