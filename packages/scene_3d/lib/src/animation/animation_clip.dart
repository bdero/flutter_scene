part of '../animation.dart';

/// Resolves the node an animation channel named [nodeName] drives under
/// [bindRoot].
///
/// The bind root matches its own name first unless the engine named it.
/// Import roots are named `root`, and rigs often name a joint `root` too, so
/// for those the joint wins.
Node? resolveAnimationTarget(Node bindRoot, String nodeName) {
  final selfMatch = bindRoot.name == nodeName;
  if (selfMatch && !bindRoot.hasEngineAssignedName) return bindRoot;
  return bindRoot.getChildByName(nodeName) ?? (selfMatch ? bindRoot : null);
}

/// Selects which node channels an [AnimationClip] drives.
///
/// Names match the channel's `BindKey.nodeName`, the same name used to find
/// the target node in the bound subtree. [exclude] wins when a name appears
/// in both sets.
/// {@category Animation}
class AnimationMask {
  /// Creates a mask from optional node-name sets.
  ///
  /// A null [include] allows every name and a null [exclude] skips none. The
  /// sets are copied, so later edits to the caller's sets do not change the
  /// mask.
  AnimationMask({Set<String>? include, Set<String>? exclude})
    : include = include == null ? null : Set.unmodifiable(include),
      exclude = exclude == null ? null : Set.unmodifiable(exclude);

  /// A mask that allows only [root] and the nodes under it, such as the
  /// spine and everything above it for an upper-body clip.
  ///
  /// The names are read once, so nodes added under [root] later are not
  /// covered.
  AnimationMask.subtree(Node root)
    : include = Set.unmodifiable(_subtreeNames(root)),
      exclude = null;

  /// A mask that allows every node except [root] and the nodes under it.
  ///
  /// The names are read once, so nodes added under [root] later are not
  /// covered.
  AnimationMask.exceptSubtree(Node root)
    : include = null,
      exclude = Set.unmodifiable(_subtreeNames(root));

  static Set<String> _subtreeNames(Node root) {
    final names = <String>{};
    final pending = <Node>[root];
    while (pending.isNotEmpty) {
      final node = pending.removeLast();
      names.add(node.name);
      pending.addAll(node.children);
    }
    return names;
  }

  /// Node names the clip may animate, or null to allow every name.
  final Set<String>? include;

  /// Node names the clip skips even when [include] allows them.
  final Set<String>? exclude;

  /// Whether a channel targeting [nodeName] passes this mask.
  bool allows(String nodeName) =>
      (include == null || include!.contains(nodeName)) &&
      !(exclude?.contains(nodeName) ?? false);
}

class _ChannelBinding {
  AnimationChannel channel;
  Node node;

  _ChannelBinding(this.channel, this.node);
}

/// An instance of an [Animation] that has been bound to a specific [Node].
///
/// Create one with [Node.createAnimationClip]. Each clip carries its own
/// [playing], [playbackTime], [playbackTimeScale], [weight], and [loop]
/// state, so the same [Animation] can be played at different speeds and
/// blends across multiple subtrees.
///
/// An internal [AnimationPlayer] blends clips per node property, normalizing
/// weights when their sum exceeds `1`. Clips on different properties blend
/// independently.
/// {@category Animation}
class AnimationClip {
  Animation _animation;
  final Node _bindTarget;
  final List<_ChannelBinding> _bindings = [];

  double _playbackTime = 0;

  /// The current playback position in seconds, in `[0, Animation.endTime]`.
  ///
  /// Assigning is equivalent to calling [seek].
  double get playbackTime => _playbackTime;
  set playbackTime(double timeInSeconds) {
    seek(timeInSeconds);
  }

  /// Speed multiplier applied to delta times when [advance] is called.
  ///
  /// `1` is real-time; `2` plays the clip at double speed; negative
  /// values play in reverse.
  double playbackTimeScale = 1;

  double _weight = 1;

  /// Blend weight in `[0, 1]`, used by [AnimationPlayer] to mix this
  /// clip with other clips that drive the same node properties.
  ///
  /// Assignments are clamped to the valid range.
  double get weight => _weight;
  set weight(double value) {
    _weight = clampDouble(value, 0, 1);
  }

