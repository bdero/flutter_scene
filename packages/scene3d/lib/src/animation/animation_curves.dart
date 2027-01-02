part of '../animation.dart';

/// Per-segment interpolation of an authored curve key.
enum CurveKeyMode {
  /// Straight line to the next key.
  linear,

  /// Hold this key's value until the next key.
  constant,

  /// Cubic bezier via the key handles.
  bezier,
}

// Binary search: index of the last time <= t (clamped to [0, n-1]).
// Returns 0 for t before the first sample.
int _lowerKeyIndex(List<double> times, double t) {
  var lo = 0;
  var hi = times.length - 1;
  if (t <= times[lo]) return 0;
  if (t >= times[hi]) return hi;
  while (hi - lo > 1) {
    final mid = (lo + hi) >> 1;
    if (times[mid] <= t) {
      lo = mid;
    } else {
      hi = mid;
    }
  }
  return lo;
}

/// An authored scalar curve, compiled for evaluation: sorted key times and
/// values with per-key segment modes and bezier handles. Auto-clamped
/// tangents are resolved to concrete handles at build time
/// ([ScalarCurve.fromKeys]), so evaluation only sees linear, constant, and
/// bezier segments.
class ScalarCurve {
  /// Builds a compiled curve. All lists are keyed per key; [tangents] holds
  /// four floats per key (inDt, inDv, outDt, outDv).
  ScalarCurve(this.times, this.values, this.modes, this.tangents)
    : assert(times.length == values.length),
      assert(modes.length == times.length),
      assert(tangents.length == times.length * 4);

  /// Key times in seconds, ascending.
  final List<double> times;

  /// Key values.
  final List<double> values;

  /// Per-key segment mode (the segment leaving the key).
  final List<CurveKeyMode> modes;

  /// Bezier handles, four floats per key (inDt, inDv, outDt, outDv).
  final Float32List tangents;

  /// The last key time, or 0 for an empty curve.
  double get endTime => times.isEmpty ? 0.0 : times.last;

  /// Compiles a curve from authoring-shaped keys. [autoModes] marks keys
  /// whose handles should be computed from their neighbors (overshoot-free
  /// monotone slopes); explicit handles pass through unchanged.
  factory ScalarCurve.fromKeys({
    required List<double> times,
    required List<double> values,
    required List<CurveKeyMode> modes,
    required List<bool> autoModes,
    Float32List? tangents,
  }) {
    final n = times.length;
    final resolved = Float32List(n * 4);
    if (tangents != null) resolved.setAll(0, tangents);
    for (var i = 0; i < n; i++) {
      if (!autoModes[i]) continue;
      // Fritsch-Carlson style monotone slope: zero at local extrema,
      // otherwise the harmonic-leaning average clamped so the segment can
      // never overshoot its neighbors.
      final prevDt = i > 0 ? times[i] - times[i - 1] : 0.0;
      final nextDt = i < n - 1 ? times[i + 1] - times[i] : 0.0;
      final d0 = prevDt > 0 ? (values[i] - values[i - 1]) / prevDt : 0.0;
      final d1 = nextDt > 0 ? (values[i + 1] - values[i]) / nextDt : 0.0;
      double m;
      if (i == 0) {
        m = d1;
      } else if (i == n - 1) {
        m = d0;
      } else if (d0 * d1 <= 0) {
        m = 0.0;
      } else {
        m = (d0 + d1) / 2;
        final double limit = 3 * min(d0.abs(), d1.abs());
        if (m.abs() > limit) m = m.isNegative ? -limit : limit;
      }
      final inDt = prevDt / 3;
      final outDt = nextDt / 3;
      resolved[i * 4] = -inDt;
      resolved[i * 4 + 1] = -m * inDt;
      resolved[i * 4 + 2] = outDt;
      resolved[i * 4 + 3] = m * outDt;
    }
    return ScalarCurve(times, values, modes, resolved);
  }

  /// Evaluates the curve at time [t]. Returns [fallback] for an empty curve.
  double evaluate(double t, [double fallback = 0.0]) {
    if (times.isEmpty) return fallback;
    if (times.length == 1 || t <= times.first) return values.first;
    if (t >= times.last) return values.last;
    final i = _lowerKeyIndex(times, t);
    final t0 = times[i];
    final t1 = times[i + 1];
    final v0 = values[i];
    final v1 = values[i + 1];
    switch (modes[i]) {
      case CurveKeyMode.constant:
        return v0;
      case CurveKeyMode.linear:
        return v0 + (v1 - v0) * ((t - t0) / (t1 - t0));
      case CurveKeyMode.bezier:
        final seg = t1 - t0;
        // Control x offsets clamped inside the segment keep x(u) monotone,
        // so the Newton solve below always converges.
        final c1x = t0 + (tangents[i * 4 + 2]).clamp(0.0, seg);
        final c1y = v0 + tangents[i * 4 + 3];
        final c2x = t1 + (tangents[(i + 1) * 4]).clamp(-seg, 0.0);
        final c2y = v1 + tangents[(i + 1) * 4 + 1];
        final u = _solveBezierX(t, t0, c1x, c2x, t1);
        return _bezier(u, v0, c1y, c2y, v1);
    }
  }
}

