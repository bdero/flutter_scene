#ifndef TRIPLANAR_GLSL_
#define TRIPLANAR_GLSL_

#include <surface_gradient.glsl>

// Seamless world- or object-space triplanar texture and normal sampling.
//
// Projects a 2D texture onto the three cardinal planes (YZ, XZ, XY) and blends
// by a power-sharpened normal weight. Normal maps are blended in world space
// via surface gradients so transitions across corners remain free of seams.

// Normalized triplanar blend weights for surface normal `normal`. Higher
// `sharpness` narrows the blend band between projection axes.
vec3 TriplanarWeights(vec3 normal, float sharpness) {
  vec3 w = pow(max(abs(normal), vec3(1e-5)), vec3(max(sharpness, 0.01)));
  return w / max(w.x + w.y + w.z, 1e-5);
}

// Samples a 2D texture using triplanar projection at `position` with `normal`,
// tiling at `scale` repeats per unit and blending with `sharpness`.
vec4 SampleTriplanar(
    sampler2D tex, highp vec3 position, vec3 normal, highp float scale,
    float sharpness) {
  vec3 w = TriplanarWeights(normal, sharpness);
  highp vec3 p = position * scale;
  vec3 s = vec3(normal.x >= 0.0 ? 1.0 : -1.0,
                normal.y >= 0.0 ? 1.0 : -1.0,
                normal.z >= 0.0 ? 1.0 : -1.0);
  highp vec2 uv_x = vec2(-s.x * p.z, p.y);
  highp vec2 uv_y = vec2(p.x, -s.y * p.z);
  highp vec2 uv_z = vec2(s.z * p.x, p.y);
  return texture(tex, uv_x) * w.x +
         texture(tex, uv_y) * w.y +
         texture(tex, uv_z) * w.z;
}

// The built-in base-color mapping uses the unflipped normal so an alpha mask
// samples the same texel from the camera and from a shadow pass.
vec4 SampleTriplanarBaseColor(
    sampler2D tex, highp vec3 position, vec3 normal, highp float scale) {
  float n2 = dot(normal, normal);
  vec3 n = n2 > 1e-5 ? normal * inversesqrt(n2) : vec3(0.0, 1.0, 0.0);
  return SampleTriplanar(tex, position, n, scale, 4.0);
}

// Samples a tangent-space normal map with triplanar projection and returns a
// unit perturbed normal in the same space as `normal`.
vec3 SampleTriplanarNormal(
    sampler2D normal_tex, highp vec3 position, vec3 normal, float scale,
    float sharpness, float strength) {
  vec3 n = normalize(normal);
  vec3 w = TriplanarWeights(n, sharpness);
  highp vec3 p = position * scale;
  vec3 s = vec3(n.x >= 0.0 ? 1.0 : -1.0,
                n.y >= 0.0 ? 1.0 : -1.0,
                n.z >= 0.0 ? 1.0 : -1.0);
  highp vec2 uv_x = vec2(-s.x * p.z, p.y);
  highp vec2 uv_y = vec2(p.x, -s.y * p.z);
  highp vec2 uv_z = vec2(s.z * p.x, p.y);
  vec3 ts_x = texture(normal_tex, uv_x).xyz * 2.0 - 1.0;
  vec3 ts_y = texture(normal_tex, uv_y).xyz * 2.0 - 1.0;
  vec3 ts_z = texture(normal_tex, uv_z).xyz * 2.0 - 1.0;
  vec3 grad = SurfaceGradientFromTriplanar(n, ts_x, ts_y, ts_z, w);
  return ResolveSurfaceGradient(n, grad, strength);
}

#endif  // TRIPLANAR_GLSL_
