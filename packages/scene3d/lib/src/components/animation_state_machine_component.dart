import 'package:scene/scene.dart' show LocalId;
import 'package:scene_core/src/base/foundation.dart';

import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/animation/graph/graph.dart';
import 'package:scene3d/src/animation/graph/parameters.dart';
import 'package:scene3d/src/animation/graph/state_machine.dart';
import 'package:scene3d/src/components/animation_graph_component.dart';

export 'package:scene3d/src/components/animation_graph_component.dart'
    show AnimationStateChange;

/// One runtime state of a machine: a named clip playback.
/// {@category Animation}
class MachineStateRuntime {
  /// Creates a runtime state.
  const MachineStateRuntime(this.name, {this.animation, this.speed = 1.0});

  /// The state name.
  final String name;

  /// The clip this state plays (null for an empty state).
  final Animation? animation;

  /// Playback speed within this state.
  final double speed;
}

/// How a fired transition starts its destination clip.
/// {@category Animation}
enum MachineSwitchMode {
  /// From its beginning.
  immediate,

  /// Phase-matched to the source clip's normalized time.
  sync,

  /// The transition waits until the source clip reaches its end.
  atEnd,
}

/// One runtime condition: a comparison against a parameter. A condition on
/// a trigger holds when the trigger fired this tick.
/// {@category Animation}
class MachineConditionRuntime {
  /// Creates a runtime condition.
  const MachineConditionRuntime(this.param, this.op, this.value);

  /// The parameter name.
  final String param;

  /// The comparison: `eq`, `ne`, `gt`, `lt`, `ge`, or `le`.
  final String op;

  /// The right-hand value (a bool or a double).
  final Object value;
}

/// One runtime transition.
/// {@category Animation}
class MachineTransitionRuntime {
  /// Creates a runtime transition.
  const MachineTransitionRuntime({
    required this.from,
    required this.to,
    this.conditions = const [],
    this.duration = 0.25,
    this.switchMode = MachineSwitchMode.immediate,
    this.exitTime,
    this.priority = 0,
  });

  /// The source state name, or `*` for any state.
  final String from;

  /// The destination state name.
  final String to;

  /// The ANDed conditions.
  final List<MachineConditionRuntime> conditions;

  /// Crossfade length in seconds.
  final double duration;

  /// How the destination starts.
  final MachineSwitchMode switchMode;

  /// The earliest normalized source time a satisfied transition fires at.
  final double? exitTime;

  /// Evaluation order (lower first).
  final int priority;
}

/// Evaluates an animation state machine over the owning node's subtree.
///
/// The machine is plain data (typed parameters, clip states, declarative
/// transitions), the kind a scene document carries. It is played as an
/// [AnimationGraph] of one [AnimationStateMachineNode], so it follows the
/// same rules as one written in code, which can also blend, layer and nest.
///
/// Drive it with [setBool], [setNumber], and [fire]; jump directly with
/// [requestState]. Transitions out of the current state (any-state
/// included) are tested in priority order, all conditions AND, the first
/// satisfied transition fires, the trigger that fired it is consumed, and
/// every trigger clears at the end of the tick either way (nothing
/// latches).
/// {@category Animation}
class AnimationStateMachineComponent extends AnimationGraphComponent {
  /// Creates a machine component, optionally with code-supplied data.
  AnimationStateMachineComponent({
    List<MachineStateRuntime> states = const [],
    List<MachineTransitionRuntime> transitions = const [],
    Map<String, double> numberParameters = const {},
    Map<String, bool> boolParameters = const {},
    Set<String> triggerParameters = const {},
    String defaultState = '',
    super.autostart,
  }) : _states = List.of(states),
       _defaultState = defaultState,
       super(
         _graphOf(
           states,
           transitions,
           numberParameters,
           boolParameters,
           triggerParameters,
           defaultState,
         ),
       );

  List<MachineStateRuntime> _states;

  /// The state entered on mount (the first state when empty).
  String get defaultState => _defaultState;
  String _defaultState;

  /// The source machine resource id, for serialization. Null without one.
  LocalId? sourceMachineId;

  /// The machine's states.
  List<MachineStateRuntime> get states => List.unmodifiable(_states);

  /// Replaces the machine data (rebinding when mounted). Parameter values
  /// carry over where the names survive.
  void setMachine({
    required List<MachineStateRuntime> states,
    required List<MachineTransitionRuntime> transitions,
    Map<String, double> numberParameters = const {},
    Map<String, bool> boolParameters = const {},
    Set<String> triggerParameters = const {},
    String defaultState = '',
  }) {
    _states = List.of(states);
    _defaultState = defaultState;
    graph = _graphOf(
      states,
      transitions,
      {
        for (final MapEntry(key: name, :value) in numberParameters.entries)
          name: switch (parameter(name)) {
            final double kept => kept,
            _ => value,
          },
      },
      {
        for (final MapEntry(key: name, :value) in boolParameters.entries)
          name: switch (parameter(name)) {
            final bool kept => kept,
            _ => value,
          },
      },
      triggerParameters,
      defaultState,
    );
    if (isAttached && isMounted && !running) start();
  }

