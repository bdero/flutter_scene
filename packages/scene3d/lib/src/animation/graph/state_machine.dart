/// The state machine node of an animation graph.
library;

import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';

import 'graph.dart';
import 'parameters.dart';

/// One state of an [AnimationStateMachineNode].
/// {@category Animation}
class AnimationGraphState {
  /// A state called [name] that plays [node], or holds the rest pose
  /// without one.
  const AnimationGraphState(this.name, [this.node]);

  /// What transitions call the state.
  final String name;

  /// What the state plays. A whole tree, or another state machine.
  final AnimationGraphNode? node;
}

/// A way from one state to another.
/// {@category Animation}
class AnimationGraphTransition {
  /// Goes from [from], or from any state without one, to [to] once every
  /// condition in [when] holds.
  const AnimationGraphTransition({
    this.from,
    required this.to,
    this.when = const [],
    this.duration = 0.2,
    this.sync = false,
    this.curve,
    this.interruptible = true,
    this.priority = 0,
  });

  /// The state to leave, or null for any.
  final String? from;

  /// The state to enter.
  final String to;

  /// What must hold, all of it. Give two transitions for one or the other.
  final List<AnimationCondition> when;

  /// The seconds the poses cross-fade over.
  final double duration;

  /// Whether the new state starts at the phase the old one is in, and not
  /// at its beginning.
  final bool sync;

  /// Shapes the cross-fade, taking and giving 0 to 1, or null for a
  /// straight one.
  final double Function(double t)? curve;

  /// Whether another transition may be taken before this one's cross-fade
  /// is done.
  final bool interruptible;

  /// Which goes first when several could, the lowest. Equal ones go in the
  /// order they were given.
  final int priority;
}

/// Plays one state at a time and cross-fades to another when a transition's
/// conditions hold.
///
/// The state a transition goes to is the current one from the start of the
/// cross-fade, so its own transitions count at once. One taken before the
/// last cross-fade is done fades from the mix the character is in.
///
/// An update may take several transitions, so a chain whose conditions
/// already hold is gone through at once. It ends at a state with nowhere to
/// go or one the update has been in, or after [maxTransitionsPerUpdate].
/// {@category Animation}
class AnimationStateMachineNode extends AnimationGraphNode {
  /// Starts in the state named [initial], or the first of [states].
  const AnimationStateMachineNode({
    required this.states,
    this.transitions = const [],
    this.initial,
    this.name = '',
  });

  /// The states.
  final List<AnimationGraphState> states;

  /// The ways between them.
  final List<AnimationGraphTransition> transitions;

  /// The state to start in, or null for the first.
  final String? initial;

  /// What tells this machine from others in the same graph.
  final String name;

  /// The most transitions one update takes. A longer chain carries on in
  /// the next update.
  static const int maxTransitionsPerUpdate = 8;

  @internal
  @override
  AnimationNodeRuntime build(AnimationGraphSite site) =>
      _MachineRuntime(this, site);
}

// A state being played, the current one or one on its way out.
class _Playing {
  _Playing(this.state, this.runtime, this.transition, this.duration);

  final AnimationGraphState state;
  final AnimationNodeRuntime? runtime;

  // How it was entered. Null for the first state and a direct jump.
  final AnimationGraphTransition? transition;
  final double duration;
  double faded = 0;
  double weight = 0;
  double seconds = 0;
  final AnimationStateProgress progress = AnimationStateProgress();

  // How much of what came before it this state has taken over.
  double get share {
    if (faded >= duration) return 1;
    final t = faded / duration;
    return clampDouble(transition?.curve?.call(t) ?? t, 0, 1);
  }
}

class _MachineRuntime extends AnimationNodeRuntime implements AnimationMachine {
  _MachineRuntime(this.node, this.site) : transitions = [...node.transitions] {
    // Stable, so equal priorities keep the order they were given in.
    for (var i = 1; i < transitions.length; i++) {
      final transition = transitions[i];
      var at = i;
      while (at > 0 && transitions[at - 1].priority > transition.priority) {
        transitions[at] = transitions[at - 1];
        at--;
      }
      transitions[at] = transition;
    }
    topLayer = node.states.fold(site.layer, (top, state) {
      final runtime = state.node?.build(site);
      if (runtime == null) return top;
      (idle[state] ??= []).add(runtime);
      return math.max(top, runtime.topLayer);
    });
  }

  // The most states that play at once. A machine told to change its mind
  // again drops the oldest, which by then weighs little.
  static const int _maxPlaying = 4;

  final AnimationStateMachineNode node;
  final AnimationGraphSite site;
  final List<AnimationGraphTransition> transitions;

  // The states playing, the current one last.
  final List<_Playing> playing = [];

  // What plays each state, when it is not playing. A state entered again on
  // its way out gets a second one, so the first finishes its fade.
  final Map<AnimationGraphState, List<AnimationNodeRuntime>> idle = {};

  String? _lastFrom;
  String _lastWhy = '';
  double _sinceLast = 0;

  @override
  late final int topLayer;

  @override
  String get name => node.name;

  @override
  String? get state => playing.isEmpty ? null : playing.last.state.name;

  @override
  double get length => playing.isEmpty ? 0 : playing.last.runtime?.length ?? 0;

