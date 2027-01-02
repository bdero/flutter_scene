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
  final List<AnimationClip> _clips = [];

  // What the clips have ever driven. A target whose clip is gone stays here
  // and is held at rest.
  final Map<Node, NodePose> _poses = {};
  final Set<PoseChannel> _channels = {};

  // The resolver blending this player with the scene's other sources, or
  // null while the player writes its own result.
  SceneAnimationResolver? _resolver;

  // Bumped whenever the set of nodes and properties this player drives may
  // have changed, so the resolver knows to look again.
  int _bindingsVersion = 0;

  // Where this player's clips blend against those of other players, and how
  // much they weigh. Set from the source ahead of each blend.
  int _mixLayer = 0;
  double _mixWeight = 1;

  /// Whether a [SceneAnimationResolver] ticks this player. A resolved player
  /// is advanced and written by its scene, ahead of the frame's walk, and
  /// must not be updated by its owner as well.
  @internal
  bool get isResolved => _resolver != null;

  /// The resolver ticking this player, or null.
  @internal
  SceneAnimationResolver? get resolver => _resolver;

  /// Whether any clip on this player is playing or fading.
  bool get hasPlayingClips {
    for (final clip in _clips) {
      if (clip.playing || clip.fading) return true;
    }
    return false;
  }

  /// Whether any clip on this player weighs anything.
  @internal
  bool get hasWeight {
    for (final clip in _clips) {
      if (clip._weight > 0) return true;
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

  PoseChannel _addChannel(
    Node node,
    Object key,
    PoseChannel Function(NodePose) make,
  ) {
    final pose = _poses[node] ??= NodePose(node);
    final channel = pose.channels[key] ??= make(pose);
    _channels.add(channel);
    return channel;
  }

  // The channel [bind] drives on [node], or null when the node has nothing
  // there, such as morph weights on a mesh with no targets.
  PoseChannel? _channelFor(Node node, BindKey bind) {
    final property = bind.property;
    switch (property) {
      case AnimationProperty.translation:
      case AnimationProperty.rotation:
      case AnimationProperty.scale:
        return _addChannel(
          node,
          property,
          (pose) => PoseChannel._(
            pose,
            property,
            switch (property) {
              AnimationProperty.rotation => PoseBlend.rotation,
              AnimationProperty.scale => PoseBlend.scale,
              _ => PoseBlend.linear,
            },
            property == AnimationProperty.rotation ? 4 : 3,
            null,
            null,
          ),
        );
      case AnimationProperty.weights:
        final count = node.internalMorphWeights?.length;
        if (count == null) return null;
        return _addChannel(
          node,
          property,
          (pose) => PoseChannel._(
            pose,
            property,
            PoseBlend.linear,
            count,
            (out) {
              final live = node.internalMorphWeights;
              if (live != null) out.setRange(0, min(count, live.length), live);
            },
            (value, _) {
              if (node.internalMorphWeights == null) return;
              node.setMorphWeights(value);
            },
          ),
        );
      case AnimationProperty.path:
        final path = bind.path!;
        final key = 'path:$path';
        final known = _poses[node]?.channels[key];
        final target = known == null ? resolveAnimatedPath(node, path) : null;
        if (known == null && target == null) {
          debugPrint(
            'Animation channel path "$path" has nothing to drive on node '
            '"${node.name}"; skipped',
          );
          return null;
        }
        return _addChannel(node, key, (pose) {
          final count = target!.componentCount;
          // The last value written, so a held value doesn't dirty a material
          // every frame.
          final written = Float64List(count);
          return PoseChannel._(
            pose,
            key,
            PoseBlend.linear,
            count,
            (out) {
              target.read(out);
              written.setRange(0, count, out);
            },
            (value, _) {
              var changed = false;
              for (var i = 0; i < count; i++) {
                if (written[i] == value[i]) continue;
                written[i] = value[i];
                changed = true;
              }
              if (changed) target.write(written);
            },
          );
        });
    }
  }

  // The channel [track] drives on [node], or null when nothing there can be
  // animated by it.
  PoseChannel? _trackChannelFor(Node node, PropertyTrack track) {
    final kind = track.kind;
    final key = '${track.property}:${kind.index}';
    final handle =
        track.handle ??
        _builtinPropertyHandle(node, track.property, kind) ??
        propertyBinder?.call(node, track.property, kind);
    if (handle == null) return null;
    return _addChannel(
      node,
      key,
      (pose) => PoseChannel._(
        pose,
        key,
        switch (kind) {
          TrackValueKind.discrete => PoseBlend.discrete,
          TrackValueKind.quaternion => PoseBlend.rotation,
          _ => PoseBlend.linear,
        },
        trackValueComponents(kind),
        handle._readRest,
        (value, step) {
          // TODO(animation-discrete-rest): capture a stepped property's rest
          // value too. Until then it keeps the last value written.
          if (step != null) handle._writeDiscrete?.call(step);
          handle._writeNumeric?.call(value);
        },
      ),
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
    for (final replaced in [..._clips]) {
      if (replaced._animation.name == animation.name) removeClip(replaced);
    }
    return addClip(animation, bindTarget, mask: mask);
  }

  /// [createAnimationClip] without replacing a clip of the same name, for a
  /// caller that keeps track of its own clips and may play one animation
  /// twice at once.
  @internal
  AnimationClip addClip(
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
    _clips.add(clip);
    _bindingsChanged(clip);
    return clip;
  }

  // Binds [clip] to the channels it drives, making those nothing drove yet.
  // Targets it no longer drives stay with the player and settle at rest.
  void _bindingsChanged(AnimationClip clip) {
    clip._bindChannels(this);
    _bindingsVersion++;
  }

  /// Unregisters [clip] so it no longer contributes to the blend.
  ///
  /// Bind poses recorded for its nodes are kept (other clips may share
  /// them). No-op when [clip] is not registered.
  void removeClip(AnimationClip clip) {
    if (!_clips.remove(clip)) return;
    clip._player = null;
    _bindingsVersion++;
  }

  /// Returns the registered clip whose [Animation.name] equals [name],
  /// or `null` if none is registered.
  AnimationClip? getClipByName(String name) {
    for (final clip in _clips) {
      if (clip._animation.name == name) return clip;
    }
    return null;
  }

  // See [AnimationClip.crossFadeTo].
  void _crossFadeTo(AnimationClip next, double duration) {
    if (!next.playing) {
      next
        .._rewind()
        ..play();
    }
    for (final clip in _clips) {
      if (identical(clip, next) ||
          clip.layer != next.layer ||
          clip._additive != null) {
        continue;
      }
      if (clip._weight > 0 || clip.playing) {
        clip.fadeTo(0, duration: duration);
      }
    }
    next.fadeTo(1, duration: duration);
  }

  // Moves this player's channels onto the poses in [shared], adding those of
  // the nodes it has none for.
  void _share(Map<Node, NodePose> shared) {
    var moved = false;
    for (final own in [..._poses.values]) {
      final pose = shared[own.node] ??= own;
      if (identical(pose, own)) continue;
      pose._merge(own);
      _poses[own.node] = pose;
      moved = true;
    }
    if (!moved) return;
    PoseChannel sharedOf(PoseChannel channel) =>
        _poses[channel.pose.node]!.channels[channel.key]!;
    final channels = [..._channels];
    _channels
      ..clear()
      ..addAll(channels.map(sharedOf));
    for (final clip in _clips) {
      for (final binding in clip._bindings) {
        final channel = binding.channel;
        if (channel != null) binding.channel = sharedOf(channel);
      }
      clip._resolveReferences();
    }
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
    _poses.clear();
    _channels.clear();
    for (final clip in _clips) {
      clip.nameMap = nameMap;
      clip.rebind(newRoot, animation: byName[clip._animation.name]);
    }
  }

  /// Every clip that weighs something or is playing, as JSON, for a
  /// debugging tool.
  @internal
  List<Map<String, Object?>> describeClips() => [
    for (final clip in _clips)
      if (clip._weight > 0 || clip.playing)
        {
          'clip': clip._animation.name,
          'weight': clip._weight,
          'time': clip._playbackTime,
          'length': clip._animation.endTime,
          'speed': clip.playbackTimeScale,
          'playing': clip.playing,
          if (clip.layer != 0) 'layer': clip.layer,
          if (clip._additive != null) 'additive': true,
          if (clip._mask != null) 'masked': true,
        },
  ];

  /// Restores every bound target to its captured rest state: bind poses on
  /// transforms, rest morph weights, and rest property values. Used to end
  /// an editor preview without touching the document (discrete properties,
  /// whose rests are not captured, are the caller's to re-apply).
  void restoreRestPose() {
    final frame = ++_mixFrame;
    for (final channel in _channels) {
      channel
        .._begin(frame)
        .._writeTo(frame);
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
    for (final pose in _poses.values) {
      pose.rest = NodePose._restOf(pose.node);
    }
    for (final channel in _channels) {
      channel._captureRest();
    }
    for (final clip in _clips) {
      clip._resolveReferences();
    }
  }

  /// Unregisters every clip and forgets every bound target, leaving nodes
  /// as they are. Call [restoreRestPose] first to put them back at rest.
  void clear() {
    for (final clip in _clips) {
      clip._player = null;
    }
    _clips.clear();
    _poses.clear();
    _channels.clear();
    _bindingsVersion++;
  }

  /// Advances every clip by [deltaSeconds], blends them, and writes the
  /// result to the bound nodes.
  ///
  /// Clips blend for each property of each node on its own, in layers (see
  /// [AnimationClip.layer]). Within a layer a value is the average of what
  /// its clips ask for by weight, whatever order the clips were made in, a
  /// rotation included. A layer whose weights total less than one leaves
  /// the rest of the value to the layers below it, and the lowest to the
  /// rest pose. Additive clips go on top of their layer and take no weight
  /// from it (see [AnimationClip.additive]). A stepped property has nothing
  /// to average and takes the value of the heaviest clip driving it.
  ///
  /// Zero weight is not the same as a muted track. A clip at zero weight
  /// still owns the properties it is bound to and holds them at rest. A
  /// muted track is left out when its clip is built, so its property is not
  /// driven at all and keeps whatever value it has.
  void update(double deltaSeconds) {
    advance(deltaSeconds);
    _mixLayer = 0;
    _mixWeight = 1;
    _mix([this]);
  }

  /// Advances the clips and their fades by [deltaSeconds] without posing
  /// anything. [update] is this followed by the blend, and a
  /// [SceneAnimationResolver] calls this alone and blends the players of its
  /// scene together. [speed] scales how far the clips play, and not how fast
  /// they fade.
  @internal
  void advance(double deltaSeconds, {double speed = 1}) {
    // By index, since an event listener may add a clip.
    for (var i = 0; i < _clips.length; i++) {
      _clips[i]
        .._stepFade(deltaSeconds)
        ..advance(deltaSeconds * speed);
    }
  }
}
