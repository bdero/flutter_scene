part of '../animation.dart';

/// Drives playback and blending for the [AnimationClip]s on a single
/// node subtree.
///
/// Each animated [Node] lazily owns one `AnimationPlayer`; applications
/// usually interact with it indirectly through [Node.createAnimationClip]
/// and [AnimationClip].
///
/// [update] is called automatically by the scene's per-frame pre-pass.
/// It advances every clip by the frame delta, blends their results into
/// the bind pose, and writes the resulting transforms back to the bound
/// nodes.
/// {@category Animation}
class AnimationPlayer {
  final Map<Node, AnimationTransforms> _targetTransforms = {};
  final Map<Node, Map<String, _PropertyBlendState>> _propertyStates = {};
  final Map<String, AnimationClip> _clips = {};

  // The resolver blending this player with the scene's other sources, or
  // null while the player writes its own result.
  SceneAnimationResolver? _resolver;

  // The source that registered this player with [_resolver].
  AnimationSource? _source;

  // Bumped whenever the set of nodes and properties this player drives may
  // have changed, so the resolver knows to look again.
  int _bindingsVersion = 0;

  // Whether a node or property this player drives is also driven by another
  // source. Kept by the resolver.
  bool _sharesTargets = false;

  // The resolver frame this player last evaluated in.
  int _evaluatedFrame = -1;

  /// Whether a [SceneAnimationResolver] ticks this player. A resolved player
  /// is advanced and written by its scene, ahead of the frame's walk, and
  /// must not be updated by its owner as well.
  @internal
  bool get isResolved => _resolver != null;

  /// The resolver ticking this player, or null.
  @internal
  SceneAnimationResolver? get resolver => _resolver;

  /// Whether any clip on this player is currently playing.
  bool get hasPlayingClips {
    for (final clip in _clips.values) {
      if (clip.playing) return true;
    }
    return false;
  }

  /// Resolves component-property handles for this player's property tracks.
  /// The engine handles `visible` itself; the scene realizer installs a
  /// binder that reaches component properties through the component
  /// registry. Set before creating clips (or call [rebind] after changing
  /// it).
  AnimationPropertyBinder? propertyBinder;

  /// Maps authored track node names to the bound hierarchy's names (a bone
  /// map for retargeting). Applied to clips created or rebound afterward.
  String Function(String name)? nameMap;

  _PropertyBlendState _stateFor(
    Node node,
    String property,
    TrackValueKind kind,
    AnimationPropertyHandle handle,
  ) {
    final states = _propertyStates.putIfAbsent(node, () => {});
    return states.putIfAbsent(
      property,
      () => _PropertyBlendState(handle, kind),
    );
  }

  /// Instantiates [animation] as an [AnimationClip] bound to [bindTarget]
  /// and registers it with this player.
  ///
  /// The clip starts paused at time `0`; call [AnimationClip.play] to
  /// begin playback. Subsequent calls with the same [Animation.name]
  /// replace the previously registered clip. [mask], when given, limits
  /// which channel node names the clip drives (see [AnimationClip.mask]).
  AnimationClip createAnimationClip(
    Animation animation,
    Node bindTarget, {
    AnimationMask? mask,
  }) {
    final clip = AnimationClip(
      animation,
      bindTarget,
      mask: mask,
      nameMap: nameMap,
    );
    clip._player = this;
    final previous = _clips[animation.name];
    if (previous != null) previous._player = null;
    _clips[animation.name] = clip;
    _registerClipBindings(clip);
    return clip;
  }

  // Records the transforms, morph weights, and path state the clip's active
  // bindings mutate. Nodes already registered by another clip keep their
  // recorded bind pose.
  void _registerClipBindings(AnimationClip clip) {
    for (final binding in clip._bindings) {
      final transforms = _targetTransforms.putIfAbsent(
        binding.node,
        () => AnimationTransforms(bindPose: _bindPoseOf(binding.node)),
      );
      _recordChannelKind(transforms, binding);
    }
    clip._bindProperties(clip._boundRoot, propertyBinder, _stateFor);
    _bindingsVersion++;
  }

  // Records any targets newly included by an edited mask. Targets previously
  // bound by the clip remain with the player and settle at their bind pose.
  void _clipBindingsChanged(AnimationClip clip) {
    if (!_clips.values.any((registered) => identical(registered, clip))) {
      return;
    }
    _registerClipBindings(clip);
  }