  bool _playing = false;

  /// Whether [advance] should integrate elapsed time into [playbackTime].
  ///
  /// Toggle indirectly with [play], [pause], or [stop].
  bool get playing => _playing;
  set playing(bool value) {
    if (_playing == value) return;
    _playing = value;
    if (value) {
      _bindTarget.internalRenderScene?.notifySceneMutated();
    }
  }

  /// Whether the clip should wrap around at the end of the animation
  /// (or the beginning, when playing in reverse) instead of pausing.
  bool loop = false;

  AnimationPlayer? _player;

  AnimationMask? _mask;

  /// The nodes this clip is allowed to animate, or null (the default) to
  /// drive every node its channels target.
  ///
  /// A channel whose `BindKey.nodeName` does not pass the mask stays unbound:
  /// it does not dilute other clips' weights and an [AnimationPlayer] does not
  /// record or reset that node's transform when the clip is created with the
  /// mask. Assigning a new mask rebinds the clip immediately; newly included
  /// targets are recorded by the player, while targets it previously bound
  /// settle at their bind pose when masked out.
  AnimationMask? get mask => _mask;
  set mask(AnimationMask? value) {
    if (identical(_mask, value)) return;
    _mask = value;
    _bindToTarget(_bindTarget);
    _player?._clipBindingsChanged(this);
    _bindTarget.internalRenderScene?.notifySceneMutated();
  }

  /// Binds [_animation] to the node subtree rooted at [bindTarget].
  ///
  /// Only channels whose [BindKey.nodeName] is found in the subtree and is
  /// allowed by [mask] are retained; missing or masked-out nodes are
  /// silently ignored.
  AnimationClip(this._animation, this._bindTarget, {AnimationMask? mask})
    : _mask = mask {
    _bindToTarget(_bindTarget);
  }

  /// Starts (or resumes) playback. Equivalent to setting [playing] to
  /// `true`.
  void play() {
    playing = true;
  }

  /// Pauses playback at the current [playbackTime].
  void pause() {
    playing = false;
  }

  /// Pauses playback and seeks back to the beginning.
  void stop() {
    playing = false;
    seek(0);
  }

  /// Seeks back to the beginning and starts playing.
  ///
  /// Useful for non-looping clips that were left paused at their end
  /// after a previous play, where the natural game-loop pattern of
  /// `clip.playing = someCondition` doesn't trigger a fresh play.
  /// Equivalent to `seek(0); play();`.
  void replay() {
    seek(0);
    playing = true;
  }

  /// Seeks to [time] (clamped to `[0, Animation.endTime]`) and starts
  /// playing.
  ///
  /// Equivalent to `seek(time); play();`.
  void gotoAndPlay(double time) {
    seek(time);
    playing = true;
  }

  /// Sets [playbackTime] to [time] (clamped to `[0, Animation.endTime]`).
  void seek(double time) {
    final next = clampDouble(time, 0, _animation.endTime);
    if (_playbackTime == next) return;
    _playbackTime = next;
    _bindTarget.internalRenderScene?.notifySceneMutated();
  }

  /// Advances [playbackTime] by [deltaTime] seconds (scaled by
  /// [playbackTimeScale]).
  ///
  /// No-op when the clip is not [playing] or `deltaTime <= 0`. Handles
  /// looping behavior: if [loop] is `false`, playback clamps and pauses
  /// at the boundaries; if `true`, it wraps around.
  void advance(double deltaTime) {
    if (!playing || deltaTime <= 0) {
      return;
    }
    deltaTime *= playbackTimeScale;
    _playbackTime += deltaTime;

    // Handle looping behavior.

    if (_animation.endTime == 0) {
      _playbackTime = 0;
      return;
    }
    if (!loop && (_playbackTime < 0 || _playbackTime > _animation.endTime)) {
      // If looping is disabled, clamp to the end (or beginning, if playing in
      // reverse) and pause.
      pause();
      _playbackTime = clampDouble(_playbackTime, 0, _animation.endTime);
    } else if ( /* loop && */ _playbackTime > _animation.endTime) {
      // If looping is enabled and we ran off the end, loop to the beginning.
      _playbackTime = _playbackTime.abs() % _animation.endTime;
    } else if ( /* loop && */ _playbackTime < 0) {
      // If looping is enabled and we ran off the beginning, loop to the end.
      _playbackTime =
          _animation.endTime - (_playbackTime.abs() % _animation.endTime);
    }
  }

