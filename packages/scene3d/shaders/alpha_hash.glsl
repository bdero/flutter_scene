#ifndef ALPHA_HASH_GLSL_
#define ALPHA_HASH_GLSL_

// Scale-adaptive hashed alpha testing (Wyman & McGuire, I3D 2017).
//
// Produces an order-independent, depth-writing stochastic coverage threshold
// anchored in the supplied 3D position (world space when called with
// `v_position`) so the dither pattern stays near pixel scale across camera zoom
// levels.

highp float _AlphaHash2D(highp vec2 p) {
  return fract(1.0e4 * sin(17.0 * p.x + 0.1 * p.y) *
               (0.1 + abs(sin(13.0 * p.y + p.x))));
}

highp float _AlphaHash3D(highp vec3 p) {
  return _AlphaHash2D(vec2(_AlphaHash2D(p.xy), p.z));
}

// Returns a uniform threshold in (0, 1) for surface position `pos`. Call from
// uniform control flow so dFdx/dFdy are well-defined.
float AlphaHashThreshold(highp vec3 pos) {
  highp float max_deriv = max(length(dFdx(pos)), length(dFdy(pos)));
  highp float pix_scale = 1.0 / max(max_deriv, 1e-6);
  highp float log_scale = log2(pix_scale);
  highp vec2 pix_scales = vec2(exp2(floor(log_scale)), exp2(ceil(log_scale)));
  highp vec2 alpha_pair = vec2(
      _AlphaHash3D(floor(pix_scales.x * pos)),
      _AlphaHash3D(floor(pix_scales.y * pos)));
  highp float lerp_factor = fract(log_scale);
  highp float x = (1.0 - lerp_factor) * alpha_pair.x +
                  lerp_factor * alpha_pair.y;
  highp float a = min(lerp_factor, 1.0 - lerp_factor);
  // Invert the triangular CDF of the weighted sum of two uniform random
  // variables so the resulting threshold stays uniformly distributed in [0, 1].
  highp float c0 = (x * x) / max(2.0 * a * (1.0 - a), 1e-6);
  highp float c1 = (x - 0.5 * a) / max(1.0 - a, 1e-6);
  highp float c2 = 1.0 - ((1.0 - x) * (1.0 - x)) / max(2.0 * a * (1.0 - a), 1e-6);
  highp float threshold = (x < a) ? c0 : ((x < 1.0 - a) ? c1 : c2);
  return clamp(threshold, 1e-5, 0.99999);
}

// Discards the fragment when `alpha` falls below the hashed threshold at `pos`.
// Computes the derivative-based threshold unconditionally in uniform control
// flow before any discard.
void ApplyAlphaHash(float alpha, highp vec3 pos) {
  float threshold = AlphaHashThreshold(pos);
  if (alpha <= 0.0 || (alpha < 1.0 && alpha < threshold)) {
    discard;
  }
}

#endif  // ALPHA_HASH_GLSL_
