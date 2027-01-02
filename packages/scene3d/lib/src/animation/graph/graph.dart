/// An animation graph, the nodes it is built from, and what plays them.
///
/// Nodes are descriptions. Each one makes a runtime that holds the playheads
/// and, every update, turns the weight it is given into weights for its
/// children. The leaves put theirs on clips of one [AnimationPlayer], so the
/// whole graph blends in the player's own layers and a graph of one clip is
/// that clip.
library;

import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/node.dart';

import 'parameters.dart';

/// A graph that decides what a character plays from a few parameters.
///
/// Make the parameters first, then the tree that reads them, and hand the
/// graph to an `AnimationGraphComponent` on the character's root.
///
/// ```dart
/// final graph = AnimationGraph();
/// final speed = graph.number('speed');
/// final jump = graph.trigger('jump');
/// graph.root = AnimationStateMachineNode(
///   states: [
///     AnimationGraphState(
///       'move',
///       AnimationBlendSpace1D(speed, {
///         0: AnimationClipNode(idle),
///         1.5: AnimationClipNode(walk),
///         4: AnimationClipNode(run),
///       }),
///     ),
///     AnimationGraphState('jump', AnimationClipNode(leap, loop: false)),
///   ],
///   transitions: [
///     AnimationGraphTransition(from: 'move', to: 'jump', when: [jump.fired]),
///     AnimationGraphTransition(
///       from: 'jump',
///       to: 'move',
///       when: [AnimationCondition.after(0.8)],
///     ),
///   ],
/// );
/// hero.addComponent(AnimationGraphComponent(graph));
/// // Every frame.
/// speed.value = velocity.length;
/// ```
///
/// The parameters hold one character's values, so give each character a
/// graph of its own.
/// {@category Animation}
class AnimationGraph {
  /// Creates a graph, with its [root] if it reads no parameters.
  AnimationGraph({this.root});

  /// The node that poses the character.
  AnimationGraphNode? root;

  final Map<String, AnimationParameter> _parameters = {};

  /// The parameters, in the order they were made.
  Iterable<AnimationParameter> get parameters => _parameters.values;

  T _add<T extends AnimationParameter>(T parameter) {
    if (_parameters.containsKey(parameter.name)) {
      throw ArgumentError.value(
        parameter.name,
        'name',
        'The graph already has a parameter of this name',
      );
    }
    _parameters[parameter.name] = parameter;
    return parameter;
  }

  /// Adds a number for the graph to read.
  AnimationNumber number(String name, {double value = 0}) =>
      _add(AnimationNumber(name, value));

  /// Adds a yes or no for the graph to read.
  AnimationBoolean boolean(String name, {bool value = false}) =>
      _add(AnimationBoolean(name, value));

  /// Adds something that happens once for the graph to react to.
  AnimationTrigger trigger(String name) => _add(AnimationTrigger(name));

  /// The parameter named [name], or null. Prefer keeping the object that
  /// [number], [boolean] or [trigger] returned.
  AnimationParameter? parameter(String name) => _parameters[name];
}

/// Where a graph plays, and who hears about it.
@internal
abstract interface class AnimationGraphHost {
  /// The player whose clips the graph weighs.
  AnimationPlayer get player;

  /// The node the clips bind under.
  Node get bindRoot;

  /// Called when a clip's playhead crosses [marker].
  void onMarker(
    Animation animation,
    AnimationEventMarker marker,
    double weight,
  );

  /// Called when [machine] starts playing, and with every state it enters.
  void onState(AnimationMachine machine, String? from, String to);
}

/// A state machine being played, as a host sees it.
@internal
abstract interface class AnimationMachine {
  /// The machine's name, empty unless it was given one.
  String get name;

  /// The state the machine is in, or null before it starts.
  String? get state;

  /// Goes straight to the state named [to]. Returns false when there is
  /// none.
  bool goTo(String to, double duration);
}

/// Where in the graph a node is being built.
@internal
final class AnimationGraphSite {
  /// Creates a site.
  const AnimationGraphSite(
    this.host, {
    this.layer = 0,
    this.mask,
    this.additive,
  });

