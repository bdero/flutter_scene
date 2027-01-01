// View-space reconstruction shared by the screen-space occlusion shaders.
//
// The including shader must declare the samplers `linear_depth` and
// `depth_mip1`..`depth_mip3`, and define AO_INFO as the uniform block instance
// whose `proj.xy` holds the projection scale, `proj_offset.xyz` the axis
// offset and orthographic flag (see view_projection.glsl), and `depth_uv` the
// map from depth texture UV to the screen UV its texels were sampled at (xy
// scale, zw offset).

#include <view_projection.glsl>

// The screen UV a depth texel at texture UV [uv] holds. Differs from [uv] when
// the base level subsamples a full-resolution prepass.
highp vec2 DepthSampleUv(highp vec2 uv) {
  return uv * AO_INFO.depth_uv.xy + AO_INFO.depth_uv.zw;
}

// The depth texture UV holding screen UV [uv].
highp vec2 DepthTextureUv(highp vec2 uv) {
  return (uv - AO_INFO.depth_uv.zw) / AO_INFO.depth_uv.xy;
}

// Fetches the full texel (depth in .r, optional octahedral normal in .gb) at
// [uv] from level [level] of the depth chain.
vec4 DepthTexelAtLevel(vec2 uv, int level) {
  if (level <= 0) return textureLod(linear_depth, uv, 0.0);
  if (level == 1) return textureLod(depth_mip1, uv, 0.0);
  if (level == 2) return textureLod(depth_mip2, uv, 0.0);
  return textureLod(depth_mip3, uv, 0.0);
}

// Fetches the view-space depth at [uv] from level [level] of the depth chain.
float DepthAtLevel(vec2 uv, int level) {
  return DepthTexelAtLevel(uv, level).r;
}

// Reconstructs a view-space position from a depth-buffer UV. Camera space
// places the eye at the origin looking down +Z (the convention the depth
// prepass writes), so the stored planar depth is the view-space Z and the
// X/Y follow from the projection.
vec3 ViewPositionAt(vec2 uv, int level) {
  return ViewPositionFromUv(DepthSampleUv(uv), DepthAtLevel(uv, level),
                            AO_INFO.proj.xy, AO_INFO.proj_offset.xyz);
}

vec3 ViewPositionBase(ivec2 coord) {
  ivec2 size = textureSize(linear_depth, 0);
  coord = clamp(coord, ivec2(0), size - ivec2(1));
  float z = texelFetch(linear_depth, coord, 0).r;
  vec2 uv = DepthSampleUv((vec2(coord) + vec2(0.5)) / vec2(size));
  return ViewPositionFromUv(uv, z, AO_INFO.proj.xy, AO_INFO.proj_offset.xyz);
}

// The tangent along one screen axis from the steps to the previous and next
// texel. A step over twice the other, beyond half a texel's footprint [span],
// crosses a discontinuity, so the smaller step wins. Border texels take their
// inward step.
vec3 SurfaceTangent(vec3 before, vec3 after, int index, int count,
                    vec3 axis, highp float span) {
  float a = abs(before.z);
  float b = abs(after.z);
  vec3 tangent = max(a, b) <= 2.0 * min(a, b) + 0.5 * span
      ? (before + after) * 0.5
      : (a < b ? before : after);
  tangent = index == 0 ? after : tangent;
  tangent = index == count - 1 ? before : tangent;
  return count == 1 ? axis : tangent;
}

// Reconstructs the view-space geometric normal from linear depth, with
// central differences on continuous surfaces (avoiding the screen-space grid
// that alternating one-sided steps produce) and the smaller step across a
// depth discontinuity.
// TODO(depth-normals): read prepass normals when the prepass has them, and
// predict each side from two taps in a screen-affine depth (1/z, or z for
// orthographic) so silhouettes and steps on slopes pick the right side.
vec3 ReconstructNormal(vec2 uv, vec3 center) {
  ivec2 size = textureSize(linear_depth, 0);
  ivec2 p = clamp(ivec2(uv * vec2(size)), ivec2(0), size - ivec2(1));
  vec3 center_sample = ViewPositionBase(p);
  vec3 left = ViewPositionBase(p - ivec2(1, 0));
  vec3 right = ViewPositionBase(p + ivec2(1, 0));
  vec3 top = ViewPositionBase(p - ivec2(0, 1));
  vec3 bottom = ViewPositionBase(p + ivec2(0, 1));

  // One step in the base depth grid, including the UV scale used when an
  // odd-sized prepass is subsampled. Orthographic texels do not grow with z.
  highp float depth_k =
      ViewProjectionDepthFactor(center_sample.z, AO_INFO.proj_offset.xyz);
  highp vec2 span =
      abs(2.0 * AO_INFO.proj.xy * depth_k * AO_INFO.depth_uv.xy / vec2(size));
  vec3 dx = SurfaceTangent(center_sample - left, right - center_sample,
                           p.x, size.x, vec3(1.0, 0.0, 0.0), span.x);
  vec3 dy = SurfaceTangent(center_sample - top, bottom - center_sample,
                           p.y, size.y, vec3(0.0, -1.0, 0.0), span.y);

  vec3 normal = normalize(cross(dx, dy));
  // Orthographic view rays are parallel even away from the optical axis.
  vec3 to_eye = AO_INFO.proj_offset.z > 0.5 ? vec3(0.0, 0.0, -1.0) : -center;
  return dot(normal, to_eye) < 0.0 ? -normal : normal;
}
