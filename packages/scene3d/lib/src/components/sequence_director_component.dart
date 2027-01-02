import 'dart:async';
import 'dart:math' as math;

import 'package:scene/scene.dart'
    show LocalId, SequenceMarkerKind, SequenceSkipPolicy;
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/animation/sequence.dart';
import 'package:scene3d/src/animation/sequence_clock.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/components/animation_state_machine_component.dart'
    show MachineConditionRuntime;
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/node.dart';

/// What a [SequenceDirectorComponent] does when its playhead reaches the
/// end of a sequence.
/// {@category Animation}
enum SequenceEndBehavior {
  /// Stays on the last frame, still driving its nodes, until
  /// [SequenceDirectorComponent.stop].
  hold,

  /// Lets go of its nodes, which return to what else drives them.
  release,

  /// Starts over.
  loop,
}

/// What a [SequenceEvent] reports.
/// {@category Animation}
enum SequenceEventKind {
  /// The playhead crossed an event marker.
  marker,

  /// The playhead stopped at a hold marker and waits for
  /// [SequenceDirectorComponent.resume].
  hold,

  /// The playhead reached the end. Not sent each time a loop comes round.
  finished,
}

/// Something that happened on a [SequenceDirectorComponent]'s timeline.
/// {@category Animation}
class SequenceEvent {
  /// Creates an event.
  const SequenceEvent({
    required this.sequence,
    required this.kind,
    required this.name,
    required this.time,
    this.payload,
  });

  /// The name of the sequence playing.
  final String sequence;

  /// What happened.
  final SequenceEventKind kind;

  /// The marker's name, empty for [SequenceEventKind.finished].
  final String name;

  /// Where on the timeline it happened, in seconds.
  final double time;

  /// The marker's payload.
  final String? payload;
}

/// Plays sequences, timelines that place keys, clips, other sequences,
/// camera cuts and markers together.
///
/// A sequence names roles, and each role is bound to a node when the
/// sequence plays, the node the document names unless [play] or [bindRole]
/// gives another. So one sequence plays on any cast.
///
/// The director is an animation source like `AnimationPlayerComponent`, on
/// [layer] 100 by default, above players and state machines. While it plays
/// it takes the properties it drives over from them, and [play] and [stop]
/// with a fade hand them over and back gradually.
///
/// Two things that drive the same property of one node, a sequence's own
/// keys and a clip it places, share it by weight as clips in a player do.
///
/// Every track is a function of the time alone, so [seek] poses the scene
/// at any instant and a sequence can be scrubbed, skipped and captured
/// frame by frame. Markers are the exception by design. They only notify,
/// hold the playhead until [resume], or branch it to another marker.
/// {@category Animation}
class SequenceDirectorComponent extends Component implements AnimationSource {
  /// Creates a director, optionally with code-supplied [sequences].
  SequenceDirectorComponent({
    List<Sequence> sequences = const [],
    this.autoplay = '',
    this.speed = 1.0,
    this.endBehavior = SequenceEndBehavior.hold,
    SequenceClock? clock,
    this.clockSmoothing = 0,
  }) : _sequences = List.of(sequences),
       _clock = clock;

  final List<Sequence> _sequences;

  /// The internal player blending what the playing sequence drives.
  final AnimationPlayer player = AnimationPlayer();

  /// The name of the sequence to play on mount, empty for none.
  String autoplay;

  /// Playback speed, a multiplier on the frame delta.
  double speed;

  /// What happens when the playhead reaches the end.
  SequenceEndBehavior endBehavior;

  SequenceClock? _clock;

  /// What moves the playhead, or null for time.
  ///
  /// With a clock the playhead goes wherever the clock is, forward and back,
  /// from the moment a sequence is played. [speed], [pause] and the
  /// sequence's holds and branches do not apply. Event markers still fire,
  /// each time the playhead passes one going forward.
  SequenceClock? get clock => _clock;
  set clock(SequenceClock? value) {
    if (identical(_clock, value)) return;
    if (isMounted) _clock?.removeListener(_notifyMutated);
    _clock = value;
    if (isMounted) value?.addListener(_notifyMutated);
    _notifyMutated();
  }

