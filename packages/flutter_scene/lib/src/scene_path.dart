import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

/// An oriented coordinate frame at a point along a [ScenePath].
///
/// The three axes are unit length and mutually perpendicular: [tangent]
/// runs along the path, and [normal] and [binormal] span the plane
/// across it. Frames along a path are rotation-minimizing, so a profile
/// swept through them does not twist.
/// {@category Geometry}
class ScenePathFrame {
  /// Creates a frame from its position and axes.
  const ScenePathFrame({
    required this.position,
    required this.tangent,
    required this.normal,
    required this.binormal,
  });

  /// The point on the path.
  final Vector3 position;

  /// Unit direction along the path.
  final Vector3 tangent;

  /// Unit direction across the path, perpendicular to [tangent].
  final Vector3 normal;

  /// Unit direction completing the frame: `tangent` cross `normal`.
  final Vector3 binormal;
}

/// A curve through 3D space, independent of any geometry or rendering.
///
/// A `ScenePath` is an immutable value type. Subclasses ([PolylinePath],
/// [CatmullRomPath], [BezierPath]) define the curve; this base class adds
/// arc-length measurement and rotation-minimizing frames on top.
///
/// Two parameter spaces are available. The natural parameter `t` runs
/// `0..1` and is spaced evenly per segment ([positionAt], [tangentAt],
/// [frameAt]). Arc-length distance `d` runs `0..length` and is spaced
/// evenly along the curve ([positionAtDistance], [frameAtDistance]); use
/// it when spacing must stay uniform around bends, such as for dashes or
/// a swept profile.
/// {@category Geometry}
abstract class ScenePath {
  /// Whether the path forms a closed loop whose end rejoins its start.
  ///
  /// Closed paths wrap out-of-range parameters and distances modulo their
  /// span instead of clamping, and distribute any rotation-minimizing frame
  /// twist around the loop so `frameAt(0)` matches `frameAt(1)`.
  bool get closed => false;

  /// The point on the curve at natural parameter [t] (clamped to `0..1`, or
  /// wrapped modulo `1` when [closed]).
  Vector3 positionAt(double t);

  /// The unit tangent at natural parameter [t] (clamped to `0..1`, or
  /// wrapped modulo `1` when [closed]).
  Vector3 tangentAt(double t);

  /// The natural parameters at which the curve is sampled when baking
  /// the arc-length and frame tables. Strictly increasing, starting at
  /// `0` and ending at `1`.
  List<double> sampleParameters();

  _PathTable? _table;
  _PathTable get _baked => _table ??= _bake();

  /// The total arc length of the curve.
  double get length => _baked.cumulativeLengths.last;

  /// The point at arc-length distance [d] (clamped to `0..length`, or
  /// wrapped modulo [length] when [closed]).
  Vector3 positionAtDistance(double d) => positionAt(parameterAtDistance(d));

  /// An oriented frame at natural parameter [t] (clamped to `0..1`, or
  /// wrapped modulo `1` when [closed]).
  ScenePathFrame frameAt(double t) {
    final normalized = closed ? _wrap01(t) : _clamp01(t);
    final table = _baked;
    final params = table.parameters;
    var hi = 1;
    while (hi < params.length - 1 && params[hi] < normalized) {
      hi++;
    }
    final lo = hi - 1;
    final span = params[hi] - params[lo];
    final local = span > 1e-12 ? (normalized - params[lo]) / span : 0.0;

    final position = positionAt(normalized);
    var tangent = tangentAt(normalized);
    if (tangent.length2 < 1e-12) {
      tangent = table.tangents[hi].clone();
    }
    tangent = tangent.normalized();

    var normal = table.normals[lo] * (1.0 - local) + table.normals[hi] * local;
    normal = normal - tangent * normal.dot(tangent);
    if (normal.length2 < 1e-12) {
      normal = _perpendicularTo(tangent);
    }
    normal = normal.normalized();

    return ScenePathFrame(
      position: position,
      tangent: tangent,
      normal: normal,
      binormal: tangent.cross(normal).normalized(),
    );
  }

  /// An oriented frame at arc-length distance [d] (clamped to `0..length`,
  /// or wrapped modulo [length] when [closed]).
  ScenePathFrame frameAtDistance(double d) => frameAt(parameterAtDistance(d));

