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

/// Selects which node channels an [AnimationClip] drives, and how strongly.
///
/// Names match the channel's `BindKey.nodeName`, the same name used to find
/// the target node in the bound subtree. [exclude] wins when a name appears
/// in both sets.
/// {@category Animation}
class AnimationMask {
  /// Creates a mask from optional node-name sets.
  ///
  /// A null [include] allows every name and a null [exclude] skips none.
  /// [weights] scales the clip's weight on the nodes it names, from 0 to 1,
  /// for a soft edge between the parts of a body two clips drive. The
  /// collections are copied, so later edits to the caller's do not change
  /// the mask.
  AnimationMask({
    Set<String>? include,
    Set<String>? exclude,
    Map<String, double>? weights,
  }) : include = include == null ? null : Set.unmodifiable(include),
       exclude = exclude == null ? null : Set.unmodifiable(exclude),
       weights = weights == null ? null : Map.unmodifiable(weights);

  /// A mask that allows only [root] and the nodes under it, such as the
  /// spine and everything above it for an upper-body clip.
  ///
  /// With a [feather] the weight rises over that many generations of nodes
  /// before it is full, so a chain of spine bones bends into the clip and
  /// not all of it at the first. The names are read once, so nodes added
  /// under [root] later are not covered.
  factory AnimationMask.subtree(Node root, {int feather = 0}) {
    final depths = _subtreeDepths(root);
    return AnimationMask(
      include: depths.keys.toSet(),
      weights: _feathered(depths, feather, rising: true),
    );
  }

  /// A mask that allows every node except [root] and the nodes under it.
  ///
  /// The complement of [AnimationMask.subtree] with the same [feather]. The
  /// names are read once, so nodes added under [root] later are not covered.
  factory AnimationMask.exceptSubtree(Node root, {int feather = 0}) {
    final depths = _subtreeDepths(root);
    return AnimationMask(
      exclude: {
        for (final entry in depths.entries)
          if (entry.value >= feather) entry.key,
      },
      weights: _feathered(depths, feather, rising: false),
    );
  }

  // Every name at or under [root], with how far down it first appears.
  static Map<String, int> _subtreeDepths(Node root) {
    final depths = <String, int>{};
    var generation = [root];
    for (var depth = 0; generation.isNotEmpty; depth++) {
      for (final node in generation) {
        depths.putIfAbsent(node.name, () => depth);
      }
      generation = [for (final node in generation) ...node.children];
    }
    return depths;
  }

  static Map<String, double>? _feathered(
    Map<String, int> depths,
    int feather, {
    required bool rising,
  }) {
    if (feather <= 0) return null;
    return {
      for (final MapEntry(key: name, value: depth) in depths.entries)
        if (depth < feather)
          name: (rising ? depth + 1 : feather - depth) / (feather + 1),
    };
  }

  /// Node names the clip may animate, or null to allow every name.
  final Set<String>? include;

  /// Node names the clip skips even when [include] allows them.
  final Set<String>? exclude;

  /// The share of the clip's weight each named node gets. A node it does
  /// not name gets all of it.
  final Map<String, double>? weights;

  /// Whether a channel targeting [nodeName] passes this mask.
  bool allows(String nodeName) => weightOf(nodeName) > 0;

  /// A mask that allows what both this one and [other] do, by the product
  /// of their weights.
  AnimationMask operator &(AnimationMask other) => _BothMasks(this, other);

  /// The share of the clip's weight a channel targeting [nodeName] gets,
  /// zero for one the mask does not allow.
  double weightOf(String nodeName) {
    if (!(include?.contains(nodeName) ?? true)) return 0;
    if (exclude?.contains(nodeName) ?? false) return 0;
    return clampDouble(weights?[nodeName] ?? 1, 0, 1);
  }
}

/// Makes an [AnimationClip] additive (see [AnimationClip.additive]), and
/// says what its motion is measured from.
/// {@category Animation}
class AnimationAdditive {
  /// Measures from a frame, the first one of the clip's own animation
  /// unless [animation] or [time] says otherwise.
  ///
  /// A property [animation] does not key is measured from the clip's own
  /// value at [time].
  const AnimationAdditive({this.animation, this.time = 0}) : fromRest = false;

