part of '../animation.dart';

/// The value shape a [PropertyTrack] produces per frame.
enum TrackValueKind {
  /// One float (component count 1).
  scalar,

  /// Two floats.
  vec2,

  /// Three floats.
  vec3,

  /// Four floats.
  vec4,

  /// Four floats blended by slerp, not lerp.
  quaternion,

  /// Four floats (rgba, lerp-blended).
  color,

  /// A stepped opaque value (winner-takes-highest-weight across clips).
  discrete,
}

/// The number of float components [kind] carries (0 for discrete).
int trackValueComponents(TrackValueKind kind) => switch (kind) {
  TrackValueKind.scalar => 1,
  TrackValueKind.vec2 => 2,
  TrackValueKind.vec3 => 3,
  TrackValueKind.vec4 || TrackValueKind.quaternion || TrackValueKind.color => 4,
  TrackValueKind.discrete => 0,
};

/// Produces a track's value at a playback time.
sealed class PropertyTrackEvaluator {
  /// The last key time across the evaluator's curves.
  double get endTime;
}

/// Per-component scalar curves (lanes). A null lane holds the target's rest
/// value for that component.
class LanesEvaluator extends PropertyTrackEvaluator {
  /// Creates a lanes evaluator with one optional curve per component.
  LanesEvaluator(this.lanes);

  /// One entry per component; null lanes rest.
  final List<ScalarCurve?> lanes;

  @override
  double get endTime {
    var end = 0.0;
    for (final lane in lanes) {
      if (lane != null && lane.endTime > end) end = lane.endTime;
    }
    return end;
  }

  /// Evaluates into [out] (component count entries); [rest] fills null lanes.
  void evaluate(double t, Float64List out, Float64List rest) {
    for (var i = 0; i < lanes.length; i++) {
      final lane = lanes[i];
      out[i] = lane == null ? rest[i] : lane.evaluate(t, rest[i]);
    }
  }
}

/// A whole-quaternion rotation curve.
class QuaternionEvaluator extends PropertyTrackEvaluator {
  /// Creates a quaternion evaluator.
  QuaternionEvaluator(this.curve);

  /// The rotation curve.
  final RotationCurve curve;

  @override
  double get endTime => curve.endTime;
}

/// A stepped curve of opaque values.
class DiscreteEvaluator extends PropertyTrackEvaluator {
  /// Creates a discrete evaluator.
  DiscreteEvaluator(this.curve);

  /// The stepped curve.
  final DiscreteCurve curve;

  @override
  double get endTime => curve.endTime;
}

/// One arbitrary-property track of an [Animation]: a target node (by name
/// path from the bind root) plus a property path and the keyed values.
///
/// Transform and morph-weight tracks ride the dedicated channel machinery
/// ([AnimationChannel]); property tracks cover everything else (component
/// properties, node visibility).
/// {@category Animation}
class PropertyTrack {
  /// Creates a property track.
  PropertyTrack({
    required this.targetPath,
    required this.property,
    required this.kind,
    required this.evaluator,
  });

  /// The `/`-separated name path from the bind root (`''` is the bind root
  /// itself; a single segment also matches any descendant with that name).
  final String targetPath;

  /// The property path (`components.<type>.<prop>`, or `visible`).
  final String property;

  /// The value shape.
  final TrackValueKind kind;

  /// The track's keyed values.
  final PropertyTrackEvaluator evaluator;
}

/// A live handle onto one animatable property of one node, resolved by an
/// [AnimationPropertyBinder]. Numeric properties read and write through
/// component arrays; discrete properties write opaque values.
class AnimationPropertyHandle {
  /// Creates a numeric handle.
  AnimationPropertyHandle.numeric({
    required void Function(Float64List out) readRest,
    required void Function(Float64List value) write,
  }) : _readRest = readRest,
       _writeNumeric = write,
       _writeDiscrete = null;

  /// Creates a discrete handle.
  AnimationPropertyHandle.discrete({required void Function(Object value) write})
    : _readRest = null,
      _writeNumeric = null,
      _writeDiscrete = write;

  final void Function(Float64List out)? _readRest;
  final void Function(Float64List value)? _writeNumeric;
  final void Function(Object value)? _writeDiscrete;
}

/// Resolves a (node, property path) pair to a live [AnimationPropertyHandle],
/// or null when the property cannot be animated on that node. The engine
/// resolves `visible` itself; the scene realizer supplies a binder that
/// resolves component properties through the component registry.
typedef AnimationPropertyBinder =
    AnimationPropertyHandle? Function(
      Node node,
      String property,
      TrackValueKind kind,
    );