  /// The seconds the playhead takes to cover most of the way to where its
  /// [clock] has gone, or 0 to follow at once. A tenth of a second takes the
  /// steps out of a mouse wheel.
  double clockSmoothing;

  /// The layer this director blends on against other animation sources. At
  /// 100 it sits above players and state machines, which default to 0.
  int layer = 100;

  /// Scales everything the director contributes, from 0 to 1.
  double weight = 1;

  // The fade [play] and [stop] run, multiplied into [weight].
  double _fade = 1;
  double _fadeTarget = 1;
  double _fadeRate = 0;

  @override
  AnimationPlayer get animationPlayer => player;

  @internal
  @override
  Node get animationNode => node;

  @override
  int get animationLayer => layer;

  @override
  double get animationWeight => weight * _fade;

  /// The sequence resources this director was built from, for writing the
  /// scene back out.
  @internal
  List<LocalId> sourceSequenceIds = [];

  /// The sequences this director can play.
  List<Sequence> get sequences => List.unmodifiable(_sequences);

  /// Replaces the sequences. Whatever was playing stops.
  void setSequences(List<Sequence> sequences) {
    _reset();
    _sequences
      ..clear()
      ..addAll(sequences);
    if (isMounted && autoplay.isNotEmpty) play(autoplay);
  }

  /// What did not bind the last time a sequence started, by sequence name.
  /// A role with no node, or a track that found no target under its role.
  final Map<String, List<String>> bindingDiagnostics = {};

  final StreamController<SequenceEvent> _events =
      StreamController<SequenceEvent>.broadcast();

  /// Markers crossed, holds reached and sequences finished. The stream
  /// delivers after the update that moved the playhead and before the next
  /// one, so a listener may call [play], [resume] or [stop] freely.
  ///
  /// A marker fires when the playhead moves onto or over it while playing.
  /// [seek] crosses nothing and fires nothing, and a marker the seek lands
  /// on fires on the next step. [skipTo] and [skipToEnd] fire what they jump
  /// over according to each marker's skip policy.
  Stream<SequenceEvent> get events => _events.stream;

  final Map<String, Node> _roleOverrides = {};
  final Map<String, double> _numbers = {};
  final Map<String, bool> _bools = {};
  final Set<String> _fired = {};

  _Bound? _bound;
  double _time = 0;
  bool _playing = false;
  String? _heldAt;
  // The index of the next marker the playhead has yet to reach.
  int _cursor = 0;
  // One more pose is owed after letting go, to hand the nodes back.
  bool _handBack = false;
  bool _clearPlayer = false;
  Camera? _savedCamera;
  bool _holdsCamera = false;

  /// The sequence playing or paused, or null when the director is idle.
  Sequence? get current => _bound?.sequence;

  /// The playhead, in seconds from the start of [current].
  double get time => _time;

  /// The playhead in frames of [current]'s grid, fractional between frames.
  double get frame => _time * (current?.framesPerSecond ?? 60);

  /// Whether the playhead is moving.
  bool get playing => _playing && _heldAt == null;

  /// The hold marker the playhead is stopped at, or null.
  String? get heldAt => _heldAt;

  @override
  bool get requiresContinuousTick =>
      (_clock == null ? playing : _followsClock) ||
      _fade != _fadeTarget ||
      _handBack ||
      _clearPlayer;

  // Where the clock has the playhead.
  double _clockTime(Sequence sequence) =>
      clampDouble(_clock!.progress, 0, 1) * sequence.duration;

  // Whether the playhead has yet to reach its clock.
  bool get _followsClock {
    final bound = _bound;
    return bound != null && _time != _clockTime(bound.sequence);
  }

