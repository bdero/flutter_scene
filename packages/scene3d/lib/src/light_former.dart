import 'dart:math' as math;

import 'package:vector_math/vector_math.dart';

/// The outline of a [LightFormer].
/// {@category Lighting and environment}
enum LightFormerShape { rectangle, ellipse, ring }

/// A flat glowing card that is baked into a sky's lighting, like a softbox in
/// a photo studio.
///
/// It adds a highlight of its shape to glossy surfaces and lights the scene
/// from its side, and costs nothing once baked. It is never seen itself,
/// casts no shadow, and lights every object as if from far away, so what
/// matters is its direction and how large it looks from the origin.
///
/// Give a `SkyEnvironment` a list of them.
///
/// ```dart
/// scene.skyEnvironment = SkyEnvironment(
///   sky,
///   lightFormers: [
///     LightFormer(position: Vector3(-3, 2, 2), width: 1, height: 3),
///     LightFormer(
///       shape: LightFormerShape.ring,
///       position: Vector3(0, 4, 0),
///       width: 2,
///       height: 2,
///     ),
///   ],
/// );
/// ```
///
/// Call `SkyEnvironment.invalidate` after changing one.
/// {@category Lighting and environment}
class LightFormer {
  /// A card at [position], facing the origin.
  LightFormer({
    required this.position,
    this.shape = LightFormerShape.rectangle,
    this.width = 1.0,
    this.height = 1.0,
    this.roll = 0.0,
    Vector3? color,
    this.intensity = 4.0,
    this.softness = 0.2,
  }) : color = color ?? Vector3(1.0, 1.0, 1.0);

  /// Where the card is, seen from the subject at the origin.
  Vector3 position;

  /// The card's outline.
  LightFormerShape shape;

  /// The card's size, in the same units as [position].
  double width;
  double height;

  /// How far the card is turned about the line to the origin, in radians.
  double roll;

  /// The card's linear color.
  Vector3 color;

  /// Scales [color]. The brightest white on screen is near 1, so a card that
  /// should shine in a reflection wants several times that.
  double intensity;

  /// How much of the card fades out toward its edge, from 0 (hard) to 1.
  double softness;

  /// The card's axes, unit length, across and up it.
  (Vector3 right, Vector3 up) get axes {
    final toward = -position;
    if (toward.length2 < 1e-12) toward.setValues(0.0, 0.0, 1.0);
    toward.normalize();
    final reference = toward.y.abs() > 0.999
        ? Vector3(0.0, 0.0, -1.0)
        : Vector3(0.0, 1.0, 0.0);
    final right = reference.cross(toward)..normalize();
    final up = toward.cross(right);
    if (roll == 0.0) return (right, up);
    final cos = math.cos(roll);
    final sin = math.sin(roll);
    return (right * cos + up * sin, up * cos - right * sin);
  }
}