  /// The natural parameter at arc-length distance [d] (clamped to
  /// `0..length`, or wrapped modulo [length] when [closed]).
  double parameterAtDistance(double d) {
    final table = _baked;
    final cumulative = table.cumulativeLengths;
    final total = cumulative.last;
    if (total <= 0.0) return 0.0;
    final target = closed
        ? _wrapDistance(d, total)
        : (d < 0.0 ? 0.0 : (d > total ? total : d));
    var lo = 0;
    var hi = cumulative.length - 1;
    while (lo + 1 < hi) {
      final mid = (lo + hi) >> 1;
      if (cumulative[mid] <= target) {
        lo = mid;
      } else {
        hi = mid;
      }
    }
    final segment = cumulative[hi] - cumulative[lo];
    final local = segment > 1e-12 ? (target - cumulative[lo]) / segment : 0.0;
    return table.parameters[lo] +
        (table.parameters[hi] - table.parameters[lo]) * local;
  }

  /// Returns [count] points along the curve.
  ///
  /// With [evenlySpaced] the points are spaced by equal arc length;
  /// otherwise they are spaced by equal natural parameter. [count] must
  /// be at least two.
  List<Vector3> sample(int count, {bool evenlySpaced = false}) {
    if (count < 2) {
      throw ArgumentError.value(count, 'count', 'must be at least two');
    }
    final total = length;
    return <Vector3>[
      for (var i = 0; i < count; i++)
        if (evenlySpaced)
          positionAtDistance(i / (count - 1) * total)
        else
          positionAt(i / (count - 1)),
    ];
  }

  _PathTable _bake() {
    final params = sampleParameters();
    final positions = <Vector3>[for (final t in params) positionAt(t)];
    final tangents = <Vector3>[for (final t in params) tangentAt(t)];
    if (closed && tangents.length >= 2) {
      tangents[tangents.length - 1] = tangents.first.clone();
    }

    final cumulative = List<double>.filled(params.length, 0.0);
    for (var i = 1; i < params.length; i++) {
      cumulative[i] =
          cumulative[i - 1] + positions[i].distanceTo(positions[i - 1]);
    }

    final normals = _rotationMinimizingNormals(positions, tangents);
    final total = cumulative.last;
    if (closed && normals.length >= 2 && total > 1e-12) {
      _closeLoopTwist(tangents, normals, cumulative, total);
    }

    return _PathTable(
      parameters: params,
      tangents: tangents,
      normals: normals,
      cumulativeLengths: cumulative,
    );
  }

  // Distributes any closed-loop frame twist across the curve in proportion to
  // arc length so the ending normal aligns seamlessly with the starting one.
  static void _closeLoopTwist(
    List<Vector3> tangents,
    List<Vector3> normals,
    List<double> cumulative,
    double total,
  ) {
    final t0 = tangents.first;
    final n0 = normals.first;
    var nEnd = normals.last - t0 * normals.last.dot(t0);
    if (nEnd.length2 < 1e-12) {
      normals[normals.length - 1] = n0.clone();
      return;
    }
    nEnd = nEnd.normalized();
    final twist = math.atan2(n0.cross(nEnd).dot(t0), n0.dot(nEnd));
    if (twist.abs() > 1e-9) {
      for (var i = 1; i < normals.length - 1; i++) {
        final angle = -twist * (cumulative[i] / total);
        final cosA = math.cos(angle);
        final sinA = math.sin(angle);
        final t = tangents[i];
        final n = normals[i];
        normals[i] = (n * cosA + t.cross(n) * sinA).normalized();
      }
    }
    normals[normals.length - 1] = n0.clone();
  }

