#ifndef TRIPLANAR_GLSL_
#define TRIPLANAR_GLSL_

#include <surface_gradient.glsl>

// Seamless world- or object-space triplanar texture and normal sampling.
//
// Projects a 2D texture onto the three cardinal planes (YZ, XZ, XY) and blends
// by a power-sharpened normal weight. Normal maps are blended in world space
// via surface gradients so transitions across corners remain free of seams.
//
// Seen from outside the surface, every plane draws the texture upright and
// unmirrored, its top toward +Y on a wall and toward -Z on a floor or a
// ceiling.

// Normalized triplanar blend weights for surface normal `normal`. Higher
// `sharpness` narrows the blend band between projection axes.
vec3 TriplanarWeights(vec3 normal, float sharpness) {
  vec3 w = pow(max(abs(normal), vec3(1e-5)), vec3(max(sharpness, 0.01)));
  return w / max(w.x + w.y + w.z, 1e-5);
}

// The side of each axis `normal` faces, 1 or -1.
vec3 TriplanarSide(vec3 normal) {
  return vec3(normal.x >= 0.0 ? 1.0 : -1.0,
              normal.y >= 0.0 ? 1.0 : -1.0,
              normal.z >= 0.0 ? 1.0 : -1.0);
}

// Texture coordinates for `position` on the plane across each axis, for a
// surface facing `side` (see TriplanarSide). v grows down the image, so it
// runs against +Y on a wall. SurfaceGradientFromTriplanar lays a normal map's
// slopes along these same directions.
highp vec2 TriplanarPlaneX(highp vec3 position, vec3 side) {
  return vec2(-side.x * position.z, -position.y);
}

highp vec2 TriplanarPlaneY(highp vec3 position, vec3 side) {
  return vec2(side.y * position.x, position.z);
}

highp vec2 TriplanarPlaneZ(highp vec3 position, vec3 side) {
  return vec2(side.z * position.x, -position.y);
}

// A tangent-space normal map texel in [-1, 1], with a flat texel (128) at
// exactly zero.
vec3 TriplanarNormalTexel(sampler2D normal_tex, highp vec2 uv) {
  return texture(normal_tex, uv).xyz * 255. / 127. - 128. / 127.;
}

// Samples a 2D texture using triplanar projection at `position` with `normal`,
// tiling at `scale` repeats per unit and blending with `sharpness`.
vec4 SampleTriplanar(
    sampler2D tex, highp vec3 position, vec3 normal, float scale,
    float sharpness) {
  vec3 w = TriplanarWeights(normal, sharpness);
  highp vec3 p = position * scale;
  vec3 s = TriplanarSide(normal);
  return texture(tex, TriplanarPlaneX(p, s)) * w.x +
         texture(tex, TriplanarPlaneY(p, s)) * w.y +
         texture(tex, TriplanarPlaneZ(p, s)) * w.z;
}

// Samples a tangent-space normal map with triplanar projection and returns a
// unit perturbed normal in the same space as `normal`. The map's green axis
// points up the image.
vec3 SampleTriplanarNormal(
    sampler2D normal_tex, highp vec3 position, vec3 normal, float scale,
    float sharpness, float strength) {
  vec3 n = normalize(normal);
  vec3 w = TriplanarWeights(n, sharpness);
  highp vec3 p = position * scale;
  vec3 s = TriplanarSide(n);
  vec3 ts_x = TriplanarNormalTexel(normal_tex, TriplanarPlaneX(p, s));
  vec3 ts_y = TriplanarNormalTexel(normal_tex, TriplanarPlaneY(p, s));
  vec3 ts_z = TriplanarNormalTexel(normal_tex, TriplanarPlaneZ(p, s));
  vec3 grad = SurfaceGradientFromTriplanar(n, ts_x, ts_y, ts_z, w);
  return ResolveSurfaceGradient(n, grad, strength);
}

#endif  // TRIPLANAR_GLSL_
