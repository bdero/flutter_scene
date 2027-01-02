import 'dart:async';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene/scene.dart' show LocalId;

import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/components/animation_player_component.dart'
    show AnimationPlayerEvent;
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/node.dart';

/// A state entered by an [AnimationStateMachineComponent], reported on
/// [AnimationStateMachineComponent.stateChanges].
/// {@category Animation}
class AnimationStateChange {
  /// Creates a state change record.
  const AnimationStateChange(this.from, this.to);

  /// The state left (null on the initial entry).
  final String? from;

  /// The state entered.
  final String to;
}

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
/// transitions); this component evaluates it every tick and drives an
/// internal [AnimationPlayer], so no sibling player component is needed.
/// Drive it with [setBool], [setNumber], and [fire]; jump directly with
/// [requestState]. Evaluation is deterministic: transitions out of the
/// current state (any-state included) are tested in priority order, all
/// conditions AND, the first satisfied transition fires, the trigger that
/// fired it is consumed, and every trigger clears at the end of the tick
/// either way (nothing latches).
///
/// One update may take several transitions, so a chain of states whose
/// conditions already hold resolves in the update that started it instead
/// of one state a frame. The chain ends at the first state with nothing to
/// fire, at a state the update has already entered (which keeps two states
/// that point at each other from spinning), or after
/// [maxTransitionsPerUpdate].
/// {@category Animation}
class AnimationStateMachineComponent extends Component
    implements AnimationSource {
  /// Creates a machine component, optionally with code-supplied data.
  AnimationStateMachineComponent({
    List<MachineStateRuntime> states = const [],
    List<MachineTransitionRuntime> transitions = const [],
    Map<String, double> numberParameters = const {},
    Map<String, bool> boolParameters = const {},
    Set<String> triggerParameters = const {},
    this.defaultState = '',
    this.autostart = true,
  }) : _states = List.of(states),
       _transitions = List.of(transitions),
       _numbers = Map.of(numberParameters),
       _bools = Map.of(boolParameters),
       _triggers = Set.of(triggerParameters);

  List<MachineStateRuntime> _states;
  List<MachineTransitionRuntime> _transitions;
  Map<String, double> _numbers;
  Map<String, bool> _bools;
  Set<String> _triggers;
  final Set<String> _fired = {};

  /// The internal player driving the blend.
  final AnimationPlayer player = AnimationPlayer();

  /// The state entered on mount (the first state when empty).
  String defaultState;

  /// Whether the machine enters [defaultState] on mount.
  bool autostart;

  /// The layer this machine blends on when another animation source drives
  /// the same nodes. Sources on one layer share a property by weight, and a
  /// higher layer takes it over from those below.
  int layer = 0;

  /// Scales the weight of every state's clip, from 0 to 1. Ramping it down
  /// hands this machine's nodes to the sources on the layers below.
  double weight = 1;

  @override
  AnimationPlayer get animationPlayer => player;

  @override
  int get animationLayer => layer;

  @override
  double get animationWeight => weight;

  /// The source machine resource id, for serialization. Null without one.
  LocalId? sourceMachineId;

  String? _current;
  final Map<String, AnimationClip> _clips = {};
  final Map<String, Animation> _animationsByState = {};
  final Map<AnimationClip, double> _fadeTargets = {};
  double _fadeRate = 0;

  final StreamController<AnimationStateChange> _changes =
      StreamController.broadcast();

  /// State entries, including the initial one.
  Stream<AnimationStateChange> get stateChanges => _changes.stream;

  final StreamController<AnimationPlayerEvent> _events =
      StreamController.broadcast();

  /// Timeline events from the states' clips, under the rules of
  /// [AnimationClip.addEventListener].
  ///
  /// The stream delivers after the update that crossed the marker. A state
  /// that is fading out keeps reporting until its weight reaches zero, each
  /// event carrying its [AnimationPlayerEvent.weight].
  Stream<AnimationPlayerEvent> get events => _events.stream;

  /// The current state name, or null before the machine starts.
  String? get state => _current;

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
    _transitions = List.of(transitions);
    _numbers = {
      ...numberParameters,
      for (final e in _numbers.entries)
        if (numberParameters.containsKey(e.key)) e.key: e.value,
    };
    _bools = {
      ...boolParameters,
      for (final e in _bools.entries)
        if (boolParameters.containsKey(e.key)) e.key: e.value,
    };
    _triggers = Set.of(triggerParameters);
    this.defaultState = defaultState;
    _current = null;
    if (isAttached && isMounted) _start();
  }

  /// Sets a bool parameter.
  void setBool(String name, bool value) {
    if (!_bools.containsKey(name)) {
      debugPrint('AnimationStateMachine: no bool parameter "$name"');
      return;
    }
    _bools[name] = value;
  }

  /// Sets a number parameter.
  void setNumber(String name, double value) {
    if (!_numbers.containsKey(name)) {
      debugPrint('AnimationStateMachine: no number parameter "$name"');
      return;
    }
    _numbers[name] = value;
  }

  /// Fires a trigger parameter. Consumed by the first transition it fires;
  /// cleared at the end of the tick regardless.
  void fire(String name) {
    if (!_triggers.contains(name)) {
      debugPrint('AnimationStateMachine: no trigger parameter "$name"');
      return;
    }
    _fired.add(name);
  }

  /// The current value of a bool or number parameter (null when unknown).
  Object? parameter(String name) => _bools[name] ?? _numbers[name];

  // A running machine tests its transitions every tick, so a view that
  // draws only when something changes keeps drawing under one.
  @override
  bool get requiresContinuousTick => enabled && _current != null;

  /// Jumps directly to [name] with an optional crossfade, ignoring
  /// transitions.
  void requestState(String name, {double duration = 0}) {
    _enter(name, duration: duration, switchMode: MachineSwitchMode.immediate);
  }

  @override
  void onMount() {
    _bindClips();
    node.internalRenderScene?.ensureAnimationResolver().register(this);
    if (autostart) _start();
  }

  @override
  void onUnmount() {
    player.resolver?.unregister(this);
  }

  void _start() {
    _bindClips();
    final name = defaultState.isNotEmpty
        ? defaultState
        : (_states.isEmpty ? '' : _states.first.name);
    if (name.isNotEmpty) _enter(name, duration: 0);
  }

  void _bindClips() {
    if (!isAttached) return;
    _fadeTargets.clear();
    for (final clip in _clips.values) {
      player.removeClip(clip);
    }
    _clips.clear();
    _animationsByState.clear();
    for (final state in _states) {
      final animation = state.animation;
      if (animation == null) continue;
      final clip = player.createAnimationClip(animation, node);
      clip.loop = true;
      clip.weight = 0;
      clip.addEventListener(
        (marker) => _events.add(
          AnimationPlayerEvent(animation.name, marker, weight: clip.weight),
        ),
      );
      _clips[state.name] = clip;
      _animationsByState[state.name] = animation;
    }
  }

  MachineStateRuntime? _stateNamed(String name) {
    for (final state in _states) {
      if (state.name == name) return state;
    }
    return null;
  }

  void _enter(
    String name, {
    required double duration,
    MachineSwitchMode switchMode = MachineSwitchMode.immediate,
  }) {
    final target = _stateNamed(name);
    if (target == null) {
      debugPrint('AnimationStateMachine: no state named "$name"');
      return;
    }
    final from = _current;
    final sourceClip = from == null ? null : _clips[from];
    final targetClip = _clips[name];
    if (targetClip != null) {
      var start = 0.0;
      if (switchMode == MachineSwitchMode.sync &&
          sourceClip != null &&
          from != null) {
        final sourceLength = _animationsByState[from]?.endTime ?? 0.0;
        final targetLength = _animationsByState[name]?.endTime ?? 0.0;
        final phase = sourceLength <= 0
            ? 0.0
            : sourceClip.playbackTime / sourceLength;
        start = phase * targetLength;
      }
      targetClip.seek(start);
      targetClip.playbackTimeScale = target.speed;
      targetClip.play();
      if (duration <= 0) {
        _fadeTargets.clear();
        for (final entry in _clips.entries) {
          final clip = entry.value;
          if (identical(clip, targetClip)) {
            clip.weight = 1;
          } else {
            clip.weight = 0;
            clip.pause();
          }
        }
      } else {
        _fadeRate = 1 / duration;
        _fadeTargets[targetClip] = 1;
        for (final entry in _clips.entries) {
          final clip = entry.value;
          if (!identical(clip, targetClip) &&
              (clip.playing || clip.weight > 0)) {
            _fadeTargets[clip] = 0;
          }
        }
      }
    }
    _current = name;
    _changes.add(AnimationStateChange(from, name));
  }

  /// The most transitions one update takes. A longer chain carries on in the
  /// next update.
  static const int maxTransitionsPerUpdate = 8;

  bool _holds(MachineConditionRuntime condition) {
    if (_triggers.contains(condition.param)) {
      return _fired.contains(condition.param);
    }
    final boolValue = _bools[condition.param];
    if (boolValue != null) {
      final expected = condition.value;
      if (expected is! bool) return false;
      return condition.op == 'ne'
          ? boolValue != expected
          : boolValue == expected;
    }
    final number = _numbers[condition.param];
    if (number != null) {
      final expected = condition.value;
      if (expected is! num) return false;
      final rhs = expected.toDouble();
      return switch (condition.op) {
        'eq' => number == rhs,
        'ne' => number != rhs,
        'gt' => number > rhs,
        'lt' => number < rhs,
        'ge' => number >= rhs,
        'le' => number <= rhs,
        _ => false,
      };
    }
    return false;
  }

  void _evaluate() {
    final start = _current;
    if (start != null) {
      final entered = <String>{start};
      for (var taken = 0; taken < maxTransitionsPerUpdate; taken++) {
        if (!_takeTransition(entered)) break;
        entered.add(_current!);
      }
    }
    _fired.clear();
  }

  // Fires the first satisfied transition out of the current state, skipping
  // any into a state in [entered]. Returns whether one fired.
  bool _takeTransition(Set<String> entered) {
    final current = _current;
    if (current == null) return false;
    final candidates = [
      for (final transition in _transitions)
        if ((transition.from == current || transition.from == '*') &&
            !entered.contains(transition.to))
          transition,
    ]..sort((a, b) => a.priority.compareTo(b.priority));

    final sourceClip = _clips[current];
    for (final transition in candidates) {
      if (!transition.conditions.every(_holds)) continue;
      if (sourceClip != null &&
          (transition.exitTime != null ||
              transition.switchMode == MachineSwitchMode.atEnd)) {
        final length = _animationsByState[current]?.endTime ?? 0.0;
        final normalized = length <= 0 ? 1.0 : sourceClip.playbackTime / length;
        final gate = transition.switchMode == MachineSwitchMode.atEnd
            ? 0.995
            : transition.exitTime!;
        if (normalized < gate && sourceClip.playing) continue;
      }
      // Consume the triggers this transition used before entering.
      for (final condition in transition.conditions) {
        _fired.remove(condition.param);
      }
      _enter(
        transition.to,
        duration: transition.duration,
        switchMode: transition.switchMode,
      );
      // A state the machine has no data for leaves the current one in place.
      return _current == transition.to;
    }
    return false;
  }

  @override
  void update(double deltaSeconds) {
    if (player.isResolved) return;
    _step(deltaSeconds);
    player.update(deltaSeconds);
  }

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!enabled || !isMounted || !isLoaded) return false;
    _step(deltaSeconds);
    player.advance(deltaSeconds);
    return true;
  }

  @override
  Node get animationNode => node;

  @override
  Map<String, Object?> describeAnimation() => {
    'kind': 'machine',
    'state': _current,
    'clips': player.describeClips(),
  };

  // Takes this update's transitions and runs the fades.
  void _step(double deltaSeconds) {
    _evaluate();
    if (_fadeTargets.isNotEmpty) {
      final step = deltaSeconds * _fadeRate;
      final done = <AnimationClip>[];
      for (final entry in _fadeTargets.entries) {
        final clip = entry.key;
        final target = entry.value;
        final next = target > clip.weight
            ? (clip.weight + step).clamp(0.0, target)
            : (clip.weight - step).clamp(target, 1.0);
        clip.weight = next;
        if (next == target) {
          if (target == 0) clip.pause();
          done.add(clip);
        }
      }
      done.forEach(_fadeTargets.remove);
    }
  }

  @override
  void onDetach() {
    _changes.close();
    _events.close();
  }
}
