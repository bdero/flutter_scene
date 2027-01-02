part of '../animation.dart';

/// Something that drives node properties through an [AnimationPlayer] and
/// is ticked by a [SceneAnimationResolver].
abstract interface class AnimationSource {
  /// The player holding this source's clips and blend state.
  AnimationPlayer get animationPlayer;

  /// The layer this source blends on. Sources on one layer share a property
  /// by weight. A higher layer takes a property over from the layers below,
  /// by as much weight as it has on it.
  int get animationLayer;

  /// Scales every clip weight of this source, from 0 to 1. Ramping it hands
  /// properties to and from the layers below.
  double get animationWeight;

  /// Advances this source and its player's clips, writing nothing. Returns
  /// false when the source has nothing to contribute this frame, which
  /// leaves the nodes it is bound to alone.
  bool advanceAnimation(double deltaSeconds);

  /// The node this source plays on.
  Node get animationNode;

  /// What this source is doing, as JSON, for a debugging tool.
  Map<String, Object?> describeAnimation();
}

/// Blends every animation source of one scene and writes the result.
///
/// A player on its own blends its clips and writes each node. Two players
/// writing the same node would leave whichever ran last, each blending from
/// whatever pose the other left behind. The resolver gives sources that
/// share a node one rest value and one write.
///
///  * Sources on the same [AnimationSource.animationLayer] share a property
///    by weight, as clips in one player do. Past a total of one the weights
///    are scaled down, and under one the rest goes to what is below.
///  * A higher layer takes a property over from the layers below by its own
///    total weight, so a full-weight source on top replaces them and its
///    weight ramping to zero hands the property back.
///  * A source that returns false from
///    [AnimationSource.advanceAnimation] writes nothing.
///
/// The scene ticks the resolver before its walk over the nodes, so a pose
/// reaches the descendants of the nodes it moves in the same frame.
class SceneAnimationResolver {
  final List<AnimationSource> _sources = [];
  final List<AnimationPlayer> _contributing = [];

  // The pose every source driving a node shares, so they blend into one
  // value from one rest.
  Map<Node, NodePose> _poses = {};
  bool _membersChanged = true;
  int _seenVersion = -1;

  // Made by the first modifier, so a scene without one carries none of it.
  PoseModifierStack? _modifiers;

  /// What changes the pose after it has blended.
  PoseModifierStack get modifierStack => _modifiers ??= PoseModifierStack();

  /// The registered modifiers.
  List<PoseModifier> get modifiers => _modifiers?.modifiers ?? const [];

  /// Whether no source is registered.
  bool get isEmpty => _sources.isEmpty;

  /// The registered sources, in the order they were added.
  List<AnimationSource> get sources => List.unmodifiable(_sources);

  /// Starts ticking [source] and writing what it drives.
  void register(AnimationSource source) {
    if (_sources.contains(source)) return;
    final player = source.animationPlayer;
    assert(
      player._resolver == null,
      'An AnimationPlayer is ticked by one resolver at a time',
    );
    player._resolver = this;
    _sources.add(source);
    _membersChanged = true;
  }

  /// Stops ticking [source], leaving the nodes it drove as they are.
  void unregister(AnimationSource source) {
    if (!_sources.remove(source)) return;
    source.animationPlayer._resolver = null;
    _membersChanged = true;
    _refresh();
  }

  /// Advances every source by [deltaSeconds], writes the blended result, and
  /// runs the modifiers on it.
  void update(double deltaSeconds) {
    final modifiers = _modifiers;
    modifiers?._restore();
    _blend(deltaSeconds);
    modifiers?._run(deltaSeconds);
  }

  void _blend(double deltaSeconds) {
    if (_sources.isEmpty) return;
    // Ahead of the sources, so one that bound a node since the last update
    // blends from the shared rest value on its first frame.
    _refresh();
    _contributing.clear();
    // By index, since a source may register another while it advances.
    for (var i = 0; i < _sources.length; i++) {
      final source = _sources[i];
      if (!source.advanceAnimation(deltaSeconds)) continue;
      _contributing.add(
        source.animationPlayer
          .._mixLayer = source.animationLayer
          .._mixWeight = source.animationWeight,
      );
    }
    if (_contributing.isEmpty) return;
    // Again, for whatever a source bound while it advanced.
    _refresh();
    _mix(_contributing);
  }

  // Points the players that drive one node at one pose, when a source came
  // or went or a player's bindings changed.
  void _refresh() {
    var version = 0;
    for (final source in _sources) {
      version += source.animationPlayer._bindingsVersion;
    }
    if (!_membersChanged && version == _seenVersion) return;
    _membersChanged = false;
    _seenVersion = version;

    // A pose some player still holds stays, since it has the rest value
    // from before anything moved the node. One nobody holds is dropped, so
    // a node let go and bound again starts fresh.
    final shared = <Node, NodePose>{};
    for (final source in _sources) {
      for (final pose in source.animationPlayer._poses.values) {
        if (identical(_poses[pose.node], pose)) shared[pose.node] = pose;
      }
    }
    for (final source in _sources) {
      source.animationPlayer._share(shared);
    }
    _poses = shared;
  }
}
