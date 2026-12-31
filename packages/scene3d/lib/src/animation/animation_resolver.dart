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

  /// Advances this source and evaluates its player, writing nothing. Returns
  /// false when the source has nothing to contribute this frame, which
  /// leaves the nodes it is bound to alone.
  bool advanceAnimation(double deltaSeconds);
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
  final Map<Node, _DrivenNode> _nodes = {};
  final List<AnimationSource> _evaluated = [];
  final Set<Node> _composeNodes = {};
  bool _membersChanged = true;
  int _seenVersion = -1;
  int _frame = 0;

  /// Whether no source is registered.
  bool get isEmpty => _sources.isEmpty;

  /// Starts ticking [source] and writing what it drives.
  void register(AnimationSource source) {
    if (_sources.contains(source)) return;
    final player = source.animationPlayer;
    assert(
      player._resolver == null,
      'An AnimationPlayer is ticked by one resolver at a time',
    );
    player._resolver = this;
    player._source = source;
    _sources.add(source);
    _membersChanged = true;
  }

  /// Stops ticking [source], leaving the nodes it drove as they are.
  void unregister(AnimationSource source) {
    if (!_sources.remove(source)) return;
    final player = source.animationPlayer;
    player._resolver = null;
    player._source = null;
    player._sharesTargets = false;
    _membersChanged = true;
    _refresh();
  }

  /// Advances every source by [deltaSeconds] and writes the blended result.
  void update(double deltaSeconds) {
    if (_sources.isEmpty) return;
    _frame++;
    _evaluated.clear();
    // Ahead of the evaluation, so a source that bound a node since the last
    // update blends from the shared rest value on its first frame.
    _refresh();
    // By index, since a source may register another while it advances.
    for (var i = 0; i < _sources.length; i++) {
      final source = _sources[i];
      if (!source.advanceAnimation(deltaSeconds)) continue;
      source.animationPlayer._evaluatedFrame = _frame;
      _evaluated.add(source);
    }
    if (_evaluated.isEmpty) return;
    // Again, for whatever a source bound while it advanced.
    _refresh();

    _composeNodes.clear();
    for (final source in _evaluated) {
      final player = source.animationPlayer;
      final partial = source.animationWeight < 1;
      if (!partial && !player._sharesTargets) {
        player._writeBack();
        continue;
      }
      for (final entry in player._targetTransforms.entries) {
        if (!partial && _nodes[entry.key]!.players.length == 1) {
          player._writeNode(entry.key, entry.value);
        } else {
          _composeNodes.add(entry.key);
        }
      }
      for (final entry in player._propertyStates.entries) {
        if (!partial && _nodes[entry.key]!.players.length == 1) {
          for (final state in entry.value.values) {
            state.writeBack();
          }
        } else {
          _composeNodes.add(entry.key);
        }
      }
    }
    for (final node in _composeNodes) {
      _compose(node, _nodes[node]!);
    }
  }

  // Rebuilds which players drive which nodes when a source came or went, or
  // a player's bindings changed.
  void _refresh() {
    var version = 0;
    for (final source in _sources) {
      version += source.animationPlayer._bindingsVersion;
    }
    if (!_membersChanged && version == _seenVersion) return;
    _membersChanged = false;
    _seenVersion = version;

    for (final driven in _nodes.values) {
      driven.players.clear();
    }
    for (final source in _sources) {
      final player = source.animationPlayer;
      player._sharesTargets = false;
      for (final node in player._targetTransforms.keys) {
        (_nodes[node] ??= _DrivenNode()).players.add(player);
      }
      for (final node in player._propertyStates.keys) {
        final players = (_nodes[node] ??= _DrivenNode()).players;
        if (players.isEmpty || !identical(players.last, player)) {
          players.add(player);
        }
      }
    }
    _nodes.removeWhere((_, driven) => driven.players.isEmpty);
    for (final entry in _nodes.entries) {
      final driven = entry.value;
      driven.shareRest(entry.key);
      if (driven.players.length < 2) continue;
      for (final player in driven.players) {
        player._sharesTargets = true;
      }
    }
  }

  void _compose(Node node, _DrivenNode driven) {
    // The players that evaluated this frame, lowest layer first and in
    // registration order within a layer.
    final drivers = driven.active..clear();
    for (final player in driven.players) {
      if (player._evaluatedFrame != _frame) continue;
      final layer = player._source!.animationLayer;
      var at = drivers.length;
      while (at > 0 && drivers[at - 1]._source!.animationLayer > layer) {
        at--;
      }
      drivers.insert(at, player);
    }
    if (drivers.isEmpty) return;
    _composeTransform(node, driven, drivers);
    _composeMorphWeights(node, driven, drivers);
    _composePaths(node, drivers);
    _composeProperties(node, drivers);
  }

  // Scratch for one property's blend across layers.
  final _LinearBlend _linear = _LinearBlend();
  final _RotationBlend _rotation = _RotationBlend();

  void _composeTransform(
    Node node,
    _DrivenNode driven,
    List<AnimationPlayer> drivers,
  ) {
    final rest = driven.pose;
    if (rest == null) return;
    var drives = false;
    for (final player in drivers) {
      if (player._targetTransforms[node]?.drivesTransform ?? false) {
        drives = true;
        break;
      }
    }
    if (!drives) return;
    final out = driven.nextPose().._setFrom(rest);

    final translation = AnimationProperty.translation.index;
    _linear.begin(out.translation.storage, rest.translation.storage, 3);
    for (final player in drivers) {
      final transforms = player._targetTransforms[node];
      if (transforms == null) continue;
      _linear.add(
        transforms.animatedPose.translation.storage,
        transforms._clipWeights[translation],
        player._source!,
      );
    }
    _linear.end();

    final scale = AnimationProperty.scale.index;
    _linear.begin(out.scale.storage, rest.scale.storage, 3);
    for (final player in drivers) {
      final transforms = player._targetTransforms[node];
      if (transforms == null) continue;
      _linear.add(
        transforms.animatedPose.scale.storage,
        transforms._clipWeights[scale],
        player._source!,
      );
    }
    _linear.end();

    final rotation = AnimationProperty.rotation.index;
    _rotation.begin(out.rotation, rest.rotation);
    for (final player in drivers) {
      final transforms = player._targetTransforms[node];
      if (transforms == null) continue;
      _rotation.add(
        transforms.animatedPose.rotation,
        transforms._clipWeights[rotation],
        player._source!,
      );
    }
    _rotation.end();

    node.setLocalTransformTrs(out);
  }

  void _composeMorphWeights(
    Node node,
    _DrivenNode driven,
    List<AnimationPlayer> drivers,
  ) {
    final rest = driven.morph;
    if (rest == null || node.internalMorphWeights == null) return;
    final out = driven.composedMorph ??= Float32List(rest.length);
    if (out.length != rest.length) return;
    out.setAll(0, rest);
    final weights = AnimationProperty.weights.index;
    _linear.begin(out, rest, rest.length);
    for (final player in drivers) {
      final transforms = player._targetTransforms[node];
      final animated = transforms?.animatedMorphWeights;
      if (animated == null || animated.length != rest.length) continue;
      _linear.add(animated, transforms!._clipWeights[weights], player._source!);
    }
    _linear.end();
    node.setMorphWeights(out);
  }

  void _composePaths(Node node, List<AnimationPlayer> drivers) {
    for (var i = 0; i < drivers.length; i++) {
      final paths = drivers[i]._targetTransforms[node]?.paths;
      if (paths == null) continue;
      for (final entry in paths.entries) {
        // Each path is composed once, by the first driver that has it.
        var earlier = false;
        for (var j = 0; j < i && !earlier; j++) {
          earlier =
              drivers[j]._targetTransforms[node]?.paths.containsKey(
                entry.key,
              ) ??
              false;
        }
        if (earlier) continue;
        final first = entry.value;
        final rest = first.bind;
        final out = first._composed ??= Float32List(rest.length);
        out.setAll(0, rest);
        _linear.begin(out, rest, rest.length);
        for (var j = i; j < drivers.length; j++) {
          final state = drivers[j]._targetTransforms[node]?.paths[entry.key];
          if (state == null || state.animated.length != rest.length) continue;
          _linear.add(state.animated, state._clipWeight, drivers[j]._source!);
        }
        _linear.end();
        first._writeShared(out);
        for (var j = i + 1; j < drivers.length; j++) {
          drivers[j]._targetTransforms[node]?.paths[entry.key]?._noteWritten(
            out,
          );
        }
      }
    }
  }

  void _composeProperties(Node node, List<AnimationPlayer> drivers) {
    for (var i = 0; i < drivers.length; i++) {
      final states = drivers[i]._propertyStates[node];
      if (states == null) continue;
      for (final entry in states.entries) {
        var earlier = false;
        for (var j = 0; j < i && !earlier; j++) {
          earlier =
              drivers[j]._propertyStates[node]?.containsKey(entry.key) ?? false;
        }
        if (earlier) continue;
        final first = entry.value;
        switch (first.kind) {
          case TrackValueKind.discrete:
            _composeDiscrete(node, entry.key, first, drivers, i);
          case TrackValueKind.quaternion:
            final rest = first._restQuaternion();
            final out = Quaternion.copy(rest);
            _rotation.begin(out, rest);
            for (var j = i; j < drivers.length; j++) {
              final state = drivers[j]._propertyStates[node]?[entry.key];
              if (state == null || state.kind != first.kind) continue;
              _rotation.add(
                state._quat,
                state.touched ? state.totalWeight : 0,
                drivers[j]._source!,
              );
            }
            _rotation.end();
            first._writeQuaternion(out);
          default:
            final rest = first.rest;
            final out = first._composed..setAll(0, rest);
            _linear.begin(out, rest, first.components);
            for (var j = i; j < drivers.length; j++) {
              final state = drivers[j]._propertyStates[node]?[entry.key];
              if (state == null || state.kind != first.kind) continue;
              _linear.add(
                state._animated(),
                state.touched ? state.totalWeight : 0,
                drivers[j]._source!,
              );
            }
            _linear.end();
            first.handle._writeNumeric!(out);
        }
      }
    }
  }

  // A stepped value has nothing to blend. Within a layer the heaviest source
  // has it, and a higher layer takes it once that layer holds at least half
  // the weight.
  void _composeDiscrete(
    Node node,
    String property,
    _PropertyBlendState first,
    List<AnimationPlayer> drivers,
    int from,
  ) {
    Object? value;
    int? layer;
    Object? layerValue;
    var layerBest = 0.0;
    var layerTotal = 0.0;
    void endLayer() {
      if (layerValue != null && (value == null || layerTotal >= 0.5)) {
        value = layerValue;
      }
      layerValue = null;
      layerBest = 0;
      layerTotal = 0;
    }

    for (var j = from; j < drivers.length; j++) {
      final state = drivers[j]._propertyStates[node]?[property];
      if (state == null || state.discreteValue == null) continue;
      final source = drivers[j]._source!;
      if (source.animationLayer != layer) {
        endLayer();
        layer = source.animationLayer;
      }
      final weight = state.discreteWeight * source.animationWeight;
      if (weight <= 0) continue;
      layerTotal += weight;
      if (weight > layerBest) {
        layerBest = weight;
        layerValue = state.discreteValue;
      }
    }
    endLayer();
    final result = value;
    if (result != null) first.handle._writeDiscrete!(result);
  }
}