  /// Re-resolves this clip's channel bindings against [newTarget] (matching
  /// nodes by name), keeping all playback state ([playbackTime], [weight],
  /// [playing], etc.). Pass [animation] to swap in a reloaded version of the
  /// same animation (e.g. edited curves from a hot-reloaded model); the
  /// playback head is clamped to the new end time.
  ///
  /// Used by model hot reload after a subtree is swapped in place; the channel
  /// targets resolve by name, so they re-attach to the new nodes.
  void rebind(Node newTarget, {Animation? animation}) {
    if (animation != null) {
      _animation = animation;
      _playbackTime = clampDouble(_playbackTime, 0, _animation.endTime);
    }
    _bindToTarget(newTarget);
    _player?._clipBindingsChanged(this);
  }

  void _bindToTarget(Node target) {
    _bindings.clear();
    var resolvedChannels = 0;
    for (final channel in _animation.channels) {
      final channelTarget = resolveAnimationTarget(
        target,
        channel.bindTarget.nodeName,
      );
      if (channelTarget == null) continue;
      resolvedChannels++;
      if (!(_mask?.allows(channel.bindTarget.nodeName) ?? true)) continue;
      _bindings.add(_ChannelBinding(channel, channelTarget));
    }
    assert(_checkAnyChannelBound(target, resolvedChannels));
  }

  // Debug-only. Fires when the bind resolves zero channels against a
  // non-empty animation, which almost always means the clip was bound to the
  // wrong node (the mesh instead of the scene root) or the node names do not
  // match the animation's targets. A partial bind (some channels hit, some
  // miss) is a supported retarget onto a subset of the rig, so it stays
  // silent rather than risk a false positive on a legitimate use. A mask
  // that excludes every resolved target is intentional and does not fire.
  bool _checkAnyChannelBound(Node target, int resolvedChannels) {
    if (resolvedChannels > 0 || _animation.channels.isEmpty) {
      return true;
    }
    final wanted = <String>{
      for (final channel in _animation.channels) channel.bindTarget.nodeName,
    };
    final sample = wanted.take(5).join(', ');
    final more = wanted.length > 5 ? ', and ${wanted.length - 5} more' : '';
    throw StateError(
      'AnimationClip bound 0 of ${_animation.channels.length} channels against '
      '"${target.name}", so the clip will play and nothing will move. None of '
      'the nodes this animation targets exist in that subtree; bind to the '
      'subtree root that holds the animated nodes (usually the imported scene '
      'root, not the mesh node), and check the names match. Nodes wanted: '
      '$sample$more.',
    );
  }

  /// Evaluates each bound channel at [playbackTime] and accumulates the
  /// result into [transformDecomps].
  ///
  /// [AnimationPlayer.update] prepares per-target weight totals before calling
  /// this method. Each channel uses its target's normalization factor, then
  /// applies [weightMultiplier] as an additional scale.
  void applyToBindings(
    Map<Node, AnimationTransforms> transformDecomps,
    double weightMultiplier,
  ) {
    for (var binding in _bindings) {
      final transforms = transformDecomps[binding.node];
      if (transforms == null) {
        continue;
      }
      final target = binding.channel.bindTarget;
      binding.channel.resolver.apply(
        transforms,
        _playbackTime,
        _weight * transforms._normalizerFor(target) * weightMultiplier,
      );
    }
  }

  // Adds this clip's weight to every target it drives, for the player's
  // per-target normalization.
  void _addClipWeightsTo(Map<Node, AnimationTransforms> transformDecomps) {
    for (final binding in _bindings) {
      transformDecomps[binding.node]?._addClipWeight(
        binding.channel.bindTarget,
        _weight,
      );
    }
  }
}