  /// Plays the sequence named [name] from its start.
  ///
  /// [roles] binds roles to nodes for this play, over the document's own
  /// bindings and [bindRole]. With [fadeDuration] the director takes its
  /// nodes over gradually from whatever else drives them.
  void play(
    String name, {
    double fadeDuration = 0,
    Map<String, Node> roles = const {},
  }) {
    Sequence? sequence;
    for (final candidate in _sequences) {
      if (candidate.name == name) sequence = candidate;
    }
    if (sequence == null) {
      debugPrint('SequenceDirectorComponent: no sequence named "$name"');
      return;
    }
    _reset();
    _numbers
      ..clear()
      ..addAll(sequence.numberParameters);
    _bools
      ..clear()
      ..addAll(sequence.boolParameters);
    _fired.clear();
    bindingDiagnostics.remove(name);
    final problems = <String>[];
    _bound = _bind(sequence, '', {..._roleOverrides, ...roles}, problems, 0);
    if (problems.isNotEmpty) {
      bindingDiagnostics[name] = problems;
      debugPrint(
        'SequenceDirectorComponent: sequence "$name" has '
        '${problems.length} unbound part(s): ${problems.take(3).join('; ')}'
        '${problems.length > 3 ? '; ...' : ''}',
      );
    }
    _time = 0;
    _cursor = 0;
    _heldAt = null;
    _playing = true;
    _fadeTarget = 1;
    _fade = fadeDuration > 0 ? 0 : 1;
    _fadeRate = fadeDuration > 0 ? 1 / fadeDuration : 0;
    _notifyMutated();
  }

  /// Stops the playhead where it is. The director keeps driving its nodes.
  void pause() => _playing = false;

  /// Starts the playhead again, after [pause] or from a hold marker.
  void resume() {
    if (_bound == null) return;
    _heldAt = null;
    _playing = true;
    _notifyMutated();
  }

  /// Moves the playhead to [seconds] and poses the scene there on the next
  /// tick. Fires no marker.
  void seek(double seconds) {
    final bound = _bound;
    if (bound == null) return;
    _time = seconds.clamp(0.0, bound.sequence.duration);
    _heldAt = null;
    _cursor = _firstPointAt(bound.sequence, _time);
    _notifyMutated();
  }

  /// [seek] to a frame of [current]'s grid.
  void seekFrame(num frame) => seek(frame / (current?.framesPerSecond ?? 60));

  /// Jumps the playhead forward to [seconds], firing the event markers it
  /// passes as each one's skip policy says. Holds and branches on the way
  /// are passed by.
  void skipTo(double seconds) {
    final bound = _bound;
    if (bound == null) return;
    final sequence = bound.sequence;
    final target = seconds.clamp(_time, sequence.duration);
    final passed = <SequencePoint>[];
    while (_cursor < sequence.points.length &&
        sequence.points[_cursor].time <= target) {
      final point = sequence.points[_cursor++];
      if (point.kind == SequenceMarkerKind.event) passed.add(point);
    }
    for (var i = 0; i < passed.length; i++) {
      final point = passed[i];
      switch (point.skip) {
        case SequenceSkipPolicy.none:
          continue;
        case SequenceSkipPolicy.fireLast:
          final later = passed
              .skip(i + 1)
              .any((other) => other.name == point.name);
          if (later) continue;
        case SequenceSkipPolicy.fireAll:
          break;
      }
      _emit(sequence, SequenceEventKind.marker, point);
    }
    _time = target;
    _heldAt = null;
    if (_time >= sequence.duration) _finish(sequence);
    _notifyMutated();
  }

  /// [skipTo] the end of the sequence.
  void skipToEnd() => skipTo(current?.duration ?? 0);

  /// Stops the sequence and lets go of its nodes, over [fadeDuration]
  /// seconds when given.
  void stop({double fadeDuration = 0}) {
    if (_bound == null) return;
    if (fadeDuration <= 0) {
      _release();
      return;
    }
    _fadeTarget = 0;
    _fadeRate = 1 / fadeDuration;
    _notifyMutated();
  }

