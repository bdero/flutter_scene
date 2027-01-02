part of '../animation.dart';

/// Something that changes a pose once the animations have blended, such as
/// a leg reaching for the ground.
abstract interface class PoseModifier {
  /// The node the modifier belongs to.
  Node get modifierNode;

  /// When it runs among the modifiers of its scene, the lowest first.
  int get modifierOrder;

  /// Changes the pose, through [PoseModifierStack.setPose].
  void runModifier(PoseModifierStack stack, double deltaSeconds);

  /// What the modifier is doing, as JSON, for a debugging tool.
  Map<String, Object?> describeModifier();
}

/// Runs a scene's pose modifiers, and takes their changes back before the
/// next frame.
///
/// A modifier starts from what the animations left, or from where code put
/// the node, and never from its own last result. Without that a reach of
/// half weight would creep to the whole way in a few frames on a node
/// nothing animates.
class PoseModifierStack {
  final List<PoseModifier> _modifiers = [];
  final Map<Node, _Modified> _changed = {};

  /// The modifiers, in the order they were added.
  List<PoseModifier> get modifiers => List.unmodifiable(_modifiers);

  /// Starts running [modifier].
  void add(PoseModifier modifier) {
    if (!_modifiers.contains(modifier)) _modifiers.add(modifier);
  }

  /// Stops running [modifier].
  void remove(PoseModifier modifier) => _modifiers.remove(modifier);

  /// The transform [node] had before modifiers changed it, or null when
  /// they have not, or something else has moved it since.
  DecomposedTransform? _before(Node node) {
    final changed = _changed[node];
    final now = node.localTransformTrs;
    if (changed == null || now == null || !changed.after._sameAs(now)) {
      return null;
    }
    return changed.before;
  }

  void _restore() {
    if (_changed.isEmpty) return;
    for (final node in _changed.keys) {
      final before = _before(node);
      if (before != null) node.setLocalTransformTrs(before.clone());
    }
    _changed.clear();
  }

  void _run(double deltaSeconds) {
    // Sorted here and not when added, since an order may change. Stable, so
    // equals run in the order they were added.
    for (var i = 1; i < _modifiers.length; i++) {
      final modifier = _modifiers[i];
      var at = i;
      while (at > 0 &&
          _modifiers[at - 1].modifierOrder > modifier.modifierOrder) {
        _modifiers[at] = _modifiers[at - 1];
        at--;
      }
      _modifiers[at] = modifier;
    }
    for (final modifier in [..._modifiers]) {
      modifier.runModifier(this, deltaSeconds);
    }
  }

  /// Gives [node] a local [rotation] or [translation] for this frame.
  void setPose(Node node, {Quaternion? rotation, Vector3? translation}) {
    final pose = NodePose._transformOf(node);
    final changed = _changed[node] ??= _Modified(pose.clone());
    if (rotation != null) pose.rotation.setFrom(rotation..normalize());
    if (translation != null) pose.translation.setFrom(translation);
    node.setLocalTransformTrs(pose);
    changed.after = pose.clone();
  }
}

class _Modified {
  _Modified(this.before) : after = before;

  final DecomposedTransform before;
  DecomposedTransform after;
}