  @override
  double get phase => playing.isEmpty ? 0 : playing.last.runtime?.phase ?? 0;

  AnimationGraphState? _stateNamed(String name) {
    for (final state in node.states) {
      if (state.name == name) return state;
    }
    return null;
  }

  @override
  void start(double phase) {
    stop();
    if (node.states.isEmpty) return;
    final initial = node.initial;
    final state = initial == null ? node.states.first : _stateNamed(initial);
    if (state == null) {
      debugPrint('AnimationStateMachineNode: no state named "$initial"');
      return;
    }
    _enter(state, null, 0, phase: phase, why: 'start');
  }

  void _enter(
    AnimationGraphState state,
    AnimationGraphTransition? transition,
    double duration, {
    required double phase,
    required String why,
  }) {
    final from = this.state;
    final free = idle[state];
    final runtime = free == null || free.isEmpty
        ? state.node?.build(site)
        : free.removeLast();
    runtime?.start(phase);
    playing.add(_Playing(state, runtime, transition, duration));
    if (playing.length > _maxPlaying) _leave(1);
    _lastFrom = from;
    _lastWhy = why;
    _sinceLast = 0;
    site.host.onState(this, from, state.name);
  }

  // Lets go of the oldest [count] states.
  void _leave(int count) {
    for (final left in playing.take(count)) {
      final runtime = left.runtime;
      if (runtime == null) continue;
      runtime.stop();
      (idle[left.state] ??= []).add(runtime);
    }
    playing.removeRange(0, count);
  }

  @override
  bool goTo(String to, double duration) {
    final state = _stateNamed(to);
    if (state == null) return false;
    _enter(state, null, duration, phase: 0, why: 'goTo');
    return true;
  }

  bool get _busy {
    final current = playing.last;
    return current.faded < current.duration &&
        !(current.transition?.interruptible ?? true);
  }

  // Takes the first transition out of the current state whose conditions
  // hold, leaving alone those into a state this update has been in.
  bool _takeOne(Set<String> entered) {
    final current = playing.last;
    if (_busy) return false;
    for (final transition in transitions) {
      final from = transition.from;
      if (from != null && from != current.state.name) continue;
      if (entered.contains(transition.to)) continue;
      if (!transition.when.every((c) => c.holds(current.progress))) continue;
      final to = _stateNamed(transition.to);
      if (to == null) {
        debugPrint(
          'AnimationStateMachineNode: no state named "${transition.to}"',
        );
        continue;
      }
      for (final condition in transition.when) {
        condition.trigger?.take();
      }
      _enter(
        to,
        transition,
        transition.duration,
        phase: transition.sync ? current.runtime?.phase ?? 0 : 0,
        why: transition.when.map((condition) => condition.label).join(', '),
      );
      entered.add(to.name);
      return true;
    }
    return false;
  }

  @override
  void update(
    double deltaSeconds,
    double weight, {
    required double speed,
    required bool reports,
  }) {
    if (playing.isEmpty) return;
    final entered = {playing.last.state.name};
    for (
      var taken = 0;
      taken < AnimationStateMachineNode.maxTransitionsPerUpdate &&
          _takeOne(entered);
      taken++
    ) {}
    _sinceLast += deltaSeconds;

    // The newest state takes its share, the one before its share of what is
    // left, and so on down.
    var left = 1.0;
    for (var i = playing.length - 1; i >= 0; i--) {
      final one = playing[i];
      one.faded += deltaSeconds;
      one.weight = (i == 0 ? 1 : one.share) * left;
      left -= one.weight;
    }
    var gone = 0;
    while (gone < playing.length - 1 && playing[gone].weight <= 0) {
      gone++;
    }
    _leave(gone);
    for (final one in playing) {
      final runtime = one.runtime;
      runtime?.update(
        deltaSeconds,
        weight * one.weight,
        speed: speed,
        reports: reports,
      );
      final length = runtime?.length ?? 0;
      final passed = deltaSeconds * speed.abs();
      one.seconds += passed;
      // A state that takes no time has always played through.
      one.progress
        ..before = one.progress.passes
        ..passes = length > 0
            ? one.progress.passes + passed / length
            : double.infinity;
    }
  }

  @override
  void stop() => _leave(playing.length);

  @override
  Map<String, Object?> describe() => {
    'kind': 'machine',
    if (name.isNotEmpty) 'name': name,
    'state': state,
    'playing': [
      for (final one in playing.reversed)
        {
          'state': one.state.name,
          'weight': one.weight,
          'seconds': one.seconds,
          if (one.progress.passes.isFinite) 'passes': one.progress.passes,
          if (one.runtime case final runtime?) 'node': runtime.describe(),
        },
    ],
    if (playing.isNotEmpty) ...{
      'last': {'from': _lastFrom, 'why': _lastWhy, 'secondsAgo': _sinceLast},
      // Why it is where it is, which is what one asks of a character that
      // will not move on.
      'next': [
        for (final transition in transitions)
          if ((transition.from ?? state) == state && transition.to != state)
            {
              'to': transition.to,
              if (_busy) 'waitsForFade': true,
              'when': {
                for (final condition in transition.when)
                  condition.label: condition.holds(playing.last.progress),
              },
            },
      ],
    },
  };
}
