#ifndef SURFACE_GRADIENT_GLSL_
#define SURFACE_GRADIENT_GLSL_

// Surface-gradient normal perturbation helpers (Mikkelsen 2020).
//
// Representing normal perturbations as tangent-plane gradients lets height
// maps, tangent-space normal maps, detail layers, and triplanar projections
// compose additively in world space without frame seams or energy loss.

// Screen-space surface gradient from a scalar height field and its derivatives
// with respect to world position.
vec3 SurfaceGradientFromHeightDerivatives(
    vec3 n, vec3 dPdx, vec3 dPdy, float dhdx, float dhdy) {
  vec3 r1 = cross(dPdy, n);
  vec3 r2 = cross(n, dPdx);
  float det = dot(dPdx, r1);
  if (abs(det) < 1e-8) {
    return vec3(0.0);
  }
  return (r1 * dhdx + r2 * dhdy) / det;
}

// Screen-space surface gradient from a scalar height value at world position
// `pos`. Call from uniform control flow so screen-space derivatives are valid.
vec3 SurfaceGradientFromHeight(vec3 n, highp vec3 pos, float height) {
  vec3 dPdx = dFdx(pos);
  vec3 dPdy = dFdy(pos);
  float dhdx = dFdx(height);
  float dhdy = dFdy(height);
  return SurfaceGradientFromHeightDerivatives(n, dPdx, dPdy, dhdx, dhdy);
}

// Converts a decoded tangent-space normal (in [-1, 1], +Z up) into a world
// surface gradient on the tangent frame `(t, b, n)`.
vec3 SurfaceGradientFromTangentNormal(vec3 t, vec3 b, vec3 ts_normal) {
  float nz = max(ts_normal.z, 1e-4);
  vec2 deriv = -ts_normal.xy / nz;
  return deriv.x * t + deriv.y * b;
}

// Projects three tangent-space normal samples (from YZ, XZ, and XY box
// projections) into a single world-space surface gradient weighted by
// `weights` (which should sum to 1). The samples' green axis points up the
// image, and each is read at its TriplanarPlane coordinates (triplanar.glsl).
vec3 SurfaceGradientFromTriplanar(
    vec3 n, vec3 ts_x, vec3 ts_y, vec3 ts_z, vec3 weights) {
  vec3 s = vec3(n.x >= 0.0 ? 1.0 : -1.0,
                n.y >= 0.0 ? 1.0 : -1.0,
                n.z >= 0.0 ? 1.0 : -1.0);
  vec2 gx = -ts_x.xy / max(ts_x.z, 1e-4);
  vec2 gy = -ts_y.xy / max(ts_y.z, 1e-4);
  vec2 gz = -ts_z.xy / max(ts_z.z, 1e-4);
  // Each plane's slopes along its +u and up its image, as world directions
  // (see the TriplanarPlane functions in triplanar.glsl).
  vec3 grad_x = vec3(0.0, gx.y, -s.x * gx.x);
  vec3 grad_y = vec3(s.y * gy.x, 0.0, -gy.y);
  vec3 grad_z = vec3(s.z * gz.x, gz.y, 0.0);
  vec3 raw = grad_x * weights.x + grad_y * weights.y + grad_z * weights.z;
  // Project onto the geometric tangent plane so the result is orthogonal to n.
  return raw - n * dot(raw, n);
}

// Applies an accumulated surface gradient to geometric normal `n`.
vec3 ResolveSurfaceGradient(vec3 n, vec3 gradient, float scale) {
  return normalize(n - gradient * scale);
}

#endif  // SURFACE_GRADIENT_GLSL_