double _bezier(double u, double p0, double p1, double p2, double p3) {
  final w = 1 - u;
  return w * w * w * p0 +
      3 * w * w * u * p1 +
      3 * w * u * u * p2 +
      u * u * u * p3;
}

double _bezierDerivative(double u, double p0, double p1, double p2, double p3) {
  final w = 1 - u;
  return 3 * w * w * (p1 - p0) + 6 * w * u * (p2 - p1) + 3 * u * u * (p3 - p2);
}

// Finds u in [0, 1] with bezierX(u) == x. Newton iterations with a bisection
// fallback; x(u) is monotone because control x values are clamped into the
// segment.
double _solveBezierX(double x, double p0, double p1, double p2, double p3) {
  final span = p3 - p0;
  if (span <= 0) return 0;
  var u = (x - p0) / span;
  for (var i = 0; i < 8; i++) {
    final err = _bezier(u, p0, p1, p2, p3) - x;
    if (err.abs() < 1e-6) return u.clamp(0.0, 1.0);
    final d = _bezierDerivative(u, p0, p1, p2, p3);
    if (d.abs() < 1e-8) break;
    u = (u - err / d).clamp(0.0, 1.0);
  }
  var lo = 0.0;
  var hi = 1.0;
  for (var i = 0; i < 32; i++) {
    u = (lo + hi) / 2;
    if (_bezier(u, p0, p1, p2, p3) < x) {
      lo = u;
    } else {
      hi = u;
    }
  }
  return u;
}

/// A stepped curve of opaque values (the discrete track payloads; the
/// property binder interprets them). The value at time [t] is the last key
/// at or before [t].
class DiscreteCurve {
  /// Builds a discrete curve.
  DiscreteCurve(this.times, this.values)
    : assert(times.length == values.length);

  /// Key times in seconds, ascending.
  final List<double> times;

  /// The stepped values.
  final List<Object> values;

  /// The last key time, or 0 for an empty curve.
  double get endTime => times.isEmpty ? 0.0 : times.last;

  /// The value in effect at time [t], or null before the first key (or for
  /// an empty curve).
  Object? evaluate(double t) {
    if (times.isEmpty || t < times.first) return null;
    return values[_lowerKeyIndex(times, t)];
  }
}

/// An authored rotation curve: whole-quaternion keys reached by eased slerp.
/// Bezier handles ease the segment's interpolation parameter; linear slerps
/// directly; constant holds.
class RotationCurve {
  /// Builds a rotation curve. [tangents] holds four floats per key
  /// (inDt, inDv, outDt, outDv) on the normalized segment progress.
  RotationCurve(this.times, this.values, this.modes, this.tangents)
    : assert(times.length == values.length),
      assert(modes.length == times.length),
      assert(tangents.length == times.length * 4);

  /// Key times in seconds, ascending.
  final List<double> times;

  /// Key rotations.
  final List<Quaternion> values;

  /// Per-key segment mode.
  final List<CurveKeyMode> modes;

  /// Ease handles on the segment progress, four floats per key.
  final Float32List tangents;

  /// The last key time, or 0 for an empty curve.
  double get endTime => times.isEmpty ? 0.0 : times.last;

  static final Quaternion _scratch = Quaternion.identity();

  bool _sample(double t, Float64List out) {
    if (!evaluate(t, _scratch)) return false;
    out.setRange(0, 4, _scratch.storage);
    return true;
  }

  /// Evaluates the rotation at time [t] into [out]. Returns false for an
  /// empty curve (leaving [out] untouched).
  bool evaluate(double t, Quaternion out) {
    if (times.isEmpty) return false;
    if (times.length == 1 || t <= times.first) {
      out.setFrom(values.first);
      return true;
    }
    if (t >= times.last) {
      out.setFrom(values.last);
      return true;
    }
    final i = _lowerKeyIndex(times, t);
    final t0 = times[i];
    final t1 = times[i + 1];
    switch (modes[i]) {
      case CurveKeyMode.constant:
        out.setFrom(values[i]);
      case CurveKeyMode.linear:
        out.setFrom(values[i].slerp(values[i + 1], (t - t0) / (t1 - t0)));
      case CurveKeyMode.bezier:
        final seg = t1 - t0;
        var p = (t - t0) / seg;
        // Ease handles live on the normalized progress axis; time offsets
        // are stored in seconds and normalized here.
        final c1x = ((tangents[i * 4 + 2]) / seg).clamp(0.0, 1.0);
        final c1y = tangents[i * 4 + 3];
        final c2x = 1.0 + ((tangents[(i + 1) * 4]) / seg).clamp(-1.0, 0.0);
        final c2y = 1.0 + tangents[(i + 1) * 4 + 1];
        final u = _solveBezierX(p, 0, c1x, c2x, 1);
        p = _bezier(u, 0, c1y, c2y, 1).clamp(0.0, 1.0);
        out.setFrom(values[i].slerp(values[i + 1], p));
    }
    return true;
  }
}
