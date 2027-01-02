part of '../animation.dart';

/// Computes a per-property animated value from a timeline of keyframes.
///
/// Subclasses cover the [AnimationProperty] flavors. Between keyframes each
/// moves as its [AnimationInterpolation] says: holding the previous value,
/// interpolating linearly (spherically for rotation), or following a cubic
/// spline. Use the [PropertyResolver] factories to construct one rather than
/// instantiating subclasses directly.
///
/// A cubic spline timeline takes an in-tangent and an out-tangent per
/// keyframe. Tangents are per second, as glTF stores them, so each segment
/// scales them by its duration.
abstract class PropertyResolver implements PoseSampler {
  /// Returns the end time of the property in seconds.
  double getEndTime();

  /// Creates a translation resolver over the keyframe positions in [values]
  /// at the corresponding [times], moving between them as [interpolation]
  /// says.
  ///
  /// `times` and `values` must have the same length and `times` must be
  /// monotonically non-decreasing. A cubic spline also needs [inTangents]
  /// and [outTangents], one per keyframe.
  static PropertyResolver makeTranslationTimeline(
    List<double> times,
    List<Vector3> values, {
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    List<Vector3>? inTangents,
    List<Vector3>? outTangents,
  }) {
    return TranslationTimelineResolver._(
      times,
      values,
      interpolation,
      inTangents,
      outTangents,
    );
  }

  /// Creates a rotation resolver over the keyframe quaternions in [values]
  /// at the corresponding [times]. A linear timeline interpolates them
  /// spherically, and a cubic spline normalizes each result.
  ///
  /// `times` and `values` must have the same length and `times` must be
  /// monotonically non-decreasing. A cubic spline also needs [inTangents]
  /// and [outTangents], one per keyframe.
  static PropertyResolver makeRotationTimeline(
    List<double> times,
    List<Quaternion> values, {
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    List<Quaternion>? inTangents,
    List<Quaternion>? outTangents,
  }) {
    return RotationTimelineResolver._(
      times,
      values,
      interpolation,
      inTangents,
      outTangents,
    );
  }

  /// Creates a scale resolver over the keyframe scales in [values] at the
  /// corresponding [times], moving between them as [interpolation] says.
  ///
  /// `times` and `values` must have the same length and `times` must be
  /// monotonically non-decreasing. A cubic spline also needs [inTangents]
  /// and [outTangents], one per keyframe.
  static PropertyResolver makeScaleTimeline(
    List<double> times,
    List<Vector3> values, {
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    List<Vector3>? inTangents,
    List<Vector3>? outTangents,
  }) {
    return ScaleTimelineResolver._(
      times,
      values,
      interpolation,
      inTangents,
      outTangents,
    );
  }

  /// Creates a morph weights resolver over keyframed weight vectors.
  ///
  /// [values] is the flattened keyframe data, [targetCount] weights per
  /// keyframe in target order (`times.length * targetCount` floats), the
  /// shape a glTF `weights` sampler decodes to. A cubic spline's
  /// [inTangents] and [outTangents] are flattened the same way.
  static PropertyResolver makeMorphWeightsTimeline(
    List<double> times,
    Float32List values, {
    required int targetCount,
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    Float32List? inTangents,
    Float32List? outTangents,
  }) {
    return MorphWeightsTimelineResolver._(
      times,
      values,
      targetCount,
      interpolation,
      inTangents,
      outTangents,
    );
  }

  /// Creates a resolver for the [AnimationProperty.path] property [path],
  /// with [componentCount] floats per keyframe. A cubic spline's
  /// [inTangents] and [outTangents] are flattened like [values].
  static PropertyResolver makePathTimeline(
    String path,
    List<double> times,
    Float32List values, {
    required int componentCount,
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    Float32List? inTangents,
    Float32List? outTangents,
  }) {
    return PathTimelineResolver._(
      path,
      times,
      values,
      componentCount,
      interpolation,
      inTangents,
      outTangents,
    );
  }
}

// Where a time falls on a timeline, set by [_findKeyframe]. The keyframe at
// or after it, and how far it has come from the one before (1 on a
// keyframe).
int _keyIndex = 0;
double _keyLerp = 1;