  /// Poses the scene [seconds] into the sequence named [name] at once,
  /// without playing it and whether or not this component is enabled, the
  /// way an editor scrubs a timeline. Returns false when the director holds
  /// no such sequence. [endPose] puts the scene back.
  bool poseAt(String name, double seconds) {
    if (current?.name != name) {
      play(name);
      if (current?.name != name) return false;
    }
    _playing = false;
    seek(seconds);
    final bound = _bound!;
    final cameras = <CameraComponent>[];
    _evaluate(bound, _time, 1, cameras);
    _applyCamera(cameras.isEmpty ? null : cameras.last);
    player.update(0);
    return true;
  }

  /// Ends a [poseAt], returning every node it drove to rest.
  void endPose() => _reset();

  /// Binds [role] to [node] for every later [play], or back to the
  /// document's own binding with null.
  void bindRole(String role, Node? node) {
    if (node == null) {
      _roleOverrides.remove(role);
    } else {
      _roleOverrides[role] = node;
    }
  }

  /// Sets a bool parameter a branch marker tests.
  void setBool(String name, bool value) {
    if (!_bools.containsKey(name)) {
      debugPrint('SequenceDirectorComponent: no bool parameter "$name"');
      return;
    }
    _bools[name] = value;
  }

  /// Sets a number parameter a branch marker tests.
  void setNumber(String name, double value) {
    if (!_numbers.containsKey(name)) {
      debugPrint('SequenceDirectorComponent: no number parameter "$name"');
      return;
    }
    _numbers[name] = value;
  }

  /// Fires a trigger parameter, which holds until a branch takes it.
  void fire(String name) {
    if (!(current?.triggerParameters.contains(name) ?? false)) {
      debugPrint('SequenceDirectorComponent: no trigger parameter "$name"');
      return;
    }
    _fired.add(name);
  }

  @override
  void onMount() {
    node.internalRenderScene?.ensureAnimationResolver().register(this);
    _clock?.addListener(_notifyMutated);
    if (autoplay.isNotEmpty && _bound == null) play(autoplay);
  }

  @override
  void onUnmount() {
    _restoreCamera();
    _clock?.removeListener(_notifyMutated);
    player.resolver?.unregister(this);
  }

  @override
  void update(double deltaSeconds) {
    if (player.isResolved) return;
    if (_step(deltaSeconds)) player.update(0);
  }

  @override
  bool advanceAnimation(double deltaSeconds) {
    if (!enabled || !isMounted || !isLoaded) return false;
    return _step(deltaSeconds);
  }

  @override
  Map<String, Object?> describeAnimation() => {
    'kind': 'sequence',
    if (current case final sequence?) ...{
      'sequence': sequence.name,
      'time': _time,
      'duration': sequence.duration,
      'playing': playing,
      if (_heldAt != null) 'heldAt': _heldAt,
      'clips': player.describeClips(),
    },
  };

  // Moves the playhead, sets every clip to where the sequence has it, and
  // reports whether the player has a pose to give.
  bool _step(double deltaSeconds) {
    if (_clearPlayer) {
      _clearPlayer = false;
      player.clear();
    }
    final bound = _bound;
    if (bound == null) {
      if (!_handBack) return false;
      // Every weight is zero, so this pose is the nodes handed back.
      _handBack = false;
      _clearPlayer = true;
      return true;
    }
    if (_fade != _fadeTarget) {
      final step = deltaSeconds * _fadeRate;
      _fade = _fadeTarget > _fade
          ? math.min(_fadeTarget, _fade + step)
          : math.max(_fadeTarget, _fade - step);
      if (_fade == 0 && _fadeTarget == 0) {
        _release();
        return _step(0);
      }
    }
    if (_clock != null) {
      _follow(bound.sequence, deltaSeconds);
    } else if (_playing && _heldAt == null) {
      _advance(bound.sequence, deltaSeconds);
    }
    final stillBound = _bound;
    if (stillBound == null) return _step(0);
    final cameras = <CameraComponent>[];
    _evaluate(stillBound, _time, 1, cameras);
    _applyCamera(cameras.isEmpty ? null : cameras.last);
    return true;
  }