  // Propagates a normal along the sampled curve with the double
  // reflection method, which minimizes frame rotation between samples.
  static List<Vector3> _rotationMinimizingNormals(
    List<Vector3> positions,
    List<Vector3> tangents,
  ) {
    final count = positions.length;
    final normals = List<Vector3>.filled(count, Vector3.zero());
    normals[0] = _perpendicularTo(tangents[0]);
    for (var i = 0; i < count - 1; i++) {
      var reference = normals[i];
      final v1 = positions[i + 1] - positions[i];
      final c1 = v1.dot(v1);
      if (c1 > 1e-12) {
        final reflectedRef = reference - v1 * (2.0 / c1 * v1.dot(reference));
        final reflectedTan =
            tangents[i] - v1 * (2.0 / c1 * v1.dot(tangents[i]));
        final v2 = tangents[i + 1] - reflectedTan;
        final c2 = v2.dot(v2);
        reference = c2 > 1e-12
            ? reflectedRef - v2 * (2.0 / c2 * v2.dot(reflectedRef))
            : reflectedRef;
      }
      // Re-orthonormalize against the next tangent.
      reference = reference - tangents[i + 1] * reference.dot(tangents[i + 1]);
      if (reference.length2 < 1e-12) {
        reference = _perpendicularTo(tangents[i + 1]);
      }
      normals[i + 1] = reference.normalized();
    }
    return normals;
  }

  // An arbitrary unit vector perpendicular to [direction].
  static Vector3 _perpendicularTo(Vector3 direction) {
    final ax = direction.x.abs();
    final ay = direction.y.abs();
    final az = direction.z.abs();
    final Vector3 axis;
    if (ax <= ay && ax <= az) {
      axis = Vector3(1.0, 0.0, 0.0);
    } else if (ay <= az) {
      axis = Vector3(0.0, 1.0, 0.0);
    } else {
      axis = Vector3(0.0, 0.0, 1.0);
    }
    final result = axis.cross(direction);
    if (result.length2 < 1e-12) return Vector3(0.0, 1.0, 0.0);
    return result.normalized();
  }
}

double _clamp01(double v) => v < 0.0 ? 0.0 : (v > 1.0 ? 1.0 : v);

double _wrap01(double v) {
  if (v == 1.0) return 1.0;
  final wrapped = v - v.floorToDouble();
  return wrapped < 0.0 ? wrapped + 1.0 : wrapped;
}

double _wrapDistance(double d, double total) {
  if (d == total) return total;
  final wrapped = d % total;
  return wrapped < 0.0 ? wrapped + total : wrapped;
}

// Maps natural parameter [t] to a segment index and a local `0..1`
// offset within it, given a curve of [segments] equal-parameter spans.
(int, double) _segmentOf(double t, int segments, {bool closed = false}) {
  final normalized = closed ? _wrap01(t) : _clamp01(t);
  final scaled = normalized * segments;
  var segment = scaled.floor();
  if (segment >= segments) segment = segments - 1;
  return (segment, scaled - segment);
}

List<Vector3> _preparePoints(List<Vector3> points, {required bool closed}) {
  final copy = <Vector3>[for (final p in points) p.clone()];
  if (closed) {
    while (copy.length > 2 && copy.last.distanceToSquared(copy.first) < 1e-12) {
      copy.removeLast();
    }
  }
  if (copy.length < 2) {
    throw ArgumentError('A path needs at least two points');
  }
  return copy;
}

class _PathTable {
  _PathTable({
    required this.parameters,
    required this.tangents,
    required this.normals,
    required this.cumulativeLengths,
  });

  final List<double> parameters;
  final List<Vector3> tangents;
  final List<Vector3> normals;
  final List<double> cumulativeLengths;
}

/// A path of straight segments connecting a list of points.
/// {@category Geometry}
class PolylinePath extends ScenePath {
  /// Creates a polyline through [points], which is copied. At least two
  /// points are required. Set [closed] to join the last point back to the
  /// first.
  PolylinePath(List<Vector3> points, {this.closed = false})
    : _points = _preparePoints(points, closed: closed);

  final List<Vector3> _points;

  @override
  final bool closed;

  int get _segments => closed ? _points.length : _points.length - 1;

  Vector3 _pointAt(int index) =>
      closed ? _points[index % _points.length] : _points[index];

  @override
  Vector3 positionAt(double t) {
    final (segment, local) = _segmentOf(t, _segments, closed: closed);
    return _pointAt(segment) * (1.0 - local) + _pointAt(segment + 1) * local;
  }

