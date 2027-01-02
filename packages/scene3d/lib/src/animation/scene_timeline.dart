/// Sequences written in code.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene/scene.dart' show SequenceBlockLoop, SequenceMarkerKind;
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene3d/src/animation.dart';
import 'package:scene3d/src/animation/sequence.dart';
import 'package:scene3d/src/math_extensions.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene_path.dart';
import 'package:vector_math/vector_math.dart';

/// Shapes the way from one value to the next, taking and giving 0 to 1.
///
/// Any function will do. In Flutter that is the `transform` of a `Curve`.
/// {@category Animation}
typedef TimelineEase = double Function(double t);

/// Ready-made [TimelineEase]s.
/// {@category Animation}
abstract final class TimelineEases {
  /// At one speed.
  static double linear(double t) => t;

  /// Starts and stops gently.
  static double smooth(double t) => t * t * (3 - 2 * t);

  /// Starts gently.
  static double easeIn(double t) => t * t * t;

  /// Stops gently.
  static double easeOut(double t) => 1 - easeIn(1 - t);

  /// Stays on the value before until the next one is reached.
  static double hold(double t) => t < 1 ? 0 : 1;
}

/// A choreography of cameras, nodes, clips and values over time, written in
/// code.
///
/// Times are in seconds, or in whatever the sequence is measured in when a
/// [SequenceClock] moves it. [build] gives a [Sequence] for a
/// `SequenceDirectorComponent` to play, pause, seek or tie to a scroll
/// position.
///
/// ```dart
/// final timeline = SceneTimeline()
///   ..travel(camera, orbit, from: 0, to: 4, lookAt: Vector3.zero())
///   ..position(lid, {1: Vector3.zero(), 2: Vector3(0, 0.4, 0)})
///   ..clip(robot, wave, from: 2, to: 4, fade: 0.3)
///   ..number(
///     {3: 0.8, 4: 0.1},
///     get: () => paint.roughnessFactor,
///     set: (value) => paint.roughnessFactor = value,
///   )
///   ..event(4, 'revealed');
/// scene.root.addComponent(
///   SequenceDirectorComponent(
///     sequences: [timeline.build('reveal')],
///     autoplay: 'reveal',
///   ),
/// );
/// ```
///
/// One property may be given several times, as for a camera that travels one
/// path and then another. From the moment a later one starts it has the
/// property. Before the first starts and after the last ends, a property
/// keeps the nearest value it was given.
/// {@category Animation}
class SceneTimeline {
  final Map<Node, Map<AnimationProperty, _Segments>> _nodes = {};
  final List<PropertyTrack> _values = [];
  final Map<Node, List<SequenceSpan>> _clips = {};
  final Map<Node, List<SequenceSpan>> _views = {};
  final List<SequencePoint> _points = [];
  double _end = 0;

  /// When the last thing on the timeline ends.
  double get end => _end;

  void _add(Node node, AnimationProperty property, _Segment segment) {
    ((_nodes[node] ??= {})[property] ??= _Segments()).add(segment);
    _end = math.max(_end, segment.to);
  }

  /// Moves [node] through positions in its parent, each reached at the time
  /// it is keyed by. [ease] shapes the way between each two.
  void position(
    Node node,
    Map<double, Vector3> keys, {
    TimelineEase ease = TimelineEases.smooth,
  }) => _add(
    node,
    AnimationProperty.translation,
    _Keys(keys, (value) => value.storage, ease),
  );

  /// Turns [node] through rotations in its parent, the short way from each
  /// to the next.
  void rotation(
    Node node,
    Map<double, Quaternion> keys, {
    TimelineEase ease = TimelineEases.smooth,
  }) => _add(
    node,
    AnimationProperty.rotation,
    _Keys(keys, (value) => value.storage, ease, turns: true),
  );

  /// Scales [node] through scales in its parent.
  void scale(
    Node node,
    Map<double, Vector3> keys, {
    TimelineEase ease = TimelineEases.smooth,
  }) => _add(
    node,
    AnimationProperty.scale,
    _Keys(keys, (value) => value.storage, ease),
  );

  /// Takes [node] along [path] between [from] and [to], at an even speed
  /// shaped by [ease].
  ///
  /// With [lookAt] it faces that point all the way, and with [lookAlong] the
  /// point as far along that path as it is along its own. That is the way a
  /// camera faces, along its `-Z`. Set [modelFront] to turn the front of a
  /// model there. Everything is in the space of [node]'s parent.
  void travel(
    Node node,
    ScenePath path, {
    required double from,
    required double to,
    TimelineEase ease = TimelineEases.smooth,
    Vector3? lookAt,
    ScenePath? lookAlong,
    Vector3? up,
    bool modelFront = false,
  }) {
    _checkSpan(from, to);
    final along = _Travel(path, from, to, ease);
    _add(node, AnimationProperty.translation, along);
    if (lookAt == null && lookAlong == null) return;
    _add(
      node,
      AnimationProperty.rotation,
      _Aim(along, lookAt, lookAlong, up ?? Vector3(0, 1, 0), modelFront),
    );
  }