  static AnimationGraph _graphOf(
    List<MachineStateRuntime> states,
    List<MachineTransitionRuntime> transitions,
    Map<String, double> numbers,
    Map<String, bool> bools,
    Set<String> triggers,
    String defaultState,
  ) {
    final graph = AnimationGraph();
    triggers.forEach(graph.trigger);
    for (final MapEntry(key: name, :value) in bools.entries) {
      if (graph.parameter(name) == null) graph.boolean(name, value: value);
    }
    for (final MapEntry(key: name, :value) in numbers.entries) {
      if (graph.parameter(name) == null) graph.number(name, value: value);
    }
    graph.root = AnimationStateMachineNode(
      initial: defaultState.isEmpty ? null : defaultState,
      states: [
        for (final state in states)
          AnimationGraphState(state.name, switch (state.animation) {
            final animation? => AnimationClipNode(
              animation,
              speed: state.speed,
            ),
            null => null,
          }),
      ],
      transitions: [
        for (final transition in transitions)
          AnimationGraphTransition(
            from: transition.from == '*' ? null : transition.from,
            to: transition.to,
            duration: transition.duration,
            sync: transition.switchMode == MachineSwitchMode.sync,
            priority: transition.priority,
            when: [
              for (final condition in transition.conditions)
                _conditionOf(graph, condition),
              if (transition.switchMode == MachineSwitchMode.atEnd)
                _late(0.995)
              else if (transition.exitTime case final exitTime?)
                _late(exitTime),
            ],
          ),
      ],
    );
    return graph;
  }

  // Holds from [phase] to the end of each pass of the state's clip, and as
  // one pass turns into the next, which a long step may leap to.
  static AnimationCondition _late(double phase) =>
      AnimationCondition.progress('past $phase', (progress) {
        final passes = progress.passes;
        if (passes.isInfinite) return true;
        return passes - passes.floor() >= phase ||
            passes.floor() > progress.before.floor();
      });

  static AnimationCondition _conditionOf(
    AnimationGraph graph,
    MachineConditionRuntime condition,
  ) => switch ((graph.parameter(condition.param), condition.value)) {
    (final AnimationTrigger trigger, _) => trigger.fired,
    (final AnimationBoolean flag, final bool value) =>
      (condition.op == 'ne') == value ? flag.isFalse : flag.isTrue,
    (final AnimationNumber number, final num value) => switch (condition.op) {
      'eq' => number.equals(value),
      'ne' => number.notEquals(value),
      'gt' => number > value,
      'lt' => number < value,
      'ge' => number >= value,
      'le' => number <= value,
      _ => _never(condition),
    },
    _ => _never(condition),
  };

  // For a condition on a parameter the machine does not have.
  static AnimationCondition _never(MachineConditionRuntime condition) =>
      AnimationCondition.when(
        '${condition.param} ${condition.op} ${condition.value}?',
        () => false,
      );

  /// Sets a bool parameter.
  void setBool(String name, bool value) {
    final found = graph.parameter(name);
    if (found is AnimationBoolean) {
      found.value = value;
    } else {
      debugPrint('AnimationStateMachine: no bool parameter "$name"');
    }
  }

  /// Sets a number parameter.
  void setNumber(String name, double value) {
    final found = graph.parameter(name);
    if (found is AnimationNumber) {
      found.value = value;
    } else {
      debugPrint('AnimationStateMachine: no number parameter "$name"');
    }
  }

  /// Fires a trigger parameter. Consumed by the first transition it fires;
  /// cleared at the end of the tick regardless.
  void fire(String name) {
    final found = graph.parameter(name);
    if (found is AnimationTrigger) {
      found.fire();
    } else {
      debugPrint('AnimationStateMachine: no trigger parameter "$name"');
    }
  }

  /// The current value of a bool or number parameter (null when unknown).
  Object? parameter(String name) => switch (graph.parameter(name)) {
    AnimationBoolean(:final value) => value,
    AnimationNumber(:final value) => value,
    _ => null,
  };

  /// Jumps directly to [name] with an optional crossfade, ignoring
  /// transitions.
  void requestState(String name, {double duration = 0}) =>
      goTo(name, duration: duration);

  /// The most transitions one update takes. A longer chain carries on in the
  /// next update.
  static const int maxTransitionsPerUpdate =
      AnimationStateMachineNode.maxTransitionsPerUpdate;

  @override
  Map<String, Object?> describeAnimation() => {
    ...super.describeAnimation(),
    'kind': 'machine',
  };
}
