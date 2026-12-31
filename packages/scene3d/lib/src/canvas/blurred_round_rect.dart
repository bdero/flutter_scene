import 'dart:math' as math;

/// A round rect blurred by a Gaussian, as the closed form Flutter's canvas
/// draws a blurred rect, round rect or circle with
/// (impeller/entity/contents/solid_rrect_like_blur_contents.cc and
/// impeller/compiler/shader_lib/impeller/rrect.glsl), so a shadow drawn here
/// matches one drawn there.
///
/// Everything is in the shape's local units. The shape shader evaluates
/// [coverageAt] per pixel from these values.
final class BlurredRoundRect {
  BlurredRoundRect._(
    this.adjustX,
    this.adjustY,
    this.r1,
    this.exponent,
    this.exponentInv,
    this.sInv,
    this.minEdge,
    this.scale,
    this.pad,
  );

  /// The blur of a [width] by [height] round rect with [radius] corners by
  /// a Gaussian of standard deviation [sigma], or null when it has no area
  /// to blur.
  static BlurredRoundRect? of(
    double width,
    double height,
    double radius,
    double sigma,
  ) {
    // A sigma of zero has no Gaussian to evaluate.
    final blurSigma = math.max(sigma, _closeEnough);
    final pad = blurSigma * math.min(blurSigma / 47.6 + 2.5, 3.5);
    final corner = math.max(
      _closeEnough,
      math.min(radius, 0.5 * math.min(width, height)),
    );
    final s = math.max(blurSigma * math.sqrt2, 1.0);
    final minEdge = math.min(width, height);
    final rMax = 0.5 * minEdge;
    final r0 = math.min(_hypot(corner, s * 1.15), rMax);
    final r1 = math.min(_hypot(corner, s * 2.0), rMax);
    final exponent = 2.0 * r1 / r0;
    final sInv = 1.0 / s;
    // Pull in the long end, which makes it less eccentric.
    final eccentricX = math.exp(-_square(width * sInv * 0.5));
    final eccentricY = math.exp(-_square(height * sInv * 0.5));
    final delta = 1.25 * s * (eccentricX - eccentricY);
    final w = width + math.min(delta, 0.0);
    final h = height + math.max(delta, 0.0);
    final scale = 0.5 * _erf7(sInv * 0.5 * (math.max(w, h) - 0.5 * corner));
    final blur = BlurredRoundRect._(
      w * 0.5 - r1,
      h * 0.5 - r1,
      r1,
      exponent,
      1.0 / exponent,
      sInv,
      minEdge,
      scale,
      pad,
    );
    return blur._isFinite ? blur : null;
  }

  // Impeller's kEhCloseEnough.
  static const double _closeEnough = 1e-3;

  /// Half the adjusted size less [r1], which the distance is measured from.
  final double adjustX, adjustY;

  /// The corner radius the blur rounds to.
  final double r1;

  /// The exponent of the corner's distance, 2 for a circle, and one over it.
  final double exponent, exponentInv;

  /// One over the Gaussian's scaled standard deviation.
  final double sInv;

  /// The shorter side.
  final double minEdge;

  /// The coverage at the middle of a wide shape.
  final double scale;

  /// How far past the shape's edges the blur is drawn.
  final double pad;

  bool get _isFinite =>
      adjustX.isFinite &&
      adjustY.isFinite &&
      r1.isFinite &&
      exponent.isFinite &&
      exponentInv.isFinite &&
      sInv.isFinite &&
      minEdge.isFinite &&
      scale.isFinite;

  /// The coverage, 0 to 1, at ([x], [y]) from the shape's center.
  double coverageAt(double x, double y) {
    final ax = x.abs() - adjustX, ay = y.abs() - adjustY;
    final px = math.max(ax, 0.0), py = math.max(ay, 0.0);
    final positive = math
        .pow(math.pow(px, exponent) + math.pow(py, exponent), exponentInv)
        .toDouble();
    final d = positive + math.min(math.max(ax, ay), 0.0) - r1;
    return scale * (_erf7(sInv * (minEdge + d)) - _erf7(sInv * d));
  }

  static double _square(double x) => x * x;

  static double _hypot(double x, double y) => math.sqrt(x * x + y * y);

  static final double _twoOverSqrtPi = 2.0 / math.sqrt(math.pi);

  // The error function to seven terms, as the canvas approximates it.
  static double _erf7(double x) {
    var v = x * _twoOverSqrtPi;
    final xx = v * v;
    v = v + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (v * xx);
    return v / math.sqrt(1.0 + v * v);
  }
}