AnimationPropertyHandle? _builtinPropertyHandle(
  Node node,
  String property,
  TrackValueKind kind,
) {
  if (property == 'visible' && kind == TrackValueKind.discrete) {
    return AnimationPropertyHandle.discrete(
      write: (value) {
        if (value is bool) node.visible = value;
      },
    );
  }
  return null;
}

/// Blend state for one bound property across every contributing clip in a
/// player's update. Numeric kinds accumulate weighted deltas from the rest
/// value (matching the transform blend rules); quaternions chain slerps;
/// discrete kinds keep the highest-weight contribution.
class _PropertyBlendState {
  _PropertyBlendState(this.handle, this.kind)
    : components = trackValueComponents(kind),
      rest = Float64List(4),
      accum = Float64List(4),
      _scratch = Float64List(4) {
    if (components > 0) handle._readRest!(rest);
  }

  final AnimationPropertyHandle handle;
  final TrackValueKind kind;
  final int components;

  // Sources that drive the same property share one rest list.
  Float64List rest;
  final Float64List accum;
  final Float64List _scratch;
  final Quaternion _quat = Quaternion.identity();
  final Quaternion _quatScratch = Quaternion.identity();

  bool touched = false;
  Object? discreteValue;
  double discreteWeight = 0;

  // The summed weight of the clips driving this property this frame.
  double totalWeight = 0;

  void reset() {
    touched = false;
    totalWeight = 0;
    discreteValue = null;
    discreteWeight = 0;
    for (var i = 0; i < 4; i++) {
      accum[i] = 0;
    }
    if (kind == TrackValueKind.quaternion) {
      _quat.setValues(rest[0], rest[1], rest[2], rest[3]);
    }
  }

  void contribute(PropertyTrackEvaluator evaluator, double t, double weight) {
    if (weight <= 0) return;
    switch (evaluator) {
      case LanesEvaluator():
        evaluator.evaluate(t, _scratch, rest);
        if (kind == TrackValueKind.quaternion) {
          _quatScratch.setValues(
            _scratch[0],
            _scratch[1],
            _scratch[2],
            _scratch[3],
          );
          _quat.setFrom(_quat.slerp(_quatScratch, weight));
        } else {
          for (var i = 0; i < components; i++) {
            accum[i] += (_scratch[i] - rest[i]) * weight;
          }
        }
        touched = true;
      case QuaternionEvaluator():
        if (evaluator.curve.evaluate(t, _quatScratch)) {
          _quat.setFrom(_quat.slerp(_quatScratch, weight));
          touched = true;
        }
      case DiscreteEvaluator():
        final value = evaluator.curve.evaluate(t);
        if (value != null && weight > discreteWeight) {
          discreteValue = value;
          discreteWeight = weight;
          touched = true;
        }
    }
  }

  // Scratch a resolver blends this property into across sources.
  final Float64List _composed = Float64List(4);

  // The value this player's clips blended to this frame.
  Float64List _animated() {
    for (var i = 0; i < components; i++) {
      _scratch[i] = rest[i] + accum[i];
    }
    return _scratch;
  }

  Quaternion _restQuaternion() =>
      Quaternion(rest[0], rest[1], rest[2], rest[3]);

  void _writeQuaternion(Quaternion value) {
    _scratch[0] = value.x;
    _scratch[1] = value.y;
    _scratch[2] = value.z;
    _scratch[3] = value.w;
    handle._writeNumeric!(_scratch);
  }

  // Writes the captured rest value back to the property (ending a preview).
  /// Re-reads the property's current value as the rest value.
  void recaptureRest() {
    if (components > 0) handle._readRest!(rest);
  }

  void writeRest() {
    switch (kind) {
      case TrackValueKind.discrete:
        break; // Discrete rests are not captured; the document re-applies.
      default:
        for (var i = 0; i < 4; i++) {
          _scratch[i] = rest[i];
        }
        handle._writeNumeric!(_scratch);
    }
  }

  void writeBack() {
    if (!touched) {
      // No clip weighs in, so the whole value is the rest value, the same
      // floor a transform gets from its bind pose.
      // TODO(animation-discrete-rest): capture a discrete property's rest
      // value too; until then it keeps the last value written.
      writeRest();
      return;
    }
    switch (kind) {
      case TrackValueKind.discrete:
        final value = discreteValue;
        if (value != null) handle._writeDiscrete!(value);
      case TrackValueKind.quaternion:
        _scratch[0] = _quat.x;
        _scratch[1] = _quat.y;
        _scratch[2] = _quat.z;
        _scratch[3] = _quat.w;
        handle._writeNumeric!(_scratch);
      default:
        for (var i = 0; i < components; i++) {
          _scratch[i] = rest[i] + accum[i];
        }
        handle._writeNumeric!(_scratch);
    }
  }
}
