import 'dart:math';

import 'package:vector_math/vector_math.dart';

/// The fraction of the remaining distance to cover this frame when easing
/// toward a target, giving the same motion at any frame rate.
///
/// Pass it to a `lerp` or `slerp` every frame, as in
/// `a.lerp(b, smoothingWeight(deltaSeconds, rate: 15))`. A higher [rate]
/// follows more tightly, covering about 63% of the distance in `1 / rate`
/// seconds.
/// {@category Scene graph}
double smoothingWeight(double deltaSeconds, {required double rate}) =>
    1.0 - exp(-rate * deltaSeconds);

/// Per-component arithmetic helpers on [Vector3].
/// {@category Scene graph}
extension Vector3Lerp on Vector3 {
  /// Linearly interpolates each component of this vector toward [to].
  ///
  /// `weight` of `0` returns this vector unchanged; `1` returns [to].
  /// Values outside `[0, 1]` extrapolate.
  Vector3 lerp(Vector3 to, double weight) {
    return Vector3(
      x + (to.x - x) * weight,
      y + (to.y - y) * weight,
      z + (to.z - z) * weight,
    );
  }

  /// Returns the per-component quotient of this vector and [other].
  ///
  /// Equivalent to `Vector3(x / other.x, y / other.y, z / other.z)`.
  Vector3 divided(Vector3 other) {
    return Vector3(x / other.x, y / other.y, z / other.z);
  }
}

/// Spherical interpolation helpers on [Quaternion].
/// {@category Scene graph}
extension QuaternionSlerp on Quaternion {
  /// Returns the 4D dot product of this quaternion and [other].
  ///
  /// The sign of the result indicates whether the two rotations point in
  /// the same hemisphere; values near `1` (or `-1`) mean the rotations
  /// are nearly identical.
  double dot(Quaternion other) {
    return x * other.x + y * other.y + z * other.z + w * other.w;
  }

  /// Spherical linear interpolation from this quaternion toward [to].
  ///
  /// `weight` of `0` returns this rotation; `1` returns [to]. The
  /// implementation falls back to normalized linear interpolation when
  /// the two rotations are very close, which is both faster and
  /// numerically more stable.
  Quaternion slerp(Quaternion to, double weight) {
    final from = storage;
    final target = to.storage;
    final fromX = from[0], fromY = from[1], fromZ = from[2], fromW = from[3];
    final toX = target[0], toY = target[1], toZ = target[2], toW = target[3];
    double cosine = fromX * toX + fromY * toY + fromZ * toZ + fromW * toW;
    // q and -q are the same rotation; pick the nearer one to take the short arc.
    double sign = 1.0;
    if (cosine < 0.0) {
      sign = -1.0;
      cosine = -cosine;
    }
    final double c0, c1;
    final nearlyEqual = cosine >= 1.0 - 1e-3 /* epsilon */;
    if (!nearlyEqual) {
      // Spherical interpolation.
      double sine = sqrt(1.0 - cosine * cosine);
      double angle = atan2(sine, cosine);
      double sineInverse = 1.0 / sine;
      c0 = sin((1.0 - weight) * angle) * sineInverse;
      c1 = sin(weight * angle) * sineInverse * sign;
    } else {
      // Linear interpolation.
      c0 = 1.0 - weight;
      c1 = weight * sign;
    }
    final result = Quaternion(
      fromX * c0 + toX * c1,
      fromY * c0 + toY * c1,
      fromZ * c0 + toZ * c1,
      fromW * c0 + toW * c1,
    );
    if (nearlyEqual) result.normalize();
    return result;
  }
}