  // Takes the playhead to its clock, firing the events it passes on the way
  // forward.
  void _follow(Sequence sequence, double deltaSeconds) {
    final target = _clockTime(sequence);
    final before = _time;
    var next = target;
    if (clockSmoothing > 0) {
      next += (before - target) * math.exp(-deltaSeconds / clockSmoothing);
      // Close enough to stop, and let a view that waits for a change rest.
      if ((next - target).abs() <= sequence.duration * 1e-4) next = target;
    }
    _time = next;
    if (next < before) {
      _cursor = _firstPointAt(sequence, next);
      // A marker the playhead backs onto fires when it is passed again.
      return;
    }
    while (_cursor < sequence.points.length &&
        sequence.points[_cursor].time <= next) {
      final point = sequence.points[_cursor++];
      if (point.kind == SequenceMarkerKind.event) {
        _emit(sequence, SequenceEventKind.marker, point);
      }
    }
  }

  /// The most branches one step follows before giving up for the frame,
  /// which stops two markers that branch to each other from spinning.
  static const int maxBranchesPerUpdate = 8;

  void _advance(Sequence sequence, double deltaSeconds) {
    var remaining = deltaSeconds * speed;
    if (remaining <= 0) return;
    var branches = 0;
    while (true) {
      final target = _time + remaining;
      if (_cursor >= sequence.points.length ||
          sequence.points[_cursor].time > target) {
        _time = target;
        break;
      }
      final point = sequence.points[_cursor++];
      remaining -= math.max(0.0, point.time - _time);
      _time = point.time;
      switch (point.kind) {
        case SequenceMarkerKind.event:
          _emit(sequence, SequenceEventKind.marker, point);
        case SequenceMarkerKind.hold:
          _heldAt = point.name;
          _emit(sequence, SequenceEventKind.hold, point);
          return;
        case SequenceMarkerKind.branch:
          if (!point.conditions.every(_holds)) continue;
          for (final condition in point.conditions) {
            _fired.remove(condition.param);
          }
          final to = _pointNamed(sequence, point.target);
          if (to == null) continue;
          if (++branches > maxBranchesPerUpdate) return;
          _time = to.time;
          _cursor = _firstPointAt(sequence, _time);
      }
    }
    if (_time < sequence.duration) return;
    if (endBehavior == SequenceEndBehavior.loop && sequence.duration > 0) {
      _time = _time % sequence.duration;
      _cursor = _firstPointAt(sequence, 0);
      // Markers the wrapped playhead already passed this step.
      while (_cursor < sequence.points.length &&
          sequence.points[_cursor].time <= _time) {
        final point = sequence.points[_cursor++];
        if (point.kind == SequenceMarkerKind.event) {
          _emit(sequence, SequenceEventKind.marker, point);
        }
      }
      return;
    }
    _time = sequence.duration;
    _finish(sequence);
  }

  void _finish(Sequence sequence) {
    if (!_playing) return;
    _playing = false;
    _events.add(
      SequenceEvent(
        sequence: sequence.name,
        kind: SequenceEventKind.finished,
        name: '',
        time: _time,
      ),
    );
    if (endBehavior == SequenceEndBehavior.release) _release();
  }

  void _emit(Sequence sequence, SequenceEventKind kind, SequencePoint point) {
    _events.add(
      SequenceEvent(
        sequence: sequence.name,
        kind: kind,
        name: point.name,
        time: point.time,
        payload: point.payload,
      ),
    );
  }

  static SequencePoint? _pointNamed(Sequence sequence, String? name) {
    for (final point in sequence.points) {
      if (point.name == name) return point;
    }
    return null;
  }

  // The first marker at or after [time], which a playhead placed there has
  // yet to fire.
  static int _firstPointAt(Sequence sequence, double time) {
    var index = 0;
    while (index < sequence.points.length &&
        sequence.points[index].time < time) {
      index++;
    }
    return index;
  }

