import 'dart:async';

import 'package:scene_core/src/base/foundation.dart';

import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/animation/graph/graph.dart';
import 'package:scene3d/src/animation/graph/parameters.dart';
import 'package:scene3d/src/components/animation_player_component.dart'
    show AnimationPlayerEvent;
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/node.dart';

/// A state entered by a state machine, reported on
/// [AnimationGraphComponent.stateChanges].
/// {@category Animation}
class AnimationStateChange {
  /// Creates a state change record.
  const AnimationStateChange(this.from, this.to, {this.machine = ''});

  /// The state left (null on the initial entry).
  final String? from;

  /// The state entered.
  final String to;

  /// The name of the machine it happened in, empty for one without a name.
  final String machine;
}

/// Plays an [AnimationGraph] on the owning node's subtree.
///
/// Add it to the root of a character, where the names its animations use are
/// found, and set the graph's parameters. The component ticks the graph
/// whether or not the character is in view. It blends with other animation
/// sources by [layer] and [weight], as an `AnimationPlayerComponent` does.
/// {@category Animation}
class AnimationGraphComponent extends Component
    implements AnimationSource, AnimationGraphHost {
  /// Plays [graph], from the moment the node is in a scene unless
  /// [autostart] is false.
  AnimationGraphComponent(
    AnimationGraph graph, {
    this.autostart = true,
    this.layer = 0,
    this.weight = 1,
  }) : _graph = graph;

  // TODO(animation-graph-resource): a scene file carries only state machines
  // whose states are single clips. Grow its states into trees this can build,
  // and give the modifier components codecs, so a graph is authored as data.
  AnimationGraph _graph;

  /// The graph. Setting another, or the same one after changing its
  /// [AnimationGraph.root], builds it again and starts over.
  AnimationGraph get graph => _graph;
  set graph(AnimationGraph value) {
    _graph = value;
    if (!isAttached || !isMounted) return;
    _unbuild();
    if (autostart) start();
  }

  /// The player whose clips the graph weighs.
  @override
  final AnimationPlayer player = AnimationPlayer();

  /// Whether the graph starts when the node enters a scene.
  bool autostart;

  /// The layer this graph blends on when another animation source drives
  /// the same nodes. Sources on one layer share a property by weight, and a
  /// higher layer takes it over from those below.
  int layer;

  /// Scales everything the graph contributes, from 0 to 1. Ramping it down
  /// hands its nodes to the sources on the layers below.
  double weight;

  AnimationNodeRuntime? _runtime;
  bool _running = false;

  // The machines that have started, by name, each name's latest.
  final Map<String, AnimationMachine> _machines = {};

  @override
  AnimationPlayer get animationPlayer => player;

  @internal
  @override
  Node get animationNode => node;

  @override
  int get animationLayer => layer;

  @override
  double get animationWeight => weight;

  @internal
  @override
  Node get bindRoot => node;

  /// Whether the graph is playing.
  bool get running => _running;

  /// Starts the graph over from its beginning.
  void start() {
    if (!isAttached) return;
    _machines.clear();
    final runtime = _runtime ??= _graph.root?.build(AnimationGraphSite(this));
    if (runtime == null) return;
    if (_running) runtime.stop();
    runtime.start(0);
    _running = true;
    node.internalRenderScene?.notifySceneMutated();
  }

  /// Stops the graph and lets go of the nodes it drives.
  void stop() {
    _runtime?.stop();
    _running = false;
  }

  /// The state the graph's first machine is in, or null without one. That is
  /// the outermost machine when one holds others.
  String? get state => _machines.values.firstOrNull?.state;

  /// The state the machine named [machine] is in, or null when it is not
  /// playing.
  String? stateOf(String machine) => _machines[machine]?.state;

  /// Takes the machine named [machine], or the graph's first, straight to
  /// the state [to], whatever its transitions say, cross-fading over
  /// [duration] seconds.
  void goTo(String to, {double duration = 0.2, String? machine}) {
    final found = machine == null
        ? _machines.values.firstOrNull
        : _machines[machine];
    if (found == null || !found.goTo(to, duration)) {
      debugPrint('$runtimeType: no state named "$to"');
    }
  }

  final StreamController<AnimationStateChange> _changes =
      StreamController.broadcast();

  /// The states every machine in the graph enters, the first one included.
  ///
  /// The stream delivers after the update that entered them and before the
  /// next one.
  Stream<AnimationStateChange> get stateChanges => _changes.stream;

  final StreamController<AnimationPlayerEvent> _events =
      StreamController.broadcast();

  /// Events from the clips the graph plays, under the rules of
  /// [AnimationClip.addEventListener].
  ///
  /// Of the poses a blend space mixes, only the heaviest reports, so a walk
  /// and a run in step give one footstep and not two. Everything else with
  /// any weight does, a state on its way out included, and each event says
  /// how much its clip weighed.
  Stream<AnimationPlayerEvent> get events => _events.stream;

  @internal
  @override
  void onMarker(
    Animation animation,
    AnimationEventMarker marker,
    double weight,
  ) {
    _events.add(AnimationPlayerEvent(animation.name, marker, weight: weight));
  }

  @internal
  @override
  void onState(AnimationMachine machine, String? from, String to) {
    _machines[machine.name] = machine;
    _changes.add(AnimationStateChange(from, to, machine: machine.name));
  }

  // A running graph reads its parameters every tick, so a view that draws
  // only when something changes keeps drawing under one.
  @override
  bool get requiresContinuousTick => enabled && _running;

  @override
  void onMount() {
    node.internalRenderScene?.ensureAnimationResolver().register(this);
    if (autostart) start();
  }

  @override
  void onUnmount() {
    player.resolver?.unregister(this);
    _unbuild();
  }

  // Back to rest, so whatever binds next takes that for the rest pose.
  void _unbuild() {
    _runtime = null;
    _running = false;
    _machines.clear();
    player
      ..restoreRestPose()
      ..clear();
  }

  void _step(double deltaSeconds) {
    if (_running) {
      _runtime!.update(deltaSeconds, 1, speed: 1, reports: true);
    }
    for (final parameter in _graph.parameters) {
      if (parameter is AnimationTrigger) parameter.endUpdate(deltaSeconds);
    }
    player.advance(deltaSeconds);
  }

  bool _wasDriving = false;

  // Whether there is a pose to give. The update after the last weight leaves
  // still has one, which puts the nodes back at rest.
  bool get _poses {
    final driving = player.hasWeight;
    final poses = driving || _wasDriving;
    _wasDriving = driving;
    return poses;
  }

  @override
  void update(double deltaSeconds) {
    if (player.isResolved) return;
    _step(deltaSeconds);
    if (_poses) player.update(0);
  }

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!enabled || !isMounted || !isLoaded) return false;
    _step(deltaSeconds);
    return _poses;
  }

  /// What the graph is doing this moment, as JSON.
  ///
  /// Every parameter with its value, and the tree with the weight and phase
  /// of each part. A state machine says which state it is in, what brought
  /// it there, and for each way out which conditions hold, which answers
  /// why a character is stuck.
  Map<String, Object?> describe() => {
    'running': _running,
    'parameters': {
      for (final parameter in _graph.parameters)
        parameter.name: parameter.shown,
    },
    if (_runtime case final runtime?) 'root': runtime.describe(),
  };

  @override
  Map<String, Object?> describeAnimation() => {'kind': 'graph', ...describe()};

  @override
  void onDetach() {
    _changes.close();
    _events.close();
  }
}