  /// Plays [animation] on [node] between [from] and [to], coming in and
  /// going out over [fade] seconds.
  ///
  /// It plays at its own speed, over and over while there is time left, or
  /// with [fit] exactly once over the whole span. Two clips on a node whose
  /// spans overlap by their fades cross-fade.
  void clip(
    Node node,
    Animation animation, {
    required double from,
    required double to,
    double fade = 0,
    bool fit = false,
    double speed = 1,
  }) {
    _checkSpan(from, to);
    final spans = _clips[node] ??= [];
    spans.add(
      SequenceSpan(
        id: '${node.name} ${animation.name} ${spans.length}',
        start: from,
        duration: to - from,
        timeScale: fit ? animation.endTime / (to - from) : speed,
        loop: fit ? SequenceBlockLoop.hold : SequenceBlockLoop.loop,
        fadeIn: fade,
        fadeOut: fade,
        animation: animation,
      ),
    );
    _end = math.max(_end, to);
  }

  /// Shows the scene through the camera on [camera], a node with a
  /// `CameraComponent`, between [from] and [to].
  ///
  /// A scene with one camera needs none of this. Use it to cut between
  /// several.
  void view(Node camera, {required double from, required double to}) {
    _checkSpan(from, to);
    final spans = _views[camera] ??= [];
    spans.add(
      SequenceSpan(
        id: 'view ${camera.name} ${spans.length}',
        start: from,
        duration: to - from,
      ),
    );
    _end = math.max(_end, to);
  }

  void _value<T>(
    Map<double, T> keys,
    TrackValueKind kind,
    List<double> Function(T value) floats,
    T Function(Float64List floats) read,
    T Function() get,
    void Function(T value) set,
    TimelineEase ease,
  ) {
    final segment = _Keys(keys, floats, ease);
    _end = math.max(_end, segment.to);
    _values.add(
      PropertyTrack.driving(
        AnimationPropertyHandle.numeric(
          readRest: (out) {
            final now = floats(get());
            out.setRange(0, now.length, now);
          },
          write: (value) => set(read(value)),
        ),
        // Each is its own, whatever it reaches.
        property: 'value ${_values.length}',
        kind: kind,
        evaluator: SampledEvaluator(segment, segment.to),
      ),
    );
  }

  /// Takes any number through [keys], such as a roughness, a light's
  /// intensity or a field of view.
  ///
  /// [get] is read once, when the sequence starts, for the value to give
  /// back when it is stopped.
  void number(
    Map<double, double> keys, {
    required double Function() get,
    required void Function(double value) set,
    TimelineEase ease = TimelineEases.smooth,
  }) => _value(
    keys,
    TrackValueKind.scalar,
    (value) => [value],
    (floats) => floats[0],
    get,
    set,
    ease,
  );

  /// Takes a vector through [keys], as [number] does a number.
  void vector(
    Map<double, Vector3> keys, {
    required Vector3 Function() get,
    required void Function(Vector3 value) set,
    TimelineEase ease = TimelineEases.smooth,
  }) => _value(
    keys,
    TrackValueKind.vec3,
    (value) => value.storage,
    (floats) => Vector3(floats[0], floats[1], floats[2]),
    get,
    set,
    ease,
  );

  /// Takes a color, such as a material's `baseColorFactor`, through [keys],
  /// as [number] does a number.
  void color(
    Map<double, Vector4> keys, {
    required Vector4 Function() get,
    required void Function(Vector4 value) set,
    TimelineEase ease = TimelineEases.smooth,
  }) => _value(
    keys,
    TrackValueKind.color,
    (value) => value.storage,
    (floats) => Vector4(floats[0], floats[1], floats[2], floats[3]),
    get,
    set,
    ease,
  );

  /// Reports [name] on `SequenceDirectorComponent.events` as the playhead
  /// passes [time].
  void event(double time, String name, {String? payload}) {
    _points.add(SequencePoint(name: name, time: time, payload: payload));
    _end = math.max(_end, time);
  }

  /// Holds the playhead at [time] until `SequenceDirectorComponent.resume`.
  /// A sequence moved by a clock goes past.
  void hold(double time, String name) {
    _points.add(
      SequencePoint(name: name, time: time, kind: SequenceMarkerKind.hold),
    );
    _end = math.max(_end, time);
  }

  static void _checkSpan(double from, double to) {
    if (!(to > from)) {
      throw ArgumentError.value(to, 'to', 'must be after from ($from)');
    }
  }

