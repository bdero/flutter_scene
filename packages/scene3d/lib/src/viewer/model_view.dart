import 'dart:math' as math;

import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Vector3;

/// A saved camera for a `ModelViewer`, an orbit around a point.
///
/// [azimuth] 0 looks at the front of the model (its `+Z` side) and grows
/// toward its `+X` side. [polar] 0 is level with the target and positive
/// raises the eye. Angles are radians.
/// {@category Widgets}
@immutable
class ModelView {
  /// Creates a view. The default is a three-quarter view of the framed
  /// model.
  const ModelView({
    this.azimuth = math.pi / 4,
    this.polar = math.pi / 9,
    this.distance,
    this.target,
    this.fovRadiansY,
  });

  /// The angle around world up.
  final double azimuth;

  /// The elevation above the target.
  final double polar;

  /// The distance from [target] to the eye, in world units. Null keeps the
  /// distance that frames the whole model.
  final double? distance;

  /// The point the camera orbits, in world space. Null is the center of the
  /// framed model.
  final Vector3? target;

  /// The vertical field of view. Null keeps the viewer's own.
  final double? fovRadiansY;

  /// A copy with the given fields replaced.
  ModelView copyWith({
    double? azimuth,
    double? polar,
    double? distance,
    Vector3? target,
    double? fovRadiansY,
  }) => ModelView(
    azimuth: azimuth ?? this.azimuth,
    polar: polar ?? this.polar,
    distance: distance ?? this.distance,
    target: target ?? this.target,
    fovRadiansY: fovRadiansY ?? this.fovRadiansY,
  );

  /// The view a fraction [t] of the way from [a] to [b].
  ///
  /// Azimuth takes the short way around. A field that is null on one side
  /// takes the other side's value, and one that is null on both stays null.
  static ModelView lerp(ModelView a, ModelView b, double t) {
    var turn = (b.azimuth - a.azimuth) % (2 * math.pi);
    if (turn > math.pi) turn -= 2 * math.pi;
    final aTarget = a.target ?? b.target;
    final bTarget = b.target ?? a.target;
    return ModelView(
      azimuth: a.azimuth + turn * t,
      polar: _lerp(a.polar, b.polar, t)!,
      distance: _lerp(a.distance ?? b.distance, b.distance ?? a.distance, t),
      target: aTarget == null ? null : aTarget + (bTarget! - aTarget) * t,
      fovRadiansY: _lerp(
        a.fovRadiansY ?? b.fovRadiansY,
        b.fovRadiansY ?? a.fovRadiansY,
        t,
      ),
    );
  }

  static double? _lerp(double? a, double? b, double t) =>
      a == null || b == null ? null : a + (b - a) * t;

  @override
  bool operator ==(Object other) =>
      other is ModelView &&
      other.azimuth == azimuth &&
      other.polar == polar &&
      other.distance == distance &&
      other.target == target &&
      other.fovRadiansY == fovRadiansY;

  @override
  int get hashCode => Object.hash(
    azimuth,
    polar,
    distance,
    target == null ? null : Object.hash(target!.x, target!.y, target!.z),
    fovRadiansY,
  );

  @override
  String toString() =>
      'ModelView(azimuth: $azimuth, polar: $polar, distance: $distance, '
      'target: $target, fovRadiansY: $fovRadiansY)';
}