  /// Where the graph plays.
  final AnimationGraphHost host;

  /// The blend layer of the node's clips.
  final int layer;

  /// What the node's clips may drive.
  final AnimationMask? mask;

  /// How the node's clips add to the layers below, or null to blend.
  final AnimationAdditive? additive;
}

/// One node of an [AnimationGraph].
/// {@category Animation}
abstract class AnimationGraphNode {
  /// Base constructor.
  const AnimationGraphNode();

  /// Makes what plays this node at [site].
  @internal
  AnimationNodeRuntime build(AnimationGraphSite site);
}

/// What plays one [AnimationGraphNode] on one character.
@internal
abstract class AnimationNodeRuntime {
  /// The highest blend layer the node's clips are on.
  int get topLayer;

  /// The seconds one time through takes at normal speed, or 0 when that
  /// means nothing here.
  double get length;

  /// How far through it is, from 0 to 1.
  double get phase;

  /// Starts over, [phase] of the way in.
  void start(double phase);

  /// Moves the node on by [deltaSeconds] and gives it [weight].
  ///
  /// [speed] scales time for everything under it. [reports] says whether its
  /// clips' events are wanted, which they are not for the lesser poses of a
  /// blend.
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  });

  /// Stops and takes every weight away, until the next [start].
  void stop();

  /// What the node is doing, as JSON.
  Map<String, Object?> describe();
}

/// Plays one animation.
/// {@category Animation}
class AnimationClipNode extends AnimationGraphNode {
  /// Plays [animation], over and over unless [loop] is false.
  const AnimationClipNode(this.animation, {this.loop = true, this.speed = 1});

  /// What plays.
  final Animation animation;

  /// Whether it starts over at the end, or stays on its last pose.
  final bool loop;

  /// How fast it plays. Negative plays backward.
  final double speed;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) =>
      _ClipRuntime(this, site);
}

class _ClipRuntime extends AnimationNodeRuntime {
  _ClipRuntime(this.node, AnimationGraphSite site)
    : clip = site.host.player.addClip(
        node.animation,
        site.host.bindRoot,
        mask: site.mask,
      ),
      topLayer = site.layer {
    clip
      ..loop = node.loop
      ..layer = site.layer
      ..additive = site.additive
      ..weight = 0;
    if (node.animation.events.isNotEmpty) {
      clip.addEventListener((marker) {
        if (_reports && clip.weight > 0) {
          site.host.onMarker(node.animation, marker, clip.weight);
        }
      });
    }
  }

  final AnimationClipNode node;
  final AnimationClip clip;
  bool _reports = false;

  @override
  final int topLayer;

  @override
  double get length =>
      node.speed == 0 ? 0 : node.animation.endTime / node.speed.abs();

  @override
  double get phase {
    final end = node.animation.endTime;
    if (end <= 0) return 0;
    final passed = clip.playbackTime / end;
    return node.speed < 0 ? 1 - passed : passed;
  }

  @override
  void start(double phase) {
    clip
      ..seek((node.speed < 0 ? 1 - phase : phase) * node.animation.endTime)
      ..play();
  }

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) {
    _reports = reports;
    clip
      ..weight = weight
      ..playbackTimeScale = node.speed * speed;
  }

  @override
  void stop() {
    clip
      ..weight = 0
      ..pause();
  }

  @override
  Map<String, Object?> describe() => {
    'kind': 'clip',
    'clip': node.animation.name,
    'weight': clip.weight,
    'phase': phase,
  };
}

/// Plays [child] faster or slower.
/// {@category Animation}
class AnimationSpeedNode extends AnimationGraphNode {
  /// Scales the speed of [child] by [speed], where 1 is as authored.
  const AnimationSpeedNode(this.child, this.speed);

  /// What plays.
  final AnimationGraphNode child;

  /// The scale, read every update.
  final AnimationNumber speed;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) =>
      _SpeedRuntime(child.build(site), speed);
}

class _SpeedRuntime extends AnimationNodeRuntime {
  _SpeedRuntime(this.child, this.scale);

  final AnimationNodeRuntime child;
  final AnimationNumber scale;

  @override
  int get topLayer => child.topLayer;