// The players driving one node, and the rest values they share.
class _DrivenNode {
  final List<AnimationPlayer> players = [];
  final List<AnimationPlayer> active = [];

  DecomposedTransform? pose;
  Float32List? morph;
  Float32List? composedMorph;
  final Map<String, Float32List> paths = {};
  final Map<String, Float64List> properties = {};

  // A node keeps the pose it is given, so the next one is blended in the
  // other of a pair.
  DecomposedTransform? _poseA;
  DecomposedTransform? _poseB;
  bool _flip = false;

  DecomposedTransform nextPose() {
    _flip = !_flip;
    return _flip ? (_poseA ??= pose!.clone()) : (_poseB ??= pose!.clone());
  }

  // Gives every player the rest value the first of them captured, so one
  // that binds while another is already moving the node does not take the
  // moved value for its rest. A shared value nobody holds any longer is
  // dropped first, so a node let go and bound again starts fresh.
  void shareRest(Node node) {
    var poseHeld = false;
    var morphHeld = false;
    for (final player in players) {
      final transforms = player._targetTransforms[node];
      if (transforms == null) continue;
      poseHeld = poseHeld || identical(transforms.bindPose, pose);
      morphHeld = morphHeld || identical(transforms.bindMorphWeights, morph);
    }
    if (!poseHeld) pose = null;
    if (!morphHeld) morph = null;
    paths.removeWhere((key, shared) {
      for (final player in players) {
        if (identical(
          player._targetTransforms[node]?.paths[key]?.bind,
          shared,
        )) {
          return false;
        }
      }
      return true;
    });
    properties.removeWhere((key, shared) {
      for (final player in players) {
        if (identical(player._propertyStates[node]?[key]?.rest, shared)) {
          return false;
        }
      }
      return true;
    });

    for (final player in players) {
      final transforms = player._targetTransforms[node];
      if (transforms != null) {
        final sharedPose = pose;
        if (sharedPose == null) {
          pose = transforms.bindPose;
        } else {
          transforms.bindPose = sharedPose;
        }
        final own = transforms.bindMorphWeights;
        if (own != null) {
          final sharedMorph = morph;
          if (sharedMorph == null) {
            morph = own;
          } else if (sharedMorph.length == own.length) {
            transforms.bindMorphWeights = sharedMorph;
          }
        }
        for (final entry in transforms.paths.entries) {
          final shared = paths[entry.key];
          if (shared == null) {
            paths[entry.key] = entry.value.bind;
          } else if (shared.length == entry.value.bind.length) {
            entry.value.bind = shared;
          }
        }
      }
      final states = player._propertyStates[node];
      if (states == null) continue;
      for (final entry in states.entries) {
        if (entry.value.components == 0) continue;
        final shared = properties[entry.key];
        if (shared == null) {
          properties[entry.key] = entry.value.rest;
        } else {
          entry.value.rest = shared;
        }
      }
    }
  }
}