void _findKeyframe(List<double> times, double time) {
  _keyLerp = 1;
  if (times.length <= 1 || time <= times.first) {
    _keyIndex = 0;
    return;
  }
  if (time >= times.last) {
    _keyIndex = times.length - 1;
    return;
  }
  // The first keyframe at or after [time], which the checks above put
  // strictly inside the timeline.
  var next = 1;
  var end = times.length - 1;
  while (next < end) {
    final middle = (next + end) >> 1;
    if (times[middle] < time) {
      next = middle + 1;
    } else {
      end = middle;
    }
  }
  _keyIndex = next;
  _keyLerp = (time - times[next - 1]) / (times[next] - times[next - 1]);
}

/// A timeline of keyframes, [componentCount] floats each.
abstract class TimelineResolver implements PropertyResolver {
  TimelineResolver._(
    this._times,
    this._values,
    this.componentCount,
    this.interpolation,
    this._inTangents,
    this._outTangents,
  ) : assert(componentCount >= 0),
      assert(_times.length * componentCount == _values.length),
      assert(
        interpolation != AnimationInterpolation.cubicSpline ||
            (_inTangents?.length == _values.length &&
                _outTangents?.length == _values.length),
      );

  final List<double> _times;
  final Float32List _values;
  final Float32List? _inTangents;
  final Float32List? _outTangents;

  /// Floats per keyframe.
  final int componentCount;

  /// How the timeline moves between keyframes.
  final AnimationInterpolation interpolation;

  /// The keyframe times, in seconds. Read by the scene serializer.
  List<double> get times => List.unmodifiable(_times);

  @override
  double getEndTime() => _times.isEmpty ? 0.0 : _times.last;

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    if (_values.isEmpty) return false;
    _findKeyframe(_times, time);
    final next = _keyIndex * componentCount;
    final count = min(componentCount, out.length);
    if (_keyLerp == 1) {
      out.setRange(0, count, _values, next);
      return true;
    }
    final previous = next - componentCount;
    final s = _keyLerp;
    switch (interpolation) {
      case AnimationInterpolation.step:
        out.setRange(0, count, _values, previous);
      case AnimationInterpolation.linear:
        for (var i = 0; i < count; i++) {
          final from = _values[previous + i];
          out[i] = from + (_values[next + i] - from) * s;
        }
      case AnimationInterpolation.cubicSpline:
        // The cubic Hermite weights of the two values and of the tangents
        // between them, which are per second.
        final s2 = s * s;
        final s3 = s2 * s;
        final duration = _times[_keyIndex] - _times[_keyIndex - 1];
        final fromValue = 2 * s3 - 3 * s2 + 1;
        final fromTangent = (s3 - 2 * s2 + s) * duration;
        final toValue = -2 * s3 + 3 * s2;
        final toTangent = (s3 - s2) * duration;
        for (var i = 0; i < count; i++) {
          out[i] =
              _values[previous + i] * fromValue +
              _outTangents![previous + i] * fromTangent +
              _values[next + i] * toValue +
              _inTangents![next + i] * toTangent;
        }
    }
    return true;
  }
}

Float32List _flattenVectors(List<Vector3> values) {
  final out = Float32List(values.length * 3);
  for (var i = 0; i < values.length; i++) {
    out.setRange(i * 3, i * 3 + 3, values[i].storage);
  }
  return out;
}

Float32List _flattenQuaternions(List<Quaternion> values) {
  final out = Float32List(values.length * 4);
  for (var i = 0; i < values.length; i++) {
    out.setRange(i * 4, i * 4 + 4, values[i].storage);
  }
  return out;
}

List<Vector3> _vectorsOf(Float32List floats) => [
  for (var i = 0; i < floats.length; i += 3)
    Vector3(floats[i], floats[i + 1], floats[i + 2]),
];

List<Quaternion> _quaternionsOf(Float32List floats) => [
  for (var i = 0; i < floats.length; i += 4)
    Quaternion(floats[i], floats[i + 1], floats[i + 2], floats[i + 3]),
];