  // Marks what the bound channel drives. A weights channel captures the
  // node's rest weights once (same corruption rule as the bind pose); a
  // node whose mesh has no morph targets keeps null weight state and the
  // channel no-ops.
  static void _recordChannelKind(
    AnimationTransforms transforms,
    _ChannelBinding binding,
  ) {
    final bindTarget = binding.channel.bindTarget;
    final path = bindTarget.path;
    if (bindTarget.property == AnimationProperty.path && path != null) {
      if (transforms.paths.containsKey(path)) return;
      final target = resolveAnimatedPath(binding.node, path);
      if (target == null) {
        debugPrint(
          'Animation channel path "$path" has nothing to drive on node '
          '"${binding.node.name}"; skipped',
        );
        return;
      }
      transforms.paths[path] = AnimatedPathState(target);
      return;
    }
    if (bindTarget.property != AnimationProperty.weights) {
      transforms.drivesTransform = true;
      return;
    }
    if (transforms.bindMorphWeights != null) return;
    final live = binding.node.internalMorphWeights;
    if (live == null) return;
    transforms.bindMorphWeights = Float32List.fromList(live);
    transforms.animatedMorphWeights = Float32List.fromList(live);
  }

  /// Unregisters [clip] so it no longer contributes to the blend.
  ///
  /// Bind poses recorded for its nodes are kept (other clips may share
  /// them). No-op when [clip] is not registered.
  void removeClip(AnimationClip clip) {
    _clips.removeWhere((_, registered) {
      if (!identical(registered, clip)) return false;
      registered._player = null;
      return true;
    });
    _bindingsVersion++;
  }

  /// Returns the registered clip whose [Animation.name] equals [name],
  /// or `null` if none is registered.
  AnimationClip? getClipByName(String name) {
    return _clips[name];
  }

  /// Re-binds every registered clip to the swapped-in subtree rooted at
  /// [newRoot] and rebuilds the bind-pose table from the new nodes' current
  /// transforms. Each clip keeps its playback state; its animation is refreshed
  /// from [animations] by name when a match exists (so reloaded curves take
  /// effect) and left as-is otherwise.
  ///
  /// Used by model hot reload ([Node.reloadFromTemplate]) after a subtree is
  /// replaced in place.
  void rebind(Node newRoot, {List<Animation> animations = const []}) {
    final byName = <String, Animation>{for (final a in animations) a.name: a};
    _targetTransforms.clear();
    _propertyStates.clear();
    _bindingsVersion++;
    for (final clip in _clips.values) {
      clip._player = this;
      clip.nameMap = nameMap;
      clip.rebind(newRoot, animation: byName[clip._animation.name]);
    }
  }

  /// Prefers the node's authored decomposition over decomposing the
  /// matrix, which would move a mirrored axis's negative scale onto X and
  /// make blends on mirrored bones fade through zero scale.
  static DecomposedTransform _bindPoseOf(Node node) {
    return node.localTransformTrs?.clone() ??
        DecomposedTransform.fromMatrix(node.localTransform);
  }

  /// Restores every bound target to its captured rest state: bind poses on
  /// transforms, rest morph weights, and rest property values. Used to end
  /// an editor preview without touching the document (discrete properties,
  /// whose rests are not captured, are the caller's to re-apply).
  void restoreRestPose() {
    for (final entry in _targetTransforms.entries) {
      final node = entry.key;
      final transforms = entry.value;
      if (transforms.drivesTransform) {
        node.setLocalTransformTrs(transforms.bindPose.clone());
      }
      final bindWeights = transforms.bindMorphWeights;
      if (bindWeights != null && node.internalMorphWeights != null) {
        node.setMorphWeights(bindWeights);
      }
      for (final state in transforms.paths.values) {
        state.restore();
      }
    }
    for (final states in _propertyStates.values) {
      for (final state in states.values) {
        state.writeRest();
      }
    }
  }

  /// Re-snapshots every bound target's current state as its rest state:
  /// transforms, morph weights, path values, and property values.
  ///
  /// For a host that edits the rest pose while clips are bound (an editor
  /// changing a node's transform mid-preview): restore the rest pose, apply
  /// the edit, then recapture, so the next [update] blends from the edited
  /// rest instead of snapping back to the old one.
  void recaptureRestPose() {
    for (final entry in _targetTransforms.entries) {
      final node = entry.key;
      final transforms = entry.value;
      // In place, since sources driving the same node share one rest.
      transforms.bindPose._setFrom(_bindPoseOf(node));
      final live = node.internalMorphWeights;
      final bindWeights = transforms.bindMorphWeights;
      if (bindWeights != null && live != null) {
        if (bindWeights.length == live.length) {
          bindWeights.setAll(0, live);
          transforms.animatedMorphWeights!.setAll(0, live);
        } else {
          transforms.bindMorphWeights = Float32List.fromList(live);
          transforms.animatedMorphWeights = Float32List.fromList(live);
        }
      }
      for (final state in transforms.paths.values) {
        state.recapture();
      }
    }
    for (final states in _propertyStates.values) {
      for (final state in states.values) {
        state.recaptureRest();
      }
    }
  }