  @override
  Vector3 tangentAt(double t) {
    // On a closed polyline, t = 1 coincides with vertex 0, so wrap t = 1 to
    // segment 0 so frameAt(0) and frameAt(1) share the same seam tangent.
    final effectiveT = closed && t == 1.0 ? 0.0 : t;
    final (segment, _) = _segmentOf(effectiveT, _segments, closed: closed);
    final direction = _pointAt(segment + 1) - _pointAt(segment);
    if (direction.length2 < 1e-12) return Vector3(1.0, 0.0, 0.0);
    return direction.normalized();
  }

  @override
  List<double> sampleParameters() {
    final segments = _segments;
    return <double>[for (var i = 0; i <= segments; i++) i / segments];
  }
}

// Natural-parameter samples per segment for the smooth curve types,
// used to bake their arc-length and frame tables.
const int _smoothCurveSamplesPerSegment = 24;

List<double> _subdividedParameters(int segments) {
  final params = <double>[];
  for (var s = 0; s < segments; s++) {
    for (var k = 0; k < _smoothCurveSamplesPerSegment; k++) {
      params.add((s + k / _smoothCurveSamplesPerSegment) / segments);
    }
  }
  params.add(1.0);
  return params;
}

/// A smooth curve passing through every one of a list of points.
///
/// The curve interpolates its control points with Catmull-Rom segments, so
/// `positionAt` returns a control point exactly at that point's natural
/// parameter. [alpha] selects the knot parameterization: `0.0` is uniform
/// (the default), `0.5` is centripetal (free of cusps and self-intersections
/// on unevenly spaced points), and `1.0` is chordal.
/// {@category Geometry}
class CatmullRomPath extends ScenePath {
  /// Creates a Catmull-Rom curve through [points], which is copied. At
  /// least two points are required. Set [closed] to form a smooth loop.
  CatmullRomPath(List<Vector3> points, {this.closed = false, this.alpha = 0.0})
    : _points = _preparePoints(points, closed: closed) {
    if (alpha < 0.0 || alpha > 1.0 || alpha.isNaN) {
      throw ArgumentError.value(alpha, 'alpha', 'must be in 0..1');
    }
  }

  final List<Vector3> _points;

  @override
  final bool closed;

  /// Knot parameterization exponent in `0..1` (`0.0` uniform, `0.5`
  /// centripetal, `1.0` chordal).
  final double alpha;

  int get _segments => closed ? _points.length : _points.length - 1;

  @override
  Vector3 positionAt(double t) {
    final (segment, s) = _segmentOf(t, _segments, closed: closed);
    final (p0, p1, p2, p3) = _controlPoints(segment);
    if (alpha == 0.0) {
      final s2 = s * s;
      final s3 = s2 * s;
      return (p1 * 2.0 +
              (p2 - p0) * s +
              (p0 * 2.0 - p1 * 5.0 + p2 * 4.0 - p3) * s2 +
              (p1 * 3.0 - p0 - p2 * 3.0 + p3) * s3) *
          0.5;
    }
    return _evaluateParameterized(p0, p1, p2, p3, s).$1;
  }

  @override
  Vector3 tangentAt(double t) {
    final (segment, s) = _segmentOf(t, _segments, closed: closed);
    final (p0, p1, p2, p3) = _controlPoints(segment);
    final Vector3 derivative;
    if (alpha == 0.0) {
      derivative =
          ((p2 - p0) +
              (p0 * 2.0 - p1 * 5.0 + p2 * 4.0 - p3) * (2.0 * s) +
              (p1 * 3.0 - p0 - p2 * 3.0 + p3) * (3.0 * s * s)) *
          0.5;
    } else {
      derivative = _evaluateParameterized(p0, p1, p2, p3, s).$2;
    }
    if (derivative.length2 < 1e-12) return Vector3(1.0, 0.0, 0.0);
    return derivative.normalized();
  }