/// A timeline of positions or scales.
abstract class VectorTimelineResolver extends TimelineResolver {
  VectorTimelineResolver._(
    List<double> times,
    List<Vector3> values,
    AnimationInterpolation interpolation,
    List<Vector3>? inTangents,
    List<Vector3>? outTangents,
  ) : super._(
        times,
        _flattenVectors(values),
        3,
        interpolation,
        inTangents == null ? null : _flattenVectors(inTangents),
        outTangents == null ? null : _flattenVectors(outTangents),
      );

  /// The keyframe values. Read by the scene serializer.
  List<Vector3> get values => _vectorsOf(_values);

  /// The cubic spline in-tangents, if any. Read by the scene serializer.
  List<Vector3>? get inTangents =>
      _inTangents == null ? null : _vectorsOf(_inTangents);

  /// The cubic spline out-tangents, if any. Read by the scene serializer.
  List<Vector3>? get outTangents =>
      _outTangents == null ? null : _vectorsOf(_outTangents);
}

/// A timeline of a node's position.
class TranslationTimelineResolver extends VectorTimelineResolver {
  TranslationTimelineResolver._(
    super.times,
    super.values, [
    super.interpolation = AnimationInterpolation.linear,
    super.inTangents,
    super.outTangents,
  ]) : super._();
}

/// A timeline of a node's scale.
class ScaleTimelineResolver extends VectorTimelineResolver {
  ScaleTimelineResolver._(
    super.times,
    super.values, [
    super.interpolation = AnimationInterpolation.linear,
    super.inTangents,
    super.outTangents,
  ]) : super._();
}

/// A timeline of a node's rotation, turning along the short arc between
/// keyframes.
class RotationTimelineResolver extends TimelineResolver {
  RotationTimelineResolver._(
    List<double> times,
    List<Quaternion> values, [
    AnimationInterpolation interpolation = AnimationInterpolation.linear,
    List<Quaternion>? inTangents,
    List<Quaternion>? outTangents,
  ]) : super._(
         times,
         _flattenQuaternions(values),
         4,
         interpolation,
         inTangents == null ? null : _flattenQuaternions(inTangents),
         outTangents == null ? null : _flattenQuaternions(outTangents),
       );

  /// The keyframe values. Read by the scene serializer.
  List<Quaternion> get values => _quaternionsOf(_values);

  /// The cubic spline in-tangents, if any. Read by the scene serializer.
  List<Quaternion>? get inTangents =>
      _inTangents == null ? null : _quaternionsOf(_inTangents);

  /// The cubic spline out-tangents, if any. Read by the scene serializer.
  List<Quaternion>? get outTangents =>
      _outTangents == null ? null : _quaternionsOf(_outTangents);

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    // glTF splines a rotation per component, then normalizes it.
    if (interpolation != AnimationInterpolation.linear) {
      if (!super.sample(time, rest, out)) return false;
      if (_keyLerp < 1) _normalizeRotation(out);
      return true;
    }
    if (_values.isEmpty) return false;
    _findKeyframe(_times, time);
    final next = _keyIndex * 4;
    if (_keyLerp == 1) {
      out.setRange(0, 4, _values, next);
    } else {
      _slerpInto(_values, next - 4, next, _keyLerp, out);
    }
    return true;
  }
}

void _normalizeRotation(Float64List q) {
  final length = sqrt(q[0] * q[0] + q[1] * q[1] + q[2] * q[2] + q[3] * q[3]);
  if (length == 0) return;
  for (var i = 0; i < 4; i++) {
    q[i] /= length;
  }
}

// [QuaternionSlerp.slerp] between two rotations in [values], into [out].
void _slerpInto(Float32List values, int a, int b, double t, Float64List out) {
  final ax = values[a], ay = values[a + 1], az = values[a + 2];
  final bx = values[b], by = values[b + 1], bz = values[b + 2];
  final aw = values[a + 3], bw = values[b + 3];
  final cosine = ax * bx + ay * by + az * bz + aw * bw;
  final near = cosine.abs();
  var from = 1 - t;
  var to = t;
  if (near < 1 - 1e-3) {
    final sine = sqrt(1 - near * near);
    final angle = atan2(sine, near);
    from = sin(from * angle) / sine;
    to = sin(to * angle) / sine;
  }
  // q and -q are the same rotation; the nearer one takes the short arc.
  if (cosine < 0) to = -to;
  out[0] = ax * from + bx * to;
  out[1] = ay * from + by * to;
  out[2] = az * from + bz * to;
  out[3] = aw * from + bw * to;
  _normalizeRotation(out);
}

