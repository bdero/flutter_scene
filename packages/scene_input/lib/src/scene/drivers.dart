import 'package:scene3d/kit.dart' show ThirdPersonControllerComponent;
import 'package:scene3d/scene.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_input/src/core/actions.dart';
import 'package:scene_input/src/core/player_input.dart';
import 'package:scene_input/src/scene/input_host.dart';

/// Feeds a [ThirdPersonControllerComponent] from actions.
/// {@category Scene integration}
extension ThirdPersonControllerInput on ThirdPersonControllerComponent {
  /// Sets move intent from [move] (+Y forward), running from [sprint], and
  /// jumps on a [jump] press. [cameraHeadingYaw] makes movement camera
  /// relative. Call once per frame.
  void applyInput(
    InputWindow input, {
    VectorAction? move,
    ButtonAction? sprint,
    ButtonAction? jump,
    double? cameraHeadingYaw,
  }) {
    setMoveInput(
      move == null ? Vector2.zero() : input.vector(move),
      isRunning: sprint != null && input.button(sprint).pressed,
      cameraHeadingYaw: cameraHeadingYaw,
    );
    if (jump != null && input.button(jump).justPressed) this.jump();
  }
}

/// A component that finds its node's player and applies it each frame.
/// {@category Scene integration}
abstract base class InputDriver<T extends Component> extends Component {
  /// The player this driver reads, or null to use the node's
  /// [NodeInput.playerInput].
  PlayerInput? player;

  /// The component on the same node this driver feeds.
  T? get target => node.getComponent<T>();

  /// Applies [input] to [target].
  void apply(InputWindow input, T target);

  @override
  void update(double deltaSeconds) {
    final input = player ?? node.playerInput;
    final controlled = target;
    if (input == null || controlled == null) return;
    apply(input, controlled);
  }
}

/// Drives the [ThirdPersonControllerComponent] on its node.
/// {@category Scene integration}
final class CharacterInputDriver
    extends InputDriver<ThirdPersonControllerComponent> {
  /// A driver reading [move], [sprint], and [jump]. [cameraHeadingYaw] makes
  /// movement camera relative when given.
  CharacterInputDriver({
    this.move,
    this.sprint,
    this.jump,
    this.cameraHeadingYaw,
  });

  /// Planar movement, +Y forward.
  final VectorAction? move;

  /// Held to run.
  final ButtonAction? sprint;

  /// Pressed to jump.
  final ButtonAction? jump;

  /// The camera heading movement is relative to, read each frame.
  final double Function()? cameraHeadingYaw;

  @override
  void apply(InputWindow input, ThirdPersonControllerComponent target) =>
      target.applyInput(
        input,
        move: move,
        sprint: sprint,
        jump: jump,
        cameraHeadingYaw: cameraHeadingYaw?.call(),
      );
}