  /// The sequence [name] of everything given so far, [duration] long, or as
  /// long as it takes.
  ///
  /// Each node is a role named after it, so one played with other roles runs
  /// the same choreography on other nodes.
  Sequence build(String name, {double? duration}) {
    final actors = <SequenceActor>[];
    final curves = <String, Animation>{};
    final lanes = <SequenceLane>[];
    final names = <Node, String>{};
    String roleOf(Node node) => names[node] ??= () {
      var role = node.name.isEmpty ? 'node' : node.name;
      for (var i = 2; names.containsValue(role); i++) {
        role = '${node.name.isEmpty ? 'node' : node.name} $i';
      }
      actors.add(SequenceActor(role, node: node));
      return role;
    }();

    for (final MapEntry(key: node, value: properties) in _nodes.entries) {
      curves[roleOf(node)] = Animation(
        channels: [
          for (final MapEntry(key: property, value: segments)
              in properties.entries)
            AnimationChannel(
              bindTarget: BindKey(nodeName: '', property: property),
              resolver: segments,
            ),
        ],
      );
    }
    for (final (spans, kind) in [
      (_clips, SequenceLaneKind.clip),
      (_views, SequenceLaneKind.camera),
    ]) {
      for (final MapEntry(key: node, value: placed) in spans.entries) {
        lanes.add(
          SequenceLane(
            role: roleOf(node),
            kind: kind,
            spans: [...placed]..sort((a, b) => a.start.compareTo(b.start)),
          ),
        );
      }
    }
    if (_values.isNotEmpty) {
      actors.add(SequenceActor.director());
      curves[SequenceActor.directorName] = Animation(
        propertyTracks: [..._values],
      );
    }
    return Sequence(
      name: name,
      duration: duration ?? _end,
      actors: actors,
      curves: curves,
      lanes: lanes,
      points: [..._points],
    );
  }
}

// One thing given for one property, over a span of the timeline.
abstract class _Segment implements PoseSampler {
  double get from;
  double get to;
}

// Everything given for one property of one node.
class _Segments implements PropertyResolver {
  final List<_Segment> _segments = [];

  void add(_Segment segment) {
    var at = _segments.length;
    while (at > 0 && _segments[at - 1].from > segment.from) {
      at--;
    }
    _segments.insert(at, segment);
  }

  @override
  double getEndTime() =>
      _segments.fold(0, (end, segment) => math.max(end, segment.to));

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    var at = _segments.length - 1;
    while (at > 0 && _segments[at].from > time) {
      at--;
    }
    return _segments[at].sample(time, rest, out);
  }
}

class _Keys<T> extends _Segment {
  _Keys(
    Map<double, T> keys,
    List<double> Function(T value) floats,
    this.ease, {
    this.turns = false,
  }) {
    if (keys.isEmpty) {
      throw ArgumentError.value(keys, 'keys', 'needs at least one');
    }
    times = [...keys.keys]..sort();
    values = [
      for (final time in times) Float64List.fromList(floats(keys[time] as T)),
    ];
  }

  late final List<double> times;
  late final List<Float64List> values;
  final TimelineEase ease;
  final bool turns;

  @override
  double get from => times.first;

  @override
  double get to => times.last;

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    var next = 0;
    while (next < times.length && times[next] <= time) {
      next++;
    }
    final after = values[math.min(next, times.length - 1)];
    if (next == 0 || next == times.length) {
      out.setRange(0, after.length, after);
      return true;
    }
    final before = values[next - 1];
    final t = ease((time - times[next - 1]) / (times[next] - times[next - 1]));
    if (turns) {
      final turned = Quaternion(
        before[0],
        before[1],
        before[2],
        before[3],
      ).slerp(Quaternion(after[0], after[1], after[2], after[3]), t);
      out.setRange(0, 4, turned.storage);
      return true;
    }
    for (var i = 0; i < after.length; i++) {
      out[i] = before[i] + (after[i] - before[i]) * t;
    }
    return true;
  }
}

class _Travel extends _Segment {
  _Travel(this.path, this.from, this.to, this.ease);

  final ScenePath path;
  @override
  final double from;
  @override
  final double to;
  final TimelineEase ease;

  // How much of the way is behind it.
  double shareAt(double time) =>
      ease(clampDouble((time - from) / (to - from), 0, 1));

  // Short of the whole by a hair, since a closed path wraps its end back to
  // its start.
  Vector3 pointAt(ScenePath path, double time) => path.positionAtDistance(
    math.min(shareAt(time), path.closed ? 1 - 1e-9 : 1) * path.length,
  );

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    out.setRange(0, 3, pointAt(path, time).storage);
    return true;
  }
}

class _Aim extends _Segment {
  _Aim(this.along, this.at, this.targets, this.up, this.modelFront);

  final _Travel along;
  final Vector3? at;
  final ScenePath? targets;
  final Vector3 up;
  final bool modelFront;

  @override
  double get from => along.from;
  @override
  double get to => along.to;

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    final eye = along.pointAt(along.path, time);
    final target = at ?? along.pointAt(targets!, time);
    final way = target - eye;
    // Nowhere to face from on top of the target, or straight up at it.
    if (way.length2 < 1e-12 || way.cross(up).length2 < 1e-12) {
      out.setRange(0, 4, rest);
      return true;
    }
    final facing = Node.lookAtTransform(
      eye,
      target,
      up: up,
      modelFront: modelFront,
    );
    out.setRange(0, 4, Quaternion.fromRotation(facing.getRotation()).storage);
    return true;
  }
}
