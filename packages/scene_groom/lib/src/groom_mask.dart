import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

/// A painted single-channel UV map. Samples are row-major, starting at v=0.
/// Values in [0, 1] scale density, length, or another layer parameter.
final class GroomMaskMap {
  GroomMaskMap(this.width, this.height, List<double> samples)
    : _samples = Float32List.fromList(samples) {
    if (width < 1 ||
        height < 1 ||
        samples.length != width * height ||
        samples.any((value) => !value.isFinite || value < 0 || value > 1)) {
      throw ArgumentError(
        'Expected a nonempty mask map with values in [0, 1].',
      );
    }
  }

  final int width, height;
  final Float32List _samples;

  /// Bilinear filter with clamped edges.
  double sample(Vector2 uv) {
    if (!uv.x.isFinite || !uv.y.isFinite) {
      throw ArgumentError.value(uv, 'uv');
    }
    final u = uv.x.clamp(0.0, 1.0) * (width - 1);
    final v = uv.y.clamp(0.0, 1.0) * (height - 1);
    final x = u.floor(), y = v.floor();
    final x1 = math.min(x + 1, width - 1), y1 = math.min(y + 1, height - 1);
    final fx = u - x, fy = v - y;
    final bottom =
        _samples[y * width + x] * (1 - fx) + _samples[y * width + x1] * fx;
    final top =
        _samples[y1 * width + x] * (1 - fx) + _samples[y1 * width + x1] * fx;
    return bottom * (1 - fy) + top * fy;
  }

  bool keepsRoot(Vector2 uv, int strandId, {int seed = 0}) =>
      groomStableFraction(strandId, seed) < sample(uv);
}

/// A local-space clearance field. Zero trims the strand at the first contact.
/// Soft values attenuate the strand radius before reaching the exclusion.
final class GroomClearance {
  GroomClearance(this._field, {this.maximumStep = .012}) {
    if (!maximumStep.isFinite || maximumStep <= 0) {
      throw ArgumentError.value(maximumStep, 'maximumStep');
    }
  }

  /// Projects each sampled point to a painted keep-out map. Return null from
  /// [project] for points outside the volume affected by the map.
  factory GroomClearance.fromUvMap(
    GroomMaskMap map,
    Vector2? Function(Vector3 position) project, {
    double maximumStep = .012,
  }) => GroomClearance((position) {
    final uv = project(position);
    return uv == null ? 1 : map.sample(uv);
  }, maximumStep: maximumStep);

  final double Function(Vector3 position) _field;
  final double maximumStep;

  double sample(Vector3 position) {
    final value = _field(position);
    if (!value.isFinite) {
      throw ArgumentError('Clearance field returned a nonfinite value.');
    }
    return value.clamp(0.0, 1.0);
  }

  /// Conservative sampled clearance along a centerline segment. Choose the
  /// sample spacing small enough for the thinnest authored exclusion band.
  double sampleSegment(Vector3 a, Vector3 b) {
    final length = a.distanceTo(b);
    if (!length.isFinite) throw ArgumentError('Nonfinite clearance segment.');
    final steps = math.max(1, (length / maximumStep).ceil());
    var minimum = math.min(sample(a), sample(b));
    final point = Vector3.zero();
    for (var i = 1; i < steps && minimum > 0; i++) {
      point.setFrom(a);
      point.scale(1 - i / steps);
      point.addScaled(b, i / steps);
      minimum = math.min(minimum, sample(point));
    }
    return minimum;
  }
}

/// Deterministic [0, 1) draw from an asset's stable ID and layer seed.
double groomStableFraction(int strandId, int seed) {
  // Keep the intermediate product exactly representable in a JS number.
  var bits = (strandId ^ seed) & 0xffffffff;
  bits ^= bits >>> 16;
  bits = (bits * 15731) & 0xffffffff;
  bits ^= bits >>> 13;
  bits = (bits * 789221) & 0xffffffff;
  bits ^= bits >>> 16;
  return (bits & 0xffffffff) / 4294967296;
}
