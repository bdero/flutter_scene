/// Optical properties for cylindrical hair and fur fibers.
///
/// The weighted strand pass and physical .fmat ribbon shaders share the
/// same reflection, transmission, and internal-reflection model. Pigment
/// still comes from the groom's per-point colors or the ribbon material.
final class StrandFiberMaterial {
  const StrandFiberMaterial({
    this.longitudinalRoughness = .48,
    this.radialRoughness = .53,
    this.cuticleTilt = .07,
    this.indexOfRefraction = 1.55,
    this.transmission = .6,
    this.medullaScatter = 0,
  });

  /// Highlight spread along the fiber, clamped to [0.08, 0.95].
  final double longitudinalRoughness;

  /// Highlight spread around the fiber, clamped to [0.04, 1].
  final double radialRoughness;

  /// Cuticle tilt in radians, clamped to [-0.3, 0.3].
  final double cuticleTilt;

  /// Fiber index of refraction, clamped to [1.01, 2.5].
  final double indexOfRefraction;

  /// Fraction of light available for transmission, clamped to [0, 1].
  final double transmission;

  /// Mix of broad core scattering into transmission, clamped to [0, 1].
  final double medullaScatter;
}