  // At the speed it plays now, so a state's progress follows it.
  @override
  double get length =>
      scale.value == 0 ? double.infinity : child.length / scale.value.abs();

  @override
  double get phase => child.phase;

  @override
  void start(double phase) => child.start(phase);

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) => child.update(
    deltaSeconds,
    weight,
    speed: speed * scale.value,
    reports: reports,
  );

  @override
  void stop() => child.stop();

  @override
  Map<String, Object?> describe() => {
    'kind': 'speed',
    'speed': scale.value,
    'child': child.describe(),
  };
}

/// Shared by the nodes that average their children.
@internal
abstract class AnimationMixRuntime extends AnimationNodeRuntime {
  /// Mixes [children], in step with each other when [sync] is set.
  AnimationMixRuntime(this.children, {required this.sync})
    : weights = List.filled(children.length, 0);

  /// What is mixed.
  final List<AnimationNodeRuntime> children;

  /// Whether the children play at one pace.
  final bool sync;

  /// The share of each child, which [weigh] sets to add up to one.
  final List<double> weights;

  /// Sets [weights] from the parameters, [deltaSeconds] after the last time.
  void weigh(double deltaSeconds);

  /// Forgets what came before, as when the node starts.
  void reset();

  int get _heaviest {
    var best = 0;
    for (var i = 1; i < weights.length; i++) {
      if (weights[i] > weights[best]) best = i;
    }
    return best;
  }

  @override
  late final int topLayer = children.fold(
    0,
    (top, child) => math.max(top, child.topLayer),
  );

  @override
  double get length {
    if (children.isEmpty) return 0;
    if (!sync) return children[_heaviest].length;
    var length = 0.0;
    var total = 0.0;
    for (var i = 0; i < children.length; i++) {
      final own = children[i].length;
      if (own <= 0 || !own.isFinite) continue;
      length += own * weights[i];
      total += weights[i];
    }
    return total > 0 ? length / total : 0;
  }

  @override
  double get phase => children.isEmpty ? 0 : children[_heaviest].phase;

  @override
  void start(double phase) {
    reset();
    weigh(0);
    for (final child in children) {
      child.start(phase);
    }
  }

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) {
    weigh(deltaSeconds);
    final pace = sync ? length : 0.0;
    final heaviest = children.isEmpty ? -1 : _heaviest;
    for (var i = 0; i < children.length; i++) {
      final child = children[i];
      final own = child.length;
      child.update(
        deltaSeconds,
        weight * weights[i],
        // Every child goes round in the time the mix takes, so they stay at
        // the phase they started at together.
        speed: pace > 0 && own > 0 && own.isFinite ? speed * own / pace : speed,
        reports: reports && i == heaviest,
      );
    }
  }

  @override
  void stop() {
    for (final child in children) {
      child.stop();
    }
  }

  /// The children with their shares, as JSON.
  List<Map<String, Object?>> describeChildren() => [
    for (var i = 0; i < children.length; i++)
      {'share': weights[i], 'node': children[i].describe()},
  ];
}

/// Follows a parameter, easing toward it when smoothed.
@internal
class AnimationFollower {
  /// Follows [parameter], covering about 63% of a change in [smoothing]
  /// seconds.
  AnimationFollower(this.parameter, this.smoothing);

  /// What is followed.
  final AnimationNumber parameter;

  /// The seconds most of a change takes, or 0 to follow at once.
  final double smoothing;

  double? _value;

  /// Where it has got to, [deltaSeconds] after the last time.
  double follow(double deltaSeconds) {
    final target = parameter.value;
    final value = _value;
    if (value == null || smoothing <= 0) return _value = target;
    return _value =
        target + (value - target) * math.exp(-deltaSeconds / smoothing);
  }

  /// Jumps to the parameter the next time.
  void reset() => _value = null;
}

/// One thing an [AnimationLayersNode] stacks on its base.
/// {@category Animation}
class AnimationLayer {
  /// Stacks [node], over the nodes [mask] allows and scaled by [weight].
  const AnimationLayer(this.node, {this.mask, this.weight, this.additive});

