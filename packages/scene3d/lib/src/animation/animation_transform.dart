part of '../animation.dart';

/// A decomposed animation transform consisting of a translation, rotation, and scale.
class DecomposedTransform {
  /// The translation component of the transform.
  Vector3 translation = Vector3.zero();

  /// The rotation component of the transform.
  Quaternion rotation = Quaternion.identity();

  /// The scale component of the transform.
  Vector3 scale = Vector3.all(1.0);

  /// Constructs a new instance of [DecomposedTransform].
  DecomposedTransform({
    required this.translation,
    required this.rotation,
    required this.scale,
  });

  /// Constructs a new instance of [DecomposedTransform] from a [Matrix4].
  DecomposedTransform.fromMatrix(Matrix4 matrix) {
    matrix.decompose(translation, rotation, scale);

    // TODO(bdero): Why do some of the bind pose quaternions end up being more
    //              than 180 degrees?
    double angle = 2 * acos(rotation.w);
    if (angle >= pi) {
      rotation.setAxisAngle(-rotation.axis, 2 * pi - angle);
    }
  }

  /// Converts this [DecomposedTransform] to a [Matrix4].
  Matrix4 toMatrix4() {
    return Matrix4.compose(translation, rotation, scale);
  }

  /// Copies [other]'s components into this transform's own.
  void _setFrom(DecomposedTransform other) {
    translation.setFrom(other.translation);
    rotation.setFrom(other.rotation);
    scale.setFrom(other.scale);
  }

  /// Returns a deep copy of this transform.
  DecomposedTransform clone() {
    return DecomposedTransform(
      translation: translation.clone(),
      rotation: rotation.clone(),
      scale: scale.clone(),
    );
  }
}

/// Per-node animation state held by an [AnimationPlayer].
///
/// Pairs the node's static [bindPose] (its rest transform) with a
/// scratch [animatedPose] that the player resets each frame and that
/// active [AnimationClip]s additively blend into.
class AnimationTransforms {
  /// The node's rest-pose transform, captured when the node is first
  /// registered with an [AnimationPlayer].
  DecomposedTransform bindPose;

  /// Scratch transform mutated by clips during [AnimationPlayer.update].
  ///
  /// Reset to a copy of [bindPose] at the start of each frame.
  DecomposedTransform animatedPose = DecomposedTransform(
    translation: Vector3.zero(),
    rotation: Quaternion.identity(),
    scale: Vector3.all(1.0),
  );

  // Trades places with [animatedPose] every frame. A node keeps the pose it is
  // given, so the next one is blended in the other.
  DecomposedTransform _sparePose = DecomposedTransform(
    translation: Vector3.zero(),
    rotation: Quaternion.identity(),
    scale: Vector3.all(1.0),
  );

  /// Whether a transform-property channel binds this node. The player
  /// writes [animatedPose] back to the node only when set, so a node driven
  /// solely by a morph weights channel keeps its manual transform.
  bool drivesTransform = false;

  /// The rotation weight blended so far this frame, starting at the weight
  /// the clips leave to the bind pose. Null outside an [AnimationPlayer].
  double? rotationBlendWeight;

  /// The node's rest morph weights, captured when the first weights channel
  /// binds it; null while no weights channel targets the node.
  Float32List? bindMorphWeights;

  /// Scratch weights mutated by clips during [AnimationPlayer.update].
  ///
  /// Reset to a copy of [bindMorphWeights] at the start of each frame.
  Float32List? animatedMorphWeights;

  /// The path properties bound channels drive, by path.
  final Map<String, AnimatedPathState> paths = {};

  // The summed weight of the clips driving each transform and weights
  // property this frame, indexed by [AnimationProperty.index]. Path
  // properties keep theirs on [AnimatedPathState].
  final Float64List _clipWeights = Float64List(AnimationProperty.values.length);

  /// Creates an [AnimationTransforms] anchored at the supplied bind pose.
  AnimationTransforms({required this.bindPose});

  void _startPose() {
    final pose = _sparePose.._setFrom(bindPose);
    _sparePose = animatedPose;
    animatedPose = pose;
  }

  void _clearClipWeights() {
    _clipWeights.fillRange(0, _clipWeights.length, 0);
    for (final state in paths.values) {
      state._clipWeight = 0;
    }
  }

  void _addClipWeight(BindKey target, double weight) {
    final path = target.path;
    if (path != null) {
      final state = paths[path];
      if (state != null) state._clipWeight += weight;
      return;
    }
    _clipWeights[target.property.index] += weight;
  }

  /// Scales contributions to [target] when their total weight exceeds `1`.
  double _normalizerFor(BindKey target) {
    final path = target.path;
    final total = path == null
        ? _clipWeights[target.property.index]
        : paths[path]?._clipWeight ?? 0;
    return total > 1 ? 1 / total : 1;
  }
}

/// Animation state for one [AnimatedPath] held by an [AnimationPlayer],
/// mirroring the [AnimationTransforms] pose pair.
class AnimatedPathState {
  /// Captures [target]'s current value as the rest value.
  AnimatedPathState(this.target)
    : bind = Float32List(target.componentCount),
      animated = Float32List(target.componentCount),
      _written = Float32List(target.componentCount) {
    target.read(bind);
    _written.setAll(0, bind);
  }

  /// The property this state drives.
  final AnimatedPath target;

  /// The rest value, captured when the first channel binds the path. Sources
  /// that drive the same path share one list.
  Float32List bind;

  /// Scratch value mutated by clips during [AnimationPlayer.update].
  ///
  /// Reset to a copy of [bind] at the start of each frame.
  final Float32List animated;

  final Float32List _written;

  // Scratch a resolver blends this path into across sources.
  Float32List? _composed;

  // The summed weight of the clips driving this path this frame.
  double _clipWeight = 0;

  /// Writes [animated] to the property when it changed since the last write,
  /// so a held value doesn't dirty a material every frame.
  void flush() {
    var changed = false;
    for (var i = 0; i < animated.length; i++) {
      if (animated[i] != _written[i]) {
        changed = true;
        break;
      }
    }
    if (!changed) return;
    _written.setAll(0, animated);
    target.write(animated);
  }

  // Writes [value] to the property on behalf of every source driving it, and
  // records it as what this state last wrote.
  void _writeShared(Float32List value) {
    animated.setAll(0, value);
    flush();
  }

  // Records [value] as written by another source's state, so this one does
  // not skip a later write that looks unchanged to it.
  void _noteWritten(Float32List value) => _written.setAll(0, value);

  /// Writes the rest value back to the property.
  void restore() {
    animated.setAll(0, bind);
    flush();
  }

  /// Re-reads the property's current value as the rest value.
  void recapture() {
    target.read(bind);
    animated.setAll(0, bind);
    _written.setAll(0, bind);
  }
}