  (Vector3, Vector3) _evaluateParameterized(
    Vector3 p0,
    Vector3 p1,
    Vector3 p2,
    Vector3 p3,
    double s,
  ) {
    double knotStep(Vector3 a, Vector3 b) {
      final dist = a.distanceTo(b);
      if (dist <= 1e-9) return 1e-6;
      return math.pow(dist, alpha).toDouble();
    }

    const t0 = 0.0;
    final t1 = t0 + knotStep(p0, p1);
    final t2 = t1 + knotStep(p1, p2);
    final t3 = t2 + knotStep(p2, p3);
    final tau = t1 + s * (t2 - t1);

    final inv10 = 1.0 / (t1 - t0);
    final inv21 = 1.0 / (t2 - t1);
    final inv32 = 1.0 / (t3 - t2);
    final inv20 = 1.0 / (t2 - t0);
    final inv31 = 1.0 / (t3 - t1);

    final a1 = (p0 * (t1 - tau) + p1 * (tau - t0)) * inv10;
    final a2 = (p1 * (t2 - tau) + p2 * (tau - t1)) * inv21;
    final a3 = (p2 * (t3 - tau) + p3 * (tau - t2)) * inv32;

    final da1 = (p1 - p0) * inv10;
    final da2 = (p2 - p1) * inv21;
    final da3 = (p3 - p2) * inv32;

    final b1 = (a1 * (t2 - tau) + a2 * (tau - t0)) * inv20;
    final b2 = (a2 * (t3 - tau) + a3 * (tau - t1)) * inv31;

    final db1 = (a2 - a1 + da1 * (t2 - tau) + da2 * (tau - t0)) * inv20;
    final db2 = (a3 - a2 + da2 * (t3 - tau) + da3 * (tau - t1)) * inv31;

    final c = (b1 * (t2 - tau) + b2 * (tau - t1)) * inv21;
    final dc = (b2 - b1 + db1 * (t2 - tau) + db2 * (tau - t1)) * inv21;
    return (c, dc);
  }

  @override
  List<double> sampleParameters() => _subdividedParameters(_segments);

  // The four control points for [segment]: wraps around the loop when closed,
  // or repeats endpoints so open end segments interpolate cleanly.
  (Vector3, Vector3, Vector3, Vector3) _controlPoints(int segment) {
    final count = _points.length;
    if (closed) {
      Vector3 at(int i) => _points[((i % count) + count) % count];
      return (at(segment - 1), at(segment), at(segment + 1), at(segment + 2));
    }
    final last = count - 1;
    Vector3 at(int i) => _points[i < 0 ? 0 : (i > last ? last : i)];
    return (at(segment - 1), at(segment), at(segment + 1), at(segment + 2));
  }
}

/// A path of joined cubic Bezier segments.
///
/// Each segment is defined by four control points, and adjacent
/// segments share an endpoint, so the control point count must be
/// `3 * segments + 1`.
/// {@category Geometry}
class BezierPath extends ScenePath {
  /// Creates a Bezier path from [controlPoints], which is copied. The
  /// count must be `3 * segments + 1` for one or more segments.
  BezierPath(List<Vector3> controlPoints)
    : _points = <Vector3>[for (final p in controlPoints) p.clone()] {
    if (_points.length < 4 || (_points.length - 1) % 3 != 0) {
      throw ArgumentError(
        'A Bezier path needs 3 * segments + 1 control points',
      );
    }
  }

  final List<Vector3> _points;

  int get _segments => (_points.length - 1) ~/ 3;

  @override
  Vector3 positionAt(double t) {
    final (segment, s) = _segmentOf(t, _segments);
    final base = segment * 3;
    final p0 = _points[base];
    final p1 = _points[base + 1];
    final p2 = _points[base + 2];
    final p3 = _points[base + 3];
    final u = 1.0 - s;
    return p0 * (u * u * u) +
        p1 * (3.0 * u * u * s) +
        p2 * (3.0 * u * s * s) +
        p3 * (s * s * s);
  }

  @override
  Vector3 tangentAt(double t) {
    final (segment, s) = _segmentOf(t, _segments);
    final base = segment * 3;
    final p0 = _points[base];
    final p1 = _points[base + 1];
    final p2 = _points[base + 2];
    final p3 = _points[base + 3];
    final u = 1.0 - s;
    final derivative =
        (p1 - p0) * (3.0 * u * u) +
        (p2 - p1) * (6.0 * u * s) +
        (p3 - p2) * (3.0 * s * s);
    if (derivative.length2 < 1e-12) return Vector3(1.0, 0.0, 0.0);
    return derivative.normalized();
  }

  @override
  List<double> sampleParameters() => _subdividedParameters(_segments);
}