  /// What plays on the layer.
  final AnimationGraphNode node;

  /// What the layer drives and how strongly, or null for everything.
  final AnimationMask? mask;

  /// How much of the layer shows, from 0 to 1, or null for all of it.
  final AnimationNumber? weight;

  /// Adds the layer's motion to the pose below it, or null to replace the
  /// pose. See [AnimationClip.additive].
  final AnimationAdditive? additive;
}

/// Stacks layers on a base, such as a reload on the upper body over a walk.
/// {@category Animation}
class AnimationLayersNode extends AnimationGraphNode {
  /// Stacks [layers], lowest first, on [base].
  const AnimationLayersNode(this.base, this.layers);

  /// What the layers go over. Its length and phase are the node's.
  final AnimationGraphNode base;

  /// The layers, lowest first.
  final List<AnimationLayer> layers;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) =>
      _LayersRuntime(this, site);
}

/// Adds the motion of one node to another, such as a breath over a walk.
/// {@category Animation}
class AnimationAddNode extends AnimationLayersNode {
  /// Adds [added] to [base], measured from [reference] and scaled by
  /// [weight].
  AnimationAddNode(
    AnimationGraphNode base,
    AnimationGraphNode added, {
    AnimationNumber? weight,
    AnimationAdditive reference = const AnimationAdditive(),
  }) : super(base, [
         AnimationLayer(added, weight: weight, additive: reference),
       ]);
}

/// [site] for a node stacked over the layers up to [below].
@internal
AnimationGraphSite siteAbove(
  AnimationGraphSite site,
  int below, {
  AnimationMask? mask,
  AnimationAdditive? additive,
}) => AnimationGraphSite(
  site.host,
  layer: below + 1,
  mask: site.mask == null || mask == null
      ? mask ?? site.mask
      : site.mask! & mask,
  additive: additive ?? site.additive,
);

class _LayersRuntime extends AnimationNodeRuntime {
  _LayersRuntime(this.node, AnimationGraphSite site)
    : base = node.base.build(site) {
    var top = base.topLayer;
    for (final layer in node.layers) {
      final built = layer.node.build(
        siteAbove(site, top, mask: layer.mask, additive: layer.additive),
      );
      layers.add(built);
      top = built.topLayer;
    }
    topLayer = top;
  }

  final AnimationLayersNode node;
  final AnimationNodeRuntime base;
  final List<AnimationNodeRuntime> layers = [];

  @override
  late final int topLayer;

  @override
  double get length => base.length;

  @override
  double get phase => base.phase;

  @override
  void start(double phase) {
    base.start(phase);
    for (final layer in layers) {
      layer.start(0);
    }
  }

  double _weightOf(int i) =>
      clampDouble(node.layers[i].weight?.value ?? 1, 0, 1);

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) {
    base.update(deltaSeconds, weight, speed: speed, reports: reports);
    for (var i = 0; i < layers.length; i++) {
      layers[i].update(
        deltaSeconds,
        weight * _weightOf(i),
        speed: speed,
        reports: reports,
      );
    }
  }

  @override
  void stop() {
    base.stop();
    for (final layer in layers) {
      layer.stop();
    }
  }

  @override
  Map<String, Object?> describe() => {
    'kind': 'layers',
    'base': base.describe(),
    'layers': [
      for (var i = 0; i < layers.length; i++)
        {
          'weight': _weightOf(i),
          if (node.layers[i].additive != null) 'additive': true,
          'node': layers[i].describe(),
        },
    ],
  };
}

/// Plays something once over a base when a trigger fires, such as a wave or
/// a hit, and hands the pose back.
/// {@category Animation}
class AnimationOneShotNode extends AnimationGraphNode {
  /// Plays [shot] over [base] each time [trigger] fires.
  const AnimationOneShotNode(
    this.base,
    this.shot, {
    required this.trigger,
    this.cancel,
    this.fadeIn = 0.1,
    this.fadeOut = 0.2,
    this.mask,
    this.additive,
    this.onFinished,
  });

  /// What plays all along.
  final AnimationGraphNode base;

  /// What plays once.
  final AnimationGraphNode shot;