// Blends one property whose components mix linearly, across the sources
// driving it. Each source gives the value its own clips blended to, which
// leans toward the rest value by whatever weight they leave unused, so the
// value the clips alone ask for is recovered before sources are mixed.
class _LinearBlend {
  late List<double> _out;
  late List<double> _rest;
  int _count = 0;
  int? _layer;
  double _layerWeight = 0;
  Float64List _layerSum = Float64List(4);

  void begin(List<double> out, List<double> rest, int count) {
    _out = out;
    _rest = rest;
    _count = count;
    _layer = null;
    _layerWeight = 0;
    if (_layerSum.length < count) _layerSum = Float64List(count);
  }

  void add(List<double> animated, double clipWeight, AnimationSource source) {
    final weight = clipWeight * source.animationWeight;
    if (clipWeight <= 0 || weight <= 0) return;
    if (source.animationLayer != _layer) {
      _endLayer();
      _layer = source.animationLayer;
    }
    final unlean = 1 / (clipWeight < 1 ? clipWeight : 1);
    for (var i = 0; i < _count; i++) {
      final asked = _rest[i] + (animated[i] - _rest[i]) * unlean;
      _layerSum[i] += asked * weight;
    }
    _layerWeight += weight;
  }

  void end() => _endLayer();

  void _endLayer() {
    if (_layerWeight > 0) {
      final take = _layerWeight < 1 ? _layerWeight : 1.0;
      for (var i = 0; i < _count; i++) {
        _out[i] += (_layerSum[i] / _layerWeight - _out[i]) * take;
      }
    }
    for (var i = 0; i < _count; i++) {
      _layerSum[i] = 0;
    }
    _layerWeight = 0;
  }
}