  /// Unregisters every clip and forgets every bound target, leaving nodes
  /// as they are. Call [restoreRestPose] first to put them back at rest.
  void clear() {
    _clips.clear();
    _targetTransforms.clear();
    _propertyStates.clear();
    _bindingsVersion++;
  }

  /// Advances all registered clips by [deltaSeconds] and applies their
  /// blended result to the bound nodes.
  ///
  /// Resets each animated node to its bind pose, advances every clip by
  /// the delta, blends the clips into the pose, and then writes the
  /// resulting `(translation, rotation, scale)` decomposition back to
  /// [Node.localTransform].
  ///
  /// Weights are normalized independently for each node property, including
  /// each distinct path. If its total weight exceeds `1`, contributions are
  /// scaled by `1 / total`. Otherwise, the remaining weight belongs to the
  /// bind pose. Unrelated channels do not affect the blend.
  ///
  /// Property tracks follow the same floor. A numeric property is its rest
  /// value plus each clip's weighted offset from it, so at a total weight of
  /// zero it sits at rest, and a rotation blends from its rest the same way.
  /// A stepped property has nothing to blend and takes the value of the
  /// heaviest clip driving it.
  ///
  /// Zero weight is not the same as a muted track. A clip at zero weight
  /// still owns the properties it is bound to and holds them at rest. A
  /// muted track is left out when its clip is built, so its property is not
  /// driven at all and keeps whatever value it has.
  void update(double deltaSeconds) {
    evaluate(deltaSeconds);
    _writeBack();
  }

  /// Advances the clips by [deltaSeconds] and blends them, leaving the
  /// result in this player's own state without writing it to any node.
  /// [update] is this followed by the write; a [SceneAnimationResolver]
  /// calls this alone and does the writing, so it can blend several
  /// players that drive the same node.
  @internal
  void evaluate(double deltaSeconds) {
    // Reset the animated pose state.
    for (final transforms in _targetTransforms.values) {
      transforms._startPose();
      final bindWeights = transforms.bindMorphWeights;
      if (bindWeights != null) {
        transforms.animatedMorphWeights!.setAll(0, bindWeights);
      }
      for (final state in transforms.paths.values) {
        state.animated.setAll(0, state.bind);
      }
      transforms._clearClipWeights();
    }
    for (final states in _propertyStates.values) {
      for (final state in states.values) {
        state.reset();
      }
    }

    // Sum the weights of the clips driving each target.
    for (final clip in _clips.values) {
      clip._addClipWeightsTo(_targetTransforms);
      clip._addPropertyWeights();
    }

    // Seed each node's rotation blend with the weight its clips leave to the
    // bind pose, so clips that fully cover a rotation don't blend toward it.
    for (final transforms in _targetTransforms.values) {
      final rotationWeight =
          transforms._clipWeights[AnimationProperty.rotation.index];
      transforms.rotationBlendWeight = 1 - min(1.0, rotationWeight);
    }

    // Update and apply all clips to the animation pose state.
    for (final clip in _clips.values) {
      clip.advance(deltaSeconds);
      clip.applyToBindings(_targetTransforms, 1);
      clip.applyToPropertyStates(1);
    }
  }

  // Applies the animated pose to the bound joints, keeping the
  // decomposition so a later rebind anchors to consistent scale signs.
  // Nodes bound only by weights channels keep their manual transform.
  void _writeBack() {
    for (final entry in _targetTransforms.entries) {
      _writeNode(entry.key, entry.value);
    }
    for (final states in _propertyStates.values) {
      for (final state in states.values) {
        state.writeBack();
      }
    }
  }

  void _writeNode(Node node, AnimationTransforms transforms) {
    if (transforms.drivesTransform) {
      node.setLocalTransformTrs(transforms.animatedPose);
    }
    final animatedWeights = transforms.animatedMorphWeights;
    if (animatedWeights != null && node.internalMorphWeights != null) {
      node.setMorphWeights(animatedWeights);
    }
    for (final state in transforms.paths.values) {
      state.flush();
    }
  }
}