  /// Measures from the rest pose of the nodes the clip drives.
  const AnimationAdditive.fromRest()
    : animation = null,
      time = 0,
      fromRest = true;

  /// The animation the reference frame is in, or null for the clip's own.
  final Animation? animation;

  /// When the reference frame is, in seconds.
  final double time;

  /// Whether the rest pose is the reference.
  final bool fromRest;
}

// One curve of a clip, and the property it blends into.
class _Binding {
  _Binding(this.node, this.sampler, this.mask, {this.bind, this.track});

  final Node node;

  // Null for a stepped track, which has no value to sample.
  final PoseSampler? sampler;

  // The share of the clip's weight its mask leaves this node.
  final double mask;

  // What the curve was authored against, a channel or a property track.
  final BindKey? bind;
  final PropertyTrack? track;

  // Set by the player. Null while the node has nothing to drive.
  PoseChannel? channel;

  // What an additive clip is measured from, or null for the rest value.
  Float64List? reference;

  bool _matches(_Binding other) {
    final bind = this.bind;
    final track = this.track;
    return bind != null
        ? other.bind?.compareTo(bind) == 0
        : track!.targetPath == other.track?.targetPath &&
              track.property == other.track?.property;
  }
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
  final List<_Binding> _bindings = [];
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
  /// Assignments are clamped to the valid range, and end a fade.
  double get weight => _weight;
  set weight(double value) {
    _fade = null;
    _weight = clampDouble(value, 0, 1);
  }

  _Fade? _fade;

  /// Whether [weight] is on its way to another value.
  bool get fading => _fade != null;

  /// Takes [weight] to [target] over [duration] seconds of its player's
  /// time. A clip that fades out to zero pauses there.
  void fadeTo(double target, {double duration = 0.25}) {
    target = clampDouble(target, 0, 1);
    if (duration <= 0) {
      weight = target;
      if (target == 0) pause();
      return;
    }
    _fade = _Fade(_weight, target, duration);
    _bindTarget.internalRenderScene?.notifySceneMutated();
  }

  /// Starts [next] and hands the blend over to it in [duration] seconds.
  ///
  /// Every other clip on [next]'s layer that still has weight fades out
  /// over the same time, so a cross-fade that starts before the last one
  /// has ended never leans toward the rest pose. Additive clips are left
  /// alone. [next] plays from its start unless it is already playing, and
  /// with [sync] it starts at the phase this clip is in, which keeps the
  /// feet of a walk and a run in step.
  void crossFadeTo(
    AnimationClip next, {
    double duration = 0.25,
    bool sync = false,
  }) {
    assert(
      identical(next._player, _player),
      'Clips cross-fade within one player, so create both on the same node',
    );
    next._player?._crossFadeTo(next, duration);
    final length = _animation.endTime;
    if (sync && length > 0) {
      next.seek(_playbackTime / length * next._animation.endTime);
    }
  }

  // To where playback starts, the end for a clip playing backward.
  void _rewind() => seek(playbackTimeScale < 0 ? _animation.endTime : 0);

  void _stepFade(double deltaSeconds) {
    final fade = _fade;
    if (fade == null) return;
    fade.elapsed += deltaSeconds;
    if (fade.elapsed < fade.duration) {
      _weight =
          fade.from + (fade.to - fade.from) * (fade.elapsed / fade.duration);
      return;
    }
    weight = fade.to;
    if (fade.to == 0) pause();
  }

  /// The layer this clip blends on within its player.
  ///
  /// Clips on one layer share a property by weight. A higher layer takes
  /// the property over from the layers below by as much weight as it has,
  /// so an upper-body clip on layer 1, under an [AnimationMask], replaces
  /// those parts of the walk on layer 0.
  int layer = 0;

  AnimationAdditive? _additive;

  /// Plays this clip on top of the pose the others blend to, or null, the
  /// default, to blend with them.
  ///
  /// An additive clip contributes how far it has moved from a reference
  /// pose. It takes no weight from the other clips, and [weight] scales how
  /// much of the motion is added. Good for a breath, a lean or a recoil
  /// that works over any other clip. A stepped property cannot be added to
  /// and is skipped.
  AnimationAdditive? get additive => _additive;
  set additive(AnimationAdditive? value) {
    _additive = value;
    _resolveReferences();
  }

