part of '../animation.dart';

/// Resolves the node an animation channel named [nodeName] drives under
/// [bindRoot].
///
/// An empty name is the bind root itself. Otherwise the bind root matches
/// its own name first unless the engine named it. Import roots are named
/// `root`, and rigs often name a joint `root` too, so for those the joint
/// wins.
Node? resolveAnimationTarget(Node bindRoot, String nodeName) {
  if (nodeName.isEmpty) return bindRoot;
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

class _PropertyTrackBinding {
  final PropertyTrack track;
  final _PropertyBlendState state;

  _PropertyTrackBinding(this.track, this.state);
}

/// How an [AnimationClip] behaves at its boundaries.
/// {@category Animation}
enum AnimationLoopBehavior {
  /// Play once and pause at the boundary.
  once,

  /// Wrap around at the boundary.
  loop,

  /// Alternate forward and backward.
  pingPong,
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
  // The root the clip is bound to now, which a rebind moves.
  late Node _boundRoot;
  final List<_ChannelBinding> _bindings = [];
  final List<_PropertyTrackBinding> _propertyBindings = [];
  final List<void Function(AnimationEventMarker)> _eventListeners = [];
  bool _pingPongReverse = false;

  // Whether the head was placed where it is (by a seek, or by the clip being
  // new) instead of moving there, so a marker under it has yet to fire.
  bool _headPlaced = true;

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

  /// How playback behaves at the clip's boundaries.
  AnimationLoopBehavior loopBehavior = AnimationLoopBehavior.once;

  /// Whether the clip wraps around at its boundaries instead of pausing.
  ///
  /// Shorthand over [loopBehavior]; setting `true` selects
  /// [AnimationLoopBehavior.loop], `false` selects
  /// [AnimationLoopBehavior.once].
  bool get loop => loopBehavior != AnimationLoopBehavior.once;
  set loop(bool value) {
    loopBehavior = value
        ? AnimationLoopBehavior.loop
        : AnimationLoopBehavior.once;
  }

  /// The most extra passes over the timeline one [advance] fires events for.
  /// A step longer than that many clip lengths skips the passes between.
  static const int maxEventPassesPerAdvance = 8;

  /// Registers [listener] for this clip's timeline events.
  ///
  /// A marker fires once each time the playback head crosses it during
  /// [advance], in either direction, and [listener] runs at once, before
  /// the pose of that update is written.
  ///
  ///  * The head covers the span it moves over, open at the start and closed
  ///    at the end. A marker the head stops on fires then, and not again
  ///    when the head moves off it.
  ///  * A marker under the head when playback starts fires on the first
  ///    advance. So a marker at the start of the clip fires on [play] from
  ///    the start and again each time a loop comes round.
  ///  * [seek] crosses nothing and fires nothing. A marker the seek lands on
  ///    fires on the next advance, the head having started on it.
  ///  * A step that wraps a loop fires the markers to the end, then those
  ///    from the start. A step longer than the clip fires each marker once
  ///    for every pass, up to [maxEventPassesPerAdvance].
  ///  * A ping-pong fires a marker again on the way back, and a marker on
  ///    the turning point once.
  ///  * Markers fire in the order the head meets them, and clips in the
  ///    order their player holds them.
  ///  * Only a playing clip advances, so a paused clip fires nothing, and
  ///    neither does posing a clip with [seek] the way an editor scrubs.
  ///  * [weight] does not gate events. A clip that is fading out, or held
  ///    at zero weight, still fires while it plays. A listener that cares
  ///    reads [weight].
  ///  * A rebind keeps the listeners.
  void addEventListener(void Function(AnimationEventMarker) listener) {
    _eventListeners.add(listener);
  }

  /// Unregisters [listener].
  void removeEventListener(void Function(AnimationEventMarker) listener) {
    _eventListeners.remove(listener);
  }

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

  /// Maps a track's authored node name to the name to resolve in the bound
  /// hierarchy (a bone map for retargeting differently named rigs). Applied
  /// on (re)bind; identity when null.
  String Function(String name)? nameMap;

  /// Binds [_animation] to the node subtree rooted at [bindTarget].
  ///
  /// Only channels whose [BindKey.nodeName] is found in the subtree and is
  /// allowed by [mask] are retained; missing or masked-out nodes are
  /// silently ignored.
  AnimationClip(
    this._animation,
    this._bindTarget, {
    AnimationMask? mask,
    this.nameMap,
  }) : _mask = mask {
    _bindToTarget(_bindTarget);
  }

  String _mapped(String name) => nameMap?.call(name) ?? name;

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
    _headPlaced = true;
    if (_playbackTime == next) return;
    _playbackTime = next;
    _bindTarget.internalRenderScene?.notifySceneMutated();
  }

  /// Advances [playbackTime] by [deltaTime] seconds (scaled by
  /// [playbackTimeScale]).
  ///
  /// No-op when the clip is not [playing] or `deltaTime <= 0`. Boundary
  /// behavior follows [loopBehavior]: once clamps and pauses, loop wraps,
  /// pingPong reflects. Event markers crossed by the playback head fire on
  /// listeners registered with [addEventListener].
  void advance(double deltaTime) {
    if (!playing || deltaTime <= 0) {
      return;
    }
    final end = _animation.endTime;
    if (end == 0) {
      _playbackTime = 0;
      return;
    }
    final direction = _pingPongReverse ? -1.0 : 1.0;
    final previous = _playbackTime;
    var next = previous + deltaTime * playbackTimeScale * direction;
    // A marker under a head that was placed fires with the first span.
    final placed = _headPlaced;
    _headPlaced = false;

    switch (loopBehavior) {
      case AnimationLoopBehavior.once:
        if (next < 0 || next > end) {
          pause();
          next = clampDouble(next, 0, end);
        }
        _fireEvents(previous, next, inclusiveStart: placed);
      case AnimationLoopBehavior.loop:
        if (next > end) {
          _fireEvents(previous, end, inclusiveStart: placed);
          _fireWholePasses((next - end) / end, forward: true);
          next = next % end;
          _fireEvents(0, next, inclusiveStart: true);
        } else if (next < 0) {
          _fireEvents(previous, 0, inclusiveStart: placed);
          _fireWholePasses(-next / end, forward: false);
          next = end - ((-next) % end);
          _fireEvents(end, next, inclusiveStart: true);
        } else {
          _fireEvents(previous, next, inclusiveStart: placed);
        }
      case AnimationLoopBehavior.pingPong:
        if (next > end) {
          _fireEvents(previous, end, inclusiveStart: placed);
          next = clampDouble(2 * end - next, 0, end);
          _pingPongReverse = !_pingPongReverse;
          // A marker on the turning point fired on the way in.
          _fireEvents(end, next);
        } else if (next < 0) {
          _fireEvents(previous, 0, inclusiveStart: placed);
          next = clampDouble(-next, 0, end);
          _pingPongReverse = !_pingPongReverse;
          _fireEvents(0, next);
        } else {
          _fireEvents(previous, next, inclusiveStart: placed);
        }
    }
    _playbackTime = next;
  }

  // Fires every marker once for each whole pass in [passes] (the clip
  // lengths a wrapping step ran past the boundary), capped so a stalled
  // frame cannot flood listeners.
  void _fireWholePasses(double passes, {required bool forward}) {
    if (_eventListeners.isEmpty || _animation.events.isEmpty) return;
    final end = _animation.endTime;
    final whole = min(passes.floor(), maxEventPassesPerAdvance);
    for (var i = 0; i < whole; i++) {
      if (forward) {
        _fireEvents(0, end, inclusiveStart: true);
      } else {
        _fireEvents(end, 0, inclusiveStart: true);
      }
    }
  }

  // Fires markers the head crossed moving from [from] to [to] (either
  // direction; equal endpoints fire nothing unless [inclusiveStart] marks a
  // wrap landing exactly on a marker).
  void _fireEvents(double from, double to, {bool inclusiveStart = false}) {
    if (_eventListeners.isEmpty || _animation.events.isEmpty) return;
    if (from == to && !inclusiveStart) return;
    final forward = to >= from;
    // Markers are sorted by time, and fire in the order the head meets them.
    final events = forward ? _animation.events : _animation.events.reversed;
    for (final event in events) {
      final crossed = forward
          ? (event.t > from || (inclusiveStart && event.t == from)) &&
                event.t <= to
          : (event.t < from || (inclusiveStart && event.t == from)) &&
                event.t >= to;
      if (!crossed) continue;
      for (final listener in List.of(_eventListeners)) {
        listener(event);
      }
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

  /// Track targets (names or paths, with the property appended) that failed
  /// to resolve at the last bind. Empty when everything bound. Surfaced by
  /// the editor and the player component as binding diagnostics.
  final List<String> unresolvedTracks = [];

  void _bindToTarget(Node target) {
    _bindings.clear();
    unresolvedTracks.clear();
    _boundRoot = target;
    var resolvedChannels = 0;
    for (final channel in _animation.channels) {
      final channelTarget = resolveAnimationTarget(
        target,
        _mapped(channel.bindTarget.nodeName),
      );
      if (channelTarget == null) {
        final bind = channel.bindTarget;
        unresolvedTracks.add(
          '${bind.nodeName} (${bind.path ?? bind.property.name})',
        );
        continue;
      }
      resolvedChannels++;
      if (!(_mask?.allows(channel.bindTarget.nodeName) ?? true)) continue;
      _bindings.add(_ChannelBinding(channel, channelTarget));
    }
    assert(_checkAnyChannelBound(target, resolvedChannels));
  }

  // Resolves a track's name path against the bind root (through the bone
  // map when one is set). An empty path is the root itself; a single
  // segment resolves like a channel (see [resolveAnimationTarget]); a
  // multi-segment path walks name by name.
  Node? _resolveTrackTarget(Node root, String path) {
    if (path.isEmpty) return root;
    final segments = [for (final s in path.split('/')) _mapped(s)];
    if (segments.length == 1) {
      return resolveAnimationTarget(root, segments.single);
    }
    if (segments.first == root.name) {
      return root.getChildByNamePath(segments.skip(1));
    }
    return root.getChildByNamePath(segments);
  }

  // Resolves the animation's property tracks against [target], asking
  // [binder] (after the engine's built-ins) for a handle per property and
  // [stateFor] for the player-owned blend state each binding contributes to.
  void _bindProperties(
    Node target,
    AnimationPropertyBinder? binder,
    _PropertyBlendState Function(
      Node,
      String,
      TrackValueKind,
      AnimationPropertyHandle,
    )
    stateFor,
  ) {
    _propertyBindings.clear();
    for (final track in _animation.propertyTracks) {
      final node = _resolveTrackTarget(target, track.targetPath);
      if (node == null) {
        unresolvedTracks.add('${track.targetPath} (${track.property})');
        continue;
      }
      if (!(_mask?.allows(node.name) ?? true)) continue;
      final handle =
          _builtinPropertyHandle(node, track.property, track.kind) ??
          binder?.call(node, track.property, track.kind);
      if (handle == null) {
        unresolvedTracks.add(
          '${track.targetPath.isEmpty ? node.name : track.targetPath} '
          '(${track.property}: not animatable here)',
        );
        continue;
      }
      _propertyBindings.add(
        _PropertyTrackBinding(
          track,
          stateFor(node, track.property, track.kind, handle),
        ),
      );
    }
  }

  /// Accumulates this clip's property-track contributions into the player's
  /// blend states. Called once per frame by [AnimationPlayer.update] after
  /// [advance].
  void applyToPropertyStates(double weightMultiplier) {
    for (final binding in _propertyBindings) {
      final state = binding.state;
      final total = state.totalWeight;
      binding.state.contribute(
        binding.track.evaluator,
        _playbackTime,
        _weight * weightMultiplier * (total > 1 ? 1 / total : 1),
      );
    }
  }

  // Adds this clip's weight to every property it drives, for the player's
  // per-property normalization.
  void _addPropertyWeights() {
    for (final binding in _propertyBindings) {
      binding.state.totalWeight += _weight;
    }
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
