import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/node.dart';

/// Base for a component that changes a character's pose after its
/// animations have blended and before anything is drawn.
///
/// `TwoBoneIkComponent` and `LookAtComponent` are two. Extend it for one of
/// your own, such as a foot that finds the ground. Read where the animations
/// put a bone from its `globalTransform`, and change it with [turn] or
/// [move]. The engine takes the change back before the next frame, so every
/// run starts from the animated pose.
///
/// ```dart
/// class LowerHips extends PoseModifierComponent {
///   LowerHips(this.hips);
///   final Node hips;
///   double drop = 0;
///
///   @override
///   void modifyPose(double deltaSeconds) =>
///       move(hips, hips.position - Vector3(0, drop * weight, 0));
/// }
/// ```
/// {@category Animation}
abstract class PoseModifierComponent extends Component implements PoseModifier {
  /// Creates a modifier.
  PoseModifierComponent({this.weight = 1, this.order = 0});

  /// How much of the change shows, from 0 to 1. At 0 [modifyPose] does not
  /// run.
  double weight;

  /// When this runs among the scene's modifiers, the lowest first. One that
  /// moves the hips goes before those that reach from them.
  int order;

  PoseModifierStack? _stack;

  /// Changes the pose by [weight], through [turn] and [move].
  void modifyPose(double deltaSeconds);

  /// Sets [bone]'s rotation in its parent, for this frame.
  @protected
  void turn(Node bone, Quaternion rotation) =>
      _stack?.setPose(bone, rotation: rotation);

  /// Sets [bone]'s position in its parent, for this frame.
  @protected
  void move(Node bone, Vector3 position) =>
      _stack?.setPose(bone, translation: position);

  @override
  void onMount() {
    node.internalRenderScene?.ensureAnimationResolver().modifierStack.add(this);
  }

  @override
  void onUnmount() {
    node.internalRenderScene?.animationResolver?.modifierStack.remove(this);
  }

  @internal
  @override
  Node get modifierNode => node;

  @internal
  @override
  int get modifierOrder => order;

  @internal
  @override
  void runModifier(PoseModifierStack stack, double deltaSeconds) {
    if (!enabled || !isLoaded || weight <= 0) return;
    _stack = stack;
    modifyPose(deltaSeconds);
    _stack = null;
  }

  @internal
  @override
  Map<String, Object?> describeModifier() => {
    'kind': '$runtimeType',
    'enabled': enabled,
    'weight': weight,
    'order': order,
  };
}