/// A timeline of plain floats.
abstract class FloatTimelineResolver extends TimelineResolver {
  FloatTimelineResolver._(
    super.times,
    super.values,
    super.componentCount,
    super.interpolation,
    super.inTangents,
    super.outTangents,
  ) : super._();

  /// The flattened keyframe values, [componentCount] for each. Read by the
  /// scene serializer.
  Float32List get values => Float32List.fromList(_values);

  /// The flattened cubic spline in-tangents, if any. Read by the scene
  /// serializer.
  Float32List? get inTangents =>
      _inTangents == null ? null : Float32List.fromList(_inTangents);

  /// The flattened cubic spline out-tangents, if any. Read by the scene
  /// serializer.
  Float32List? get outTangents =>
      _outTangents == null ? null : Float32List.fromList(_outTangents);
}

/// A timeline of a node's morph target weights.
class MorphWeightsTimelineResolver extends FloatTimelineResolver {
  MorphWeightsTimelineResolver._(
    super.times,
    super.values,
    super.componentCount,
    super.interpolation,
    super.inTangents,
    super.outTangents,
  ) : super._();

  /// Weights per keyframe.
  int get targetCount => componentCount;

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    // A mesh with more targets than the timeline keeps the rest of them.
    if (componentCount < out.length) out.setAll(0, rest);
    return super.sample(time, rest, out);
  }
}

/// A timeline of the property a path names.
class PathTimelineResolver extends FloatTimelineResolver {
  PathTimelineResolver._(
    this.path,
    super.times,
    super.values,
    super.componentCount,
    super.interpolation,
    super.inTangents,
    super.outTangents,
  ) : super._();

  /// The property this drives, relative to the bound node.
  final String path;
}

/// Samples one curve for each component. A null lane rests.
mixin _Lanes implements PoseSampler {
  List<ScalarCurve?> get lanes;

  /// The last key of any lane.
  double get endTime {
    var end = 0.0;
    for (final lane in lanes) {
      if (lane != null && lane.endTime > end) end = lane.endTime;
    }
    return end;
  }

  @override
  bool sample(double time, Float64List rest, Float64List out) {
    for (var i = 0; i < out.length; i++) {
      final lane = i < lanes.length ? lanes[i] : null;
      out[i] = lane == null ? rest[i] : lane.evaluate(time, rest[i]);
    }
    return true;
  }
}

/// A translation or scale resolver over authored per-component curves.
/// A null lane holds the bind pose's component.
/// {@category Animation}
class CurveVectorResolver with _Lanes implements PropertyResolver {
  /// Creates a curve resolver for [property] (translation or scale) from
  /// optional per-component lanes.
  CurveVectorResolver(this.property, {this.x, this.y, this.z})
    : assert(
        property == AnimationProperty.translation ||
            property == AnimationProperty.scale,
      );

  /// Which transform property this drives.
  final AnimationProperty property;

  /// The per-component curves; null lanes rest at the bind pose.
  final ScalarCurve? x, y, z;

  @override
  late final List<ScalarCurve?> lanes = [x, y, z];

  @override
  double getEndTime() => endTime;
}

/// A rotation resolver over an authored [RotationCurve].
/// {@category Animation}
class CurveRotationResolver implements PropertyResolver {
  /// Creates a rotation curve resolver.
  CurveRotationResolver(this.curve);

  /// The rotation curve.
  final RotationCurve curve;

  @override
  double getEndTime() => curve.endTime;

  @override
  bool sample(double time, Float64List rest, Float64List out) =>
      curve._sample(time, out);
}

/// A morph-weights resolver over authored per-target curves (lane index =
/// morph target index). A null lane rests at the bind weights.
/// {@category Animation}
class CurveWeightsResolver with _Lanes implements PropertyResolver {
  /// Creates a weights curve resolver.
  CurveWeightsResolver(this.lanes);

  /// One optional curve per morph target index.
  @override
  final List<ScalarCurve?> lanes;

  @override
  double getEndTime() => endTime;
}