  bool _holds(MachineConditionRuntime condition) {
    if (current?.triggerParameters.contains(condition.param) ?? false) {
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
    if (number == null) return false;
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

  /// The deepest a sequence placed in a sequence is followed.
  static const int maxNesting = 8;

  // Makes the engine clips [sequence] needs, bound under each role's node.
  //
  // TODO(sequence-physics-ownership): a node with a rigid body or a
  // character controller is still simulated while a sequence drives it. Make
  // its body kinematic for as long as the director holds it.
  // TODO(sequence-clip-events): the event markers inside a placed clip do
  // not fire, since the director seeks a clip and never advances it. Fire
  // them from the span of source time each step covers.
  _Bound _bind(
    Sequence sequence,
    String prefix,
    Map<String, Node> overrides,
    List<String> problems,
    int depth,
  ) {
    final bound = _Bound(sequence);
    final nodes = <String, Node>{};
    for (final actor in sequence.actors) {
      final node = actor.isDirector
          ? this.node
          : overrides[actor.name] ?? actor.node;
      if (node == null) {
        problems.add('role "${actor.name}" is not bound to a node');
      } else {
        nodes[actor.name] = node;
      }
    }

    AnimationClip clipFor(Animation animation, Node root, String name) {
      final clip = player.addClip(animation, root)..weight = 0;
      for (final track in clip.unresolvedTracks) {
        problems.add('$name: $track');
      }
      return clip;
    }

    for (final entry in sequence.curves.entries) {
      final root = nodes[entry.key];
      if (root == null) continue;
      bound.curves.add(
        clipFor(entry.value, root, '${prefix}keys of ${entry.key}'),
      );
    }
    for (final lane in sequence.lanes) {
      final root = nodes[lane.role];
      for (final span in lane.spans) {
        switch (lane.kind) {
          case SequenceLaneKind.clip:
            final animation = span.animation;
            if (root == null || animation == null) continue;
            bound.clips[span] = clipFor(
              animation,
              root,
              '${prefix}block ${span.id}',
            );
          case SequenceLaneKind.sequence:
            final nested = span.sequence;
            if (nested == null) continue;
            if (depth >= maxNesting) {
              problems.add(
                'block ${span.id}: sequences are nested more than '
                '$maxNesting deep',
              );
              continue;
            }
            // A nested role plays on the node the same role has here.
            bound.nested[span] = _bind(
              nested,
              '$prefix${span.id}/',
              {...overrides, ...nodes},
              problems,
              depth + 1,
            );
          case SequenceLaneKind.camera:
            final camera = root?.getComponent<CameraComponent>();
            if (camera == null) {
              if (root != null) {
                problems.add(
                  'block ${span.id}: role "${lane.role}" has no '
                  'camera',
                );
              }
              continue;
            }
            bound.cameras[span] = camera;
          case SequenceLaneKind.component:
            final type = span.component;
            if (root == null || type == null) continue;
            final driven = sequence.componentResolver?.call(root, type);
            if (driven == null) {
              problems.add(
                'block ${span.id}: role "${lane.role}" has no "$type" '
                'component a sequence can drive',
              );
              continue;
            }
            bound.driven[span] = driven;
          case SequenceLaneKind.other:
            // TODO(sequence-media): play sound and footage blocks.
            break;
        }
      }
    }
    return bound;
  }

  // Sets every clip of [bound] to where its sequence has it at [time],
  // scaled by [scale], and collects the cameras whose blocks hold [time],
  // the last of them the one to show.
  void _evaluate(
    _Bound bound,
    double time,
    double scale,
    List<CameraComponent> cameras,
  ) {
    final sequence = bound.sequence;
    for (final clip in bound.curves) {
      clip
        ..seek(time)
        ..weight = scale;
    }
    // A block that ends with the sequence still holds its last instant.
    bool holds(SequenceSpan span) =>
        time >= span.start &&
        (time < span.end ||
            (time >= sequence.duration && span.end >= sequence.duration));

    for (final entry in bound.clips.entries) {
      final span = entry.key;
      final clip = entry.value;
      if (!holds(span)) {
        clip.weight = 0;
        continue;
      }
      final local = math.min(time - span.start, span.duration);
      final source = span.sourceTimeAt(local, span.animation!.endTime);
      if (source == null) {
        clip.weight = 0;
        continue;
      }
      clip
        ..seek(source)
        ..weight = span.weightAt(local) * scale;
    }
    for (final entry in bound.nested.entries) {
      final span = entry.key;
      final nested = entry.value;
      final local = math.min(time - span.start, span.duration);
      final source = holds(span)
          ? span.sourceTimeAt(local, nested.sequence.duration)
          : null;
      // TODO(sequence-nested-markers): a nested sequence's markers do not
      // fire. Map them onto this timeline when the sequence is compiled.
      _evaluate(
        nested,
        source ?? 0,
        source == null ? 0 : span.weightAt(local) * scale,
        source == null ? [] : cameras,
      );
    }
    if (scale <= 0) return;
    for (final entry in bound.driven.entries) {
      final span = entry.key;
      if (!holds(span)) continue;
      final local = math.min(time - span.start, span.duration);
      final source =
          span.remap?.evaluate(local) ??
          span.sourceOffset + local * span.timeScale;
      entry.value.evaluateSequenceTime(source, span.weightAt(local) * scale);
    }
    // TODO(sequence-camera-blend): two camera blocks that overlap cut to the
    // later one. Blend the two views over the overlap.
    for (final entry in bound.cameras.entries) {
      if (holds(entry.key)) cameras.add(entry.value);
    }
  }

  void _applyCamera(CameraComponent? camera) {
    final renderScene = isAttached ? node.internalRenderScene : null;
    if (renderScene == null) return;
    if (camera == null) {
      _restoreCamera();
      return;
    }
    if (!_holdsCamera) {
      _savedCamera = renderScene.cameraOverride;
      _holdsCamera = true;
    }
    final view = camera.toCamera();
    if (!identical(renderScene.cameraOverride, view)) {
      renderScene.cameraOverride = view;
    }
  }

  // Gives the view back to whatever had it before the first camera block.
  void _restoreCamera() {
    if (!_holdsCamera) return;
    _holdsCamera = false;
    final renderScene = isAttached ? node.internalRenderScene : null;
    renderScene?.cameraOverride = _savedCamera;
    _savedCamera = null;
  }

  // Drops whatever is bound and puts the nodes it drove back at rest, so a
  // sequence about to bind captures rest and not a pose.
  void _reset() {
    _bound = null;
    _playing = false;
    _heldAt = null;
    _fade = 1;
    _fadeTarget = 1;
    _handBack = false;
    _clearPlayer = false;
    _restoreCamera();
    player
      ..restoreRestPose()
      ..clear();
  }

  // Lets go of the playing sequence. The clips stay bound at no weight for
  // one more tick, in which the resolver hands the nodes to whatever else
  // drives them, or to rest.
  void _release() {
    final bound = _bound;
    if (bound == null) return;
    _bound = null;
    _playing = false;
    _heldAt = null;
    _fade = 1;
    _fadeTarget = 1;
    _restoreCamera();
    _zero(bound);
    _handBack = true;
    _notifyMutated();
  }

  void _zero(_Bound bound) {
    for (final clip in bound.curves) {
      clip.weight = 0;
    }
    for (final clip in bound.clips.values) {
      clip.weight = 0;
    }
    bound.nested.values.forEach(_zero);
  }

  void _notifyMutated() {
    if (isAttached) node.internalRenderScene?.notifySceneMutated();
  }

  @override
  void onDetach() {
    _events.close();
  }
}

// The engine clips of one playing sequence.
class _Bound {
  _Bound(this.sequence);

  final Sequence sequence;
  final List<AnimationClip> curves = [];
  final Map<SequenceSpan, AnimationClip> clips = {};
  final Map<SequenceSpan, _Bound> nested = {};
  final Map<SequenceSpan, SequenceTimeDriven> driven = {};
  final Map<SequenceSpan, CameraComponent> cameras = {};
}
