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

  // Reads the track's numbers, or null when its values are stepped.
  PoseSampler? get _sampler;
}

/// Per-component scalar curves (lanes). A null lane holds the target's rest
/// value for that component.
class LanesEvaluator extends PropertyTrackEvaluator with _Lanes {
  /// Creates a lanes evaluator with one optional curve per component.
  LanesEvaluator(this.lanes);

  /// One entry per component; null lanes rest.
  @override
  final List<ScalarCurve?> lanes;

  @override
  PoseSampler get _sampler => this;
}

/// A whole-quaternion rotation curve.
class QuaternionEvaluator extends PropertyTrackEvaluator
    implements PoseSampler {
  /// Creates a quaternion evaluator.
  QuaternionEvaluator(this.curve);

  /// The rotation curve.
  final RotationCurve curve;

  @override
  double get endTime => curve.endTime;

  @override
  PoseSampler get _sampler => this;

  @override
  bool sample(double time, Float64List rest, Float64List out) =>
      curve._sample(time, out);
}

/// Anything that can be sampled, as a track's values.
class SampledEvaluator extends PropertyTrackEvaluator {
  /// Reads [sampler], which ends at [endTime].
  SampledEvaluator(this.sampler, this.endTime);

  /// What is read.
  final PoseSampler sampler;

  @override
  final double endTime;

  @override
  PoseSampler get _sampler => sampler;
}

/// A stepped curve of opaque values.
class DiscreteEvaluator extends PropertyTrackEvaluator {
  /// Creates a discrete evaluator.
  DiscreteEvaluator(this.curve);

  /// The stepped curve.
  final DiscreteCurve curve;

  @override
  double get endTime => curve.endTime;

  @override
  PoseSampler? get _sampler => null;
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
  }) : handle = null;

  /// Creates a track that drives [handle] itself, whatever node its clip is
  /// bound to. [property] tells it from the other tracks there.
  PropertyTrack.driving(
    AnimationPropertyHandle this.handle, {
    required this.property,
    required this.kind,
    required this.evaluator,
  }) : targetPath = '';

  /// What the track drives, or null to find [property] on its target.
  final AnimationPropertyHandle? handle;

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
