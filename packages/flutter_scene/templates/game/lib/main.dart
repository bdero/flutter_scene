import 'dart:math' as math;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_scene/scene.dart';
import 'package:vector_math/vector_math.dart' as vm;

void main() => runApp(
  const Directionality(
    textDirection: TextDirection.ltr,
    child: DefaultTextStyle(
      style: TextStyle(
        color: Color(0xFFFFFFFF),
        fontSize: 16,
        shadows: [Shadow(color: Color(0xCC000000), blurRadius: 4)],
      ),
      child: GameView(),
    ),
  ),
);

/// Owns the scene and the game state. The widget below only shows it.
class Game {
  static const double arenaSize = 24;
  static const int coinCount = 8;

  final Scene scene = Scene();
  final ValueNotifier<int> score = ValueNotifier(0);
  final List<Node> coins = [];
  final math.Random _random = math.Random(7);

  late final Node player;

  /// Where the player is steering, x to the right and y forward, each in
  /// -1 to 1.
  final vm.Vector2 move = vm.Vector2.zero();

  Future<void> load() async {
    await Scene.initializeStaticResources();
    buildWorld();
    _registerDevCommands();
  }

  /// Builds the level. Geometry and materials need the engine's static
  /// resources, so this runs after they load.
  void buildWorld() {
    scene.directionalLight = DirectionalLight(
      direction: vm.Vector3(-0.4, -1, -0.3),
      castsShadow: true,
    );

    scene.add(
      Node(
        name: 'Ground',
        mesh: Mesh(
          PlaneGeometry(width: arenaSize, depth: arenaSize),
          PhysicallyBasedMaterial()
            ..setBaseColor(const Color(0xFF4C8C5A).toRgba()),
        ),
      ),
    );

    player = Node(
      name: 'Player',
      mesh: Mesh(
        CapsuleGeometry(radius: 0.4, height: 0.8),
        PhysicallyBasedMaterial()
          ..setBaseColor(const Color(0xFF2F6FED).toRgba()),
      ),
    )..position = vm.Vector3(0, 0.8, 0);
    player.addComponent(PlayerMover(this));
    scene.add(player);

    final coinMesh = Mesh(
      TorusGeometry(radius: 0.35, tubeRadius: 0.1),
      PhysicallyBasedMaterial()..setBaseColor(const Color(0xFFFFC83D).toRgba()),
    );
    for (var i = 0; i < coinCount; i++) {
      final coin = Node(name: 'Coin', mesh: coinMesh)..addComponent(Spin());
      _placeCoin(coin);
      coins.add(coin);
      scene.add(coin);
    }

    scene.add(
      Node(name: 'Camera')
        ..addComponent(CameraComponent(activateOnMount: true))
        ..addComponent(FollowCameraController(followTarget: player)),
    );
  }

  /// Whole-game logic. Per-object behavior lives in the components below.
  void tick(double deltaSeconds) {
    final at = player.position;
    for (final coin in coins) {
      final offset = coin.position - at;
      offset.y = 0;
      if (offset.length > 0.9) continue;
      score.value++;
      _placeCoin(coin);
    }
  }

  void reset() {
    score.value = 0;
    player.position = vm.Vector3(0, 0.8, 0);
    coins.forEach(_placeCoin);
  }

  // Puts [coin] somewhere on the ground, clear of the player.
  void _placeCoin(Node coin) {
    final reach = arenaSize / 2 - 2;
    final at = player.position;
    vm.Vector3 spot;
    do {
      spot = vm.Vector3(
        (_random.nextDouble() * 2 - 1) * reach,
        0.8,
        (_random.nextDouble() * 2 - 1) * reach,
      );
    } while ((spot - at).length < 3);
    coin.position = spot;
  }

