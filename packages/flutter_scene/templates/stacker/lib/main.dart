import 'dart:ui' show PointerDeviceKind;

import 'package:flutter/foundation.dart' show defaultTargetPlatform;
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_scene_soloud/flutter_scene_soloud.dart';
import 'package:vector_math/vector_math.dart' show Vector2;

import 'game.dart';
import 'interface.dart';
import 'menu.dart';
import 'shell.dart';
import 'sound.dart';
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
  late final Sound _sound = Sound(_game, SoloudAudioEngine());
  final FocusNode _focus = FocusNode();
  World? _world;
  QualityChoice? _quality;
  double _warmth = 0;

  Menu _menu = Menu.none;
  InputKind _input = switch (defaultTargetPlatform) {
    TargetPlatform.android || TargetPlatform.iOS => InputKind.touch,
    _ => InputKind.mouse,
  };

  // What the interface was last told to show.
  Phase? _phase;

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
    final type = await Lettering.load();
    if (!mounted) return;
    final world = World(_game, type, _sound)..onImpact = _feel;
    // The opening is there to be heard, so it waits for the sounds a moment.
    await _sound
        .load(world.scene.root)
        .timeout(const Duration(seconds: 2), onTimeout: () {});
    if (!mounted) return;
    world.scene.renderQuality.changes.addListener(_onQualityChanged);
    setState(() => _world = world);
    _applySave();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sound.dispose();
    _focus.dispose();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    final isAway =
        state == AppLifecycleState.hidden || state == AppLifecycleState.paused;
    if (isAway) _pause();
  }

  void _onQualityChanged() => _refreshMenu();

  // The player's choice wins. Only Auto lets the engine move the tier.
  void _applySave() {
    if (!mounted) return;
    setState(() {});
    // A player who turned the sound off hears none before that is read.
    _sound.on = _save.isLoaded && _save.sound;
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
    _refreshMenu(direction: _rolling);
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
    SceneDevCommands.unregister('game.sound');
    SceneDevCommands.register(
      SceneDevCommand(
        'game.sound',
        summary: 'Returns the level of each bus and the last sounds played.',
        handler: (_) => _sound.describe(),
      ),
    );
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
    'detail': _save.quality.name,
    'pace': _save.frameRate.name,
    'touch': _save.haptics,
    'sound': _save.sound,
    if (_world case final world? when _items.isNotEmpty) ...{
      'focus': world.menuFocus,
      // Where to press each stone, from the top one down.
      'stones': [
        for (final place in world.menuPlaces)
          '${((place.left + place.right) / 2).round()} '
              '${((place.top + place.bottom) / 2).round()} '
              '${(place.right - place.left).round()}',
      ].join(', '),
    },
  };

  // Plays by the same rules as anyone, one fixed step at a time.
  void _playTo(int slabs) {
    if (slabs == 0) {
      _quit();
      _phase = null;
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
    // Nothing lands until the world is moving again after a pause.
    if (_menu != Menu.none || _world!.flow < 0.9) return;
    if (_input != kind) _input = kind;
    _world!.pressVerb = _input.verb;
    if (_game.phase != Phase.playing) _world?.bestToBeat = _game.best;
    _game.press();
  }

  void _pause() {
    if (_menu != Menu.none || _game.phase != Phase.playing) return;
    _open(Menu.pause);
  }

  void _open(Menu menu) {
    final world = _world;
    if (world == null || menu == _menu) return;
    // Going back rolls the stones back.
    final direction = menu == Menu.pause && _menu == Menu.settings ? -1 : 1;
    _menu = menu;
    world
      ..isHeld = _game.phase == Phase.playing && menu != Menu.none
      ..menuFocus = 0;
    if (menu == Menu.none && _game.phase != Phase.over) {
      world.hideMenu();
    } else {
      world.showMenu(_items, arrival: _arrival, direction: direction);
    }
    _markCorner();
    setState(() {});
  }

  void _closeMenus() => _open(Menu.none);

  // Carves whatever has changed on the stones that are already out.
  void _refreshMenu({int direction = 1}) {
    if (!mounted) return;
    if (_items.isNotEmpty) {
      _world?.showMenu(_items, arrival: _arrival, direction: direction);
    }
    setState(() {});
  }

  Arrival get _arrival =>
      _game.phase == Phase.over ? Arrival.raised : Arrival.shoved;

  /// The stones on show, from the top one down.
  List<MenuItem> get _items => switch (_menu) {
    Menu.pause => [
      MenuItem('Carry on', act: (_) => _closeMenus()),
      MenuItem('Start again', act: (_) => _start()),
      MenuItem('Settings', act: (_) => _open(Menu.settings)),
      MenuItem('Walk away', act: (_) => _quit()),
    ],
    Menu.settings => [
      _choice(
        'Detail',
        QualityChoice.values,
        _save.quality,
        (value) => (
          value.label,
          switch (value) {
            QualityChoice.auto => Picture.balance,
            QualityChoice.low => Picture.one,
            QualityChoice.medium => Picture.two,
            QualityChoice.high => Picture.three,
          },
        ),
        (value) => _save.quality = value,
        // How much is being drawn right now, which is news when the choice was
        // left to the engine.
        level: (_world?.look.tier.index ?? 0) + 1,
      ),
      _pace(),
      _choice(
        'Sound',
        const [true, false],
        _save.sound,
        (isOn) =>
            isOn ? ('Heard', Picture.ringing) : ('Hushed', Picture.sunken),
        (isOn) => _save.sound = isOn,
      ),
      _choice(
        'Touch',
        const [true, false],
        _save.haptics,
        (isOn) => isOn ? ('Felt', Picture.sunny) : ('Still', Picture.shaded),
        (isOn) => _save.haptics = isOn,
      ),
      MenuItem('Done', act: (_) => _back()),
    ],
    Menu.none when _game.phase == Phase.over && _isWritten => [
      MenuItem('Build again', act: (_) => _start()),
      MenuItem('Walk away', act: (_) => _quit()),
    ],
    Menu.none => const [],
  };

  // A stone with a value on each side, set by rolling it over.
  MenuItem _choice<T>(
    String note,
    List<T> values,
    T chosen,
    (String, Picture) Function(T value) face,
    void Function(T value) choose, {
    int level = 0,
  }) {
    T after(int step) =>
        values[(values.indexOf(chosen) + step) % values.length];
    final (word, picture) = face(chosen);
    final (nextWord, nextPicture) = face(after(1));
    return MenuItem(
      word,
      picture: picture,
      note: note,
      next: MenuItem(nextWord, picture: nextPicture),
      level: level,
      act: (step) {
        _rolling = step;
        choose(after(step));
        _rolling = 1;
      },
    );
  }

  // Which way the stones roll for the change being made.
  int _rolling = 1;

  MenuItem _pace() {
    const values = FrameRateChoice.values;
    final at = values.indexOf(_save.frameRate);
    return MenuItem(
      '',
      picture: Picture.groove,
      note: 'Pace',
      notches: [for (final value in values) value.label],
      notch: at,
      act: (step) => _save.frameRate = values[(at + step) % values.length],
      pick: (notch) => _save.frameRate = values[notch],
    );
  }

  void _markCorner() => _world?.corner.show(switch (_menu) {
    Menu.none when _game.phase == Phase.playing => CornerMark.pause,
    Menu.none => CornerMark.settings,
    _ => CornerMark.resume,
  });

  void _pressStone(int index, [int step = 1]) {
    final items = _items;
    if (index >= items.length) return;
    _world!
      ..menuFocus = index
      ..pressMenu();
    if (_save.haptics) HapticFeedback.selectionClick();
    items[index].act?.call(step);
  }

  void _pressCorner() {
    _world!.corner.press();
    if (_menu != Menu.none) return _back();
    _game.phase == Phase.playing ? _pause() : _open(Menu.settings);
  }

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
    isMiss ? _sound.topple(drop) : _sound.setDown(drop);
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

  void _onPointerDown(PointerDownEvent event) {
    final world = _world!;
    if (world.corner.contains(_fromMiddle(event.localPosition))) {
      return _pressCorner();
    }
    final stone = _stoneAt(event.localPosition);
    if (stone != null) {
      // On a stone with a value, the near end steps it back.
      final place = world.menuPlaces[stone];
      final isBack = event.localPosition.dx < place.left + place.width * 0.3;
      final item = _items[stone];
      if (item.pick case final pick?) {
        world.menuFocus = stone;
        _pegHeld = stone;
        pick(world.notchUnder(event.localPosition.dx, stone));
        return;
      }
      final hasValue = item.note != null;
      return _pressStone(stone, hasValue && isBack ? -1 : 1);
    }
    // A press beside an open menu puts it away.
    if (_menu != Menu.none) return _back();
    _press(
      event.kind == PointerDeviceKind.mouse ? InputKind.mouse : InputKind.touch,
    );
  }

  // The stone whose peg is under the hand.
  int? _pegHeld;

  void _onPointerMove(PointerMoveEvent event) {
    final stone = _pegHeld;
    if (stone == null || stone >= _items.length) return;
    final item = _items[stone];
    final notch = _world!.notchUnder(event.localPosition.dx, stone);
    if (notch != item.notch) item.pick?.call(notch);
  }

  void _onHover(PointerHoverEvent event) {
    final world = _world!;
    world.corner.isLit = world.corner.contains(
      _fromMiddle(event.localPosition),
    );
    final stone = _stoneAt(event.localPosition);
    if (stone != null) world.menuFocus = stone;
  }

  Vector2 _fromMiddle(Offset at) {
    final size = _world!.viewSize;
    return Vector2(at.dx - size.width / 2, at.dy - size.height / 2);
  }

  int? _stoneAt(Offset at) {
    final places = _world!.menuPlaces;
    final index = places.indexWhere(
      (place) =>
          at.dx >= place.left &&
          at.dx <= place.right &&
          at.dy >= place.top &&
          at.dy <= place.bottom,
    );
    return index < 0 || index >= _items.length ? null : index;
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent event) {
    final key = event.logicalKey;
    final isBack =
        key == LogicalKeyboardKey.escape || key == LogicalKeyboardKey.keyP;
    if (isBack) {
      if (event is KeyDownEvent) _back();
      return KeyEventResult.handled;
    }
    final (down, across) = switch (key) {
      LogicalKeyboardKey.arrowDown => (1, 0),
      LogicalKeyboardKey.arrowUp => (-1, 0),
      LogicalKeyboardKey.arrowRight => (0, 1),
      LogicalKeyboardKey.arrowLeft => (0, -1),
      _ => (0, 0),
    };
    final items = _items;
    if (items.isNotEmpty) {
      final world = _world!;
      if (event is KeyUpEvent) return KeyEventResult.ignored;
      if (down != 0) {
        world.menuFocus = (world.menuFocus + down) % items.length;
        return KeyEventResult.handled;
      }
      if (across != 0 && items[world.menuFocus].note != null) {
        _pressStone(world.menuFocus, across);
        return KeyEventResult.handled;
      }
    }
    final isAction =
        key == LogicalKeyboardKey.space || key == LogicalKeyboardKey.enter;
    if (!isAction) return KeyEventResult.ignored;
    // Holding the key down must not drop slab after slab.
    if (event is! KeyDownEvent) return KeyEventResult.handled;
    items.isEmpty ? _press(InputKind.keyboard) : _pressStone(_world!.menuFocus);
    return KeyEventResult.handled;
  }

  void _onTick(double dt) {
    final world = _world!;
    _game.advance(dt * world.flow);
    if (_game.phase != _phase) {
      _phase = _game.phase;
      _isWritten = false;
      if (_phase == Phase.title) world.bestToBeat = _game.best;
      if (_phase == Phase.over && _game.best > _save.best) {
        _save.best = _game.best;
      }
      _markCorner();
      if (_items.isEmpty) world.hideMenu();
      setState(() {});
    }
    // The way back in comes once the page has been read.
    if (_phase == Phase.over && !_isWritten && world.isWritten) {
      _isWritten = true;
      _refreshMenu();
    }
    world
      ..showHint = !_save.hasLearned
      ..pressVerb = _input.verb
      ..reducedMotion = MediaQuery.disableAnimationsOf(context)
      ..update(dt);
  }

  bool _isWritten = false;

  // --- Widgets ---

  @override
  Widget build(BuildContext context) {
    final world = _world;
    if (world == null) return const Opening(progress: 0);
    final safe = MediaQuery.paddingOf(context);
    world
      ..viewSize = MediaQuery.sizeOf(context)
      ..pixelRatio = MediaQuery.devicePixelRatioOf(context)
      ..safeTop = safe.top
      ..safeBottom = safe.bottom;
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
              onPointerMove: _onPointerMove,
              onPointerUp: (_) => _pegHeld = null,
              onPointerCancel: (_) => _pegHeld = null,
              onPointerHover: _onHover,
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
            ..._spoken(world),
          ],
        ),
      ),
    );
  }

  // What is drawn in the scene, said again for a screen reader.
  List<Widget> _spoken(World world) {
    Widget button(Rect place, String label, VoidCallback onTap) =>
        Positioned.fromRect(
          rect: place,
          child: Semantics(button: true, label: label, onTap: onTap),
        );
    final size = world.viewSize;
    final isPlaying = _menu == Menu.none && _game.phase == Phase.playing;
    return [
      button(
        Rect.fromLTWH(size.width - 74, world.safeTop + 14, 60, 60),
        _menu != Menu.none ? 'Back' : (isPlaying ? 'Pause' : 'Settings'),
        _pressCorner,
      ),
      for (final (i, item) in _items.indexed)
        if (i < world.menuPlaces.length)
          button(
            Rect.fromLTRB(
              world.menuPlaces[i].left,
              world.menuPlaces[i].top,
              world.menuPlaces[i].right,
              world.menuPlaces[i].bottom,
            ),
            [
              ?item.note,
              item.notches.isEmpty ? item.word : item.notches[item.notch],
            ].join(', '),
            () => _pressStone(i),
          ),
    ];
  }
}