// The same blend for a rotation, with slerp in place of the linear mix.
class _RotationBlend {
  late Quaternion _out;
  late Quaternion _rest;
  int? _layer;
  double _layerWeight = 0;
  final Quaternion _layerValue = Quaternion.identity();

  void begin(Quaternion out, Quaternion rest) {
    _out = out;
    _rest = rest;
    _layer = null;
    _layerWeight = 0;
  }

  void add(Quaternion animated, double clipWeight, AnimationSource source) {
    final weight = clipWeight * source.animationWeight;
    if (clipWeight <= 0 || weight <= 0) return;
    if (source.animationLayer != _layer) {
      _endLayer();
      _layer = source.animationLayer;
    }
    final asked = clipWeight < 1
        ? _rest.slerp(animated, 1 / clipWeight)
        : animated;
    _layerWeight += weight;
    if (_layerWeight == weight) {
      _layerValue.setFrom(asked);
    } else {
      _layerValue.setFrom(_layerValue.slerp(asked, weight / _layerWeight));
    }
  }

  void end() => _endLayer();

  void _endLayer() {
    if (_layerWeight > 0) {
      final take = _layerWeight < 1 ? _layerWeight : 1.0;
      _out.setFrom(_out.slerp(_layerValue, take));
    }
    _layerWeight = 0;
  }
}