  void _resolveReferences() {
    final additive = _additive;
    if (additive == null) return;
    final animation = additive.animation;
    final others = animation == null
        ? _bindings
        : [
            for (final channel in animation.channels)
              _Binding(
                _boundRoot,
                channel.resolver,
                1,
                bind: channel.bindTarget,
              ),
            for (final track in animation.propertyTracks)
              _Binding(_boundRoot, track.evaluator._sampler, 1, track: track),
          ];
    for (final binding in _bindings) {
      binding.reference = null;
      final channel = binding.channel;
      if (additive.fromRest || channel == null) continue;
      var from = binding;
      for (final other in others) {
        if (binding._matches(other)) {
          from = other;
          break;
        }
      }
      final reference = Float64List.fromList(channel.rest);
      from.sampler?.sample(additive.time, channel.rest, reference);
      binding.reference = reference;
    }
  }

  // Whether this clip's layer comes before [other]'s.
  bool _isBelow(AnimationClip other) {
    final mine = _player!._mixLayer;
    final theirs = other._player!._mixLayer;
    return mine < theirs || (mine == theirs && layer < other.layer);
  }

  // Hands what this clip asks for to the channels it drives.
  void _contribute() {
    final clipWeight = _weight * _player!._mixWeight;
    final additive = _additive != null;
    for (final binding in _bindings) {
      final channel = binding.channel;
      if (channel == null) continue;
      final weight = clipWeight * binding.mask;
      final sampler = binding.sampler;
      if (sampler == null) {
        if (additive) continue;
        final steps = binding.track!.evaluator as DiscreteEvaluator;
        channel._addStep(steps.curve.evaluate(_playbackTime), weight);
        continue;
      }
      if (!sampler.sample(_playbackTime, channel.rest, channel._scratch)) {
        continue;
      }
      if (additive) {
        channel._addOffset(binding.reference ?? channel.rest, weight);
      } else {
        channel._add(weight);
      }
    }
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
    _player?._bindingsChanged(this);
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
    _fade = null;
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
    _player?._bindingsChanged(this);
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
      final bind = channel.bindTarget;
      final node = resolveAnimationTarget(target, _mapped(bind.nodeName));
      if (node == null) {
        unresolvedTracks.add(
          '${bind.nodeName} (${bind.path ?? bind.property.name})',
        );
        continue;
      }
      resolvedChannels++;
      final mask = _mask?.weightOf(bind.nodeName) ?? 1;
      if (mask <= 0) continue;
      _bindings.add(_Binding(node, channel.resolver, mask, bind: bind));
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

  // Gives every binding the channel of [player] it blends into, resolving
  // the property tracks, which need the player's binder, on the way.
  void _bindChannels(AnimationPlayer player) {
    _bindings.removeWhere((binding) => binding.track != null);
    for (final binding in _bindings) {
      binding.channel = player._channelFor(binding.node, binding.bind!);
    }
    for (final track in _animation.propertyTracks) {
      final node = _resolveTrackTarget(_boundRoot, track.targetPath);
      if (node == null) {
        unresolvedTracks.add('${track.targetPath} (${track.property})');
        continue;
      }
      final mask = _mask?.weightOf(node.name) ?? 1;
      if (mask <= 0) continue;
      final channel = player._trackChannelFor(node, track);
      if (channel == null) {
        unresolvedTracks.add(
          '${track.targetPath.isEmpty ? node.name : track.targetPath} '
          '(${track.property}: not animatable here)',
        );
        continue;
      }
      _bindings.add(
        _Binding(node, track.evaluator._sampler, mask, track: track)
          ..channel = channel,
      );
    }
    _resolveReferences();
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
}

// A weight on its way from one value to another.
class _Fade {
  _Fade(this.from, this.to, this.duration);

  final double from;
  final double to;
  final double duration;
  double elapsed = 0;
}

class _BothMasks extends AnimationMask {
  _BothMasks(this._a, this._b);

  final AnimationMask _a;
  final AnimationMask _b;

  @override
  double weightOf(String nodeName) =>
      _a.weightOf(nodeName) * _b.weightOf(nodeName);
}