  // Commands a terminal or a coding agent can call on the running game with
  // `dart run flutter_scene:dev call <name>`. Debug builds only.
  void _registerDevCommands() {
    SceneDevCommands.register(
      SceneDevCommand(
        'game.reset',
        summary: 'Clears the score and puts everything back.',
        handler: (_) {
          reset();
          return {'score': score.value};
        },
      ),
    );
    SceneDevCommands.register(
      SceneDevCommand(
        'game.teleport',
        summary: 'Moves the player to a spot on the ground.',
        arguments: const [
          SceneDevArgument('x', SceneDevArgumentType.number, required: true),
          SceneDevArgument('z', SceneDevArgumentType.number, required: true),
        ],
        handler: (args) {
          player.position = vm.Vector3(
            (args['x']! as num).toDouble(),
            0.8,
            (args['z']! as num).toDouble(),
          );
          return {'score': score.value};
        },
      ),
    );
  }
}

/// Walks its node across the ground, relative to where the camera looks.
class PlayerMover extends Component {
  PlayerMover(this.game);

  final Game game;
  static const double speed = 6;

  @override
  void update(double deltaSeconds) {
    final move = game.move;
    if (move.length2 == 0) return;
    final camera = game.scene.camera;
    if (camera == null) return;
    final direction =
        camera.horizontalRight * move.x + camera.horizontalForward * move.y;
    if (direction.length2 == 0) return;
    direction.normalize();

    final reach = Game.arenaSize / 2 - 0.5;
    final next = node.position + direction * (speed * deltaSeconds);
    next.x = next.x.clamp(-reach, reach);
    next.z = next.z.clamp(-reach, reach);
    node.position = next;
  }
}

/// Turns its node about the vertical axis.
class Spin extends Component {
  double _angle = 0;

  @override
  void update(double deltaSeconds) {
    _angle += deltaSeconds * 2;
    node.rotation = vm.Quaternion.axisAngle(vm.Vector3(0, 1, 0), _angle);
  }
}

/// Shows the game and feeds it input.
class GameView extends StatefulWidget {
  const GameView({super.key});

  @override
  State<GameView> createState() => _GameViewState();
}

class _GameViewState extends State<GameView> {
  final Game game = Game();
  bool _ready = false;

  @override
  void initState() {
    super.initState();
    game.load().then((_) {
      if (mounted) setState(() => _ready = true);
    });
  }

  void _tick(Duration elapsed, double deltaSeconds) {
    final keys = HardwareKeyboard.instance.logicalKeysPressed;
    bool held(LogicalKeyboardKey a, LogicalKeyboardKey b) =>
        keys.contains(a) || keys.contains(b);
    game.move.setValues(
      (held(LogicalKeyboardKey.keyD, LogicalKeyboardKey.arrowRight) ? 1.0 : 0) -
          (held(LogicalKeyboardKey.keyA, LogicalKeyboardKey.arrowLeft)
              ? 1.0
              : 0),
      (held(LogicalKeyboardKey.keyW, LogicalKeyboardKey.arrowUp) ? 1.0 : 0) -
          (held(LogicalKeyboardKey.keyS, LogicalKeyboardKey.arrowDown)
              ? 1.0
              : 0),
    );
    game.tick(deltaSeconds);
  }

  @override
  Widget build(BuildContext context) {
    if (!_ready) return const Center(child: Text('Loading'));
    final camera = game.scene.root
        .getChildByName('Camera')!
        .getComponent<FollowCameraController>()!;
    return Stack(
      children: [
        CameraControls(
          controller: camera,
          child: SceneView(game.scene, onTick: _tick),
        ),
        Positioned(
          left: 16,
          top: 16,
          child: ValueListenableBuilder<int>(
            valueListenable: game.score,
            builder: (context, score, _) =>
                Text('Coins $score', style: const TextStyle(fontSize: 28)),
          ),
        ),
        const Positioned(
          left: 16,
          bottom: 16,
          child: Text('WASD or the arrow keys to move, drag to look'),
        ),
      ],
    );
  }
}
