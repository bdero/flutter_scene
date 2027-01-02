import 'package:scene3d/scene.dart';

import 'package:scene_input/src/core/input_system.dart';
import 'package:scene_input/src/core/player_input.dart';

/// Advances an [InputSystem]'s read windows on a scene's clock, ahead of every
/// component: the frame window at the start of each tick and the fixed window
/// before each fixed step.
///
/// Install it with [InputHost.attach], which also lets components find their
/// player through [NodeInput.playerInput]. A host package wraps that in a
/// `Scene.attachInput` that connects its keyboard and mouse as well.
/// {@category Scene integration}
final class InputHost extends SceneTickListener {
  /// A host advancing [system].
  InputHost(this.system);

  /// Advances [system] (default [InputSystem.instance]) with [scene]'s ticks
  /// and makes its default player the one [NodeInput.playerInput] finds.
  /// Connects no devices, which is the host's part.
  ///
  /// Returns the installed host. Pass it to [Scene.removeTickListener] to
  /// detach.
  static InputHost attach(Scene scene, [InputSystem? system]) {
    final resolved = system ?? InputSystem.instance;
    final host = InputHost(resolved);
    scene.addTickListener(host);
    final previous = scene.root.getComponent<InputRoot>();
    if (previous != null) scene.root.removeComponent(previous);
    scene.root.addComponent(InputRoot(resolved));
    return host;
  }

  /// The system advanced.
  final InputSystem system;

  @override
  void beforeTick(double deltaSeconds) => system.advanceFrame(deltaSeconds);

  @override
  void beforeFixedStep(double fixedDt) => system.advanceFixedStep(fixedDt);
}

/// Marks a scene root with the [InputSystem] its components read. Added by
/// [InputHost.attach].
/// {@category Scene integration}
final class InputRoot extends Component {
  /// A root reading [system].
  InputRoot(this.system);

  /// The system components under this root read.
  final InputSystem system;
}

/// Assigns [player] to this node's subtree, for split screen or any scene
/// where different nodes answer to different players.
/// {@category Scene integration}
final class PlayerBinding extends Component {
  /// Binds this node and its descendants to [player].
  PlayerBinding(this.player);

  /// The player this subtree reads.
  final PlayerInput player;
}

/// Finds the player a node answers to.
/// {@category Scene integration}
extension NodeInput on Node {
  /// The nearest ancestor-or-self [PlayerBinding]'s player, else the default
  /// player of the scene's [InputRoot], else null when the scene has no input
  /// attached.
  PlayerInput? get playerInput {
    for (Node? node = this; node != null; node = node.parent) {
      final binding = node.getComponent<PlayerBinding>();
      if (binding != null) return binding.player;
      final root = node.getComponent<InputRoot>();
      if (root != null) return root.system.defaultPlayer;
    }
    return null;
  }
}