  /// Starts the shot. Fired again while it plays, it starts over, fading
  /// out of the one before.
  final AnimationTrigger trigger;

  /// Ends the shot early, fading it out, when it fires.
  final AnimationTrigger? cancel;

  /// The seconds the shot takes to come in.
  final double fadeIn;

  /// The seconds the shot takes to leave, which end as it does.
  final double fadeOut;

  /// What the shot drives and how strongly, or null for everything.
  final AnimationMask? mask;

  /// Adds the shot to the pose below it, or null to replace the pose.
  final AnimationAdditive? additive;

  /// Called when a shot has played to its end, and not when it was
  /// cancelled or started over.
  final void Function()? onFinished;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) =>
      _OneShotRuntime(this, site);
}

class _Shot {
  _Shot(this.runtime);

  final AnimationNodeRuntime runtime;
  double weight = 0;
  double played = 0;

  // How fast it leaves once told to, in weight a second. Zero until then.
  double leaving = 0;
}

class _OneShotRuntime extends AnimationNodeRuntime {
  _OneShotRuntime(this.node, this.site) : base = node.base.build(site) {
    idle.add(_buildShot());
  }

  final AnimationOneShotNode node;
  final AnimationGraphSite site;
  final AnimationNodeRuntime base;
  final List<_Shot> shots = [];

  // Shots that have left, ready to play again.
  final List<AnimationNodeRuntime> idle = [];

  AnimationNodeRuntime _buildShot() => node.shot.build(
    siteAbove(site, base.topLayer, mask: node.mask, additive: node.additive),
  );

  @override
  int get topLayer => math.max(
    base.topLayer,
    idle.isEmpty ? shots.first.runtime.topLayer : idle.first.topLayer,
  );

  @override
  double get length => base.length;

  @override
  double get phase => base.phase;

  @override
  void start(double phase) => base.start(phase);

  static double _rate(double seconds) =>
      seconds <= 0 ? double.infinity : 1 / seconds;

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) {
    base.update(deltaSeconds, weight, speed: speed, reports: reports);
    if (node.cancel?.take() ?? false) {
      for (final shot in shots) {
        shot.leaving = math.max(shot.leaving, _rate(node.fadeOut));
      }
    }
    if (node.trigger.take()) {
      // Two at once, this one and the one it takes over from.
      while (shots.length > 1) {
        _end(shots.first);
      }
      for (final shot in shots) {
        shot.leaving = math.max(shot.leaving, _rate(node.fadeIn));
      }
      final runtime = idle.isEmpty ? _buildShot() : idle.removeLast();
      runtime.start(0);
      shots.add(_Shot(runtime));
    }
    for (final shot in [...shots]) {
      final length = shot.runtime.length;
      shot.played += deltaSeconds * speed;
      final left = length - shot.played;
      if (shot.leaving > 0) {
        shot.weight -= deltaSeconds * shot.leaving;
      } else {
        shot.weight = math.min(
          1,
          shot.weight + deltaSeconds * _rate(node.fadeIn),
        );
        if (left < node.fadeOut) {
          shot.weight = math.min(shot.weight, left / node.fadeOut);
        }
      }
      // A rate without end times no time at all says nothing.
      if (shot.weight.isNaN) shot.weight = shot.leaving > 0 ? 0 : 1;
      if (shot.weight <= 0 && (shot.leaving > 0 || left <= 0)) {
        final finished = shot.leaving == 0;
        _end(shot);
        if (finished) node.onFinished?.call();
        continue;
      }
      shot.runtime.update(
        deltaSeconds,
        weight * shot.weight,
        speed: speed,
        reports: reports,
      );
    }
  }

  void _end(_Shot shot) {
    shot.runtime.stop();
    shots.remove(shot);
    idle.add(shot.runtime);
  }

  @override
  void stop() {
    base.stop();
    [...shots].forEach(_end);
  }

  @override
  Map<String, Object?> describe() => {
    'kind': 'oneShot',
    'trigger': node.trigger.name,
    'base': base.describe(),
    'shots': [
      for (final shot in shots)
        {'weight': shot.weight, 'node': shot.runtime.describe()},
    ],
  };
}
