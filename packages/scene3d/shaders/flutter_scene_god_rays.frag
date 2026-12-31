// Directional volumetric god rays (crepuscular rays) as a full-screen
// post-process. Marches the view ray from the camera to the depth-buffer
// surface, sampling the directional light's cascaded shadow map per step to
// decide where sunlight reaches and what colored casters tint it, and
// accumulates single-scattering with a Henyey-Greenstein phase and
// Beer-Lambert extinction. The in-scattered light is added to the linear-HDR
// scene color before tone mapping.
//
// Runs through the custom-pass API: `input_color` is the scene color,
// `input_depth` the engine's linear (view-space) depth, `input_shadow` the
// cascaded shadow atlas, with PostCameraInfo/PostShadowInfo describing how to
// reconstruct world positions and sample the cascades.

uniform sampler2D input_color;
uniform sampler2D input_depth;
uniform sampler2D input_shadow;

// resolution: (w, h, 1/w, 1/h). frame: (time, -, -, -). Bound by applyShader.
uniform PostFrameInfo {
  vec4 resolution;
  vec4 frame;
}
post_frame;

// projection: (scale x, scale y, near, far), see view_projection.glsl. Then the
// view basis (right, up, forward) with the NDC axis offset in right.w/up.w and
// the orthographic flag in forward.w, and the camera world position.
uniform PostCameraInfo {
  vec4 projection;
  vec4 camera_right;
  vec4 camera_up;
  vec4 camera_forward;
  vec4 camera_position;
}
cam;

// Per-cascade world->light-clip matrices, view-space split distances, the light
// travel direction (xyz) with the cascade count in w, the light color, and the
// cascades' atlas placement (xy one tile's UV extent, z cascades per row, w the
// light's shadow strength). light_color.w is 1 when each cascade has a
// companion tile of colored caster transmittance.
uniform PostShadowInfo {
  mat4 light_space_matrix[4];
  vec4 cascade_splits;
  vec4 light_direction;
  vec4 light_color;
  vec4 cascade_atlas;
}
shadow;

// params0: (intensity, density, anisotropy g, step count).
// params1: (max distance, jitter, -, -). color: rgb tint * the light color.
uniform GodRaysInfo {
  vec4 params0;
  vec4 params1;
  vec4 color;
}
god;

in vec2 v_uv;
out vec4 frag_color;

const float kPi = 3.14159265359;
const int kMaxSteps = 64;
// A small light-clip-space bias so a lit volume sample does not shadow itself
// against the surface that cast into the same texel.
const float kShadowBias = 0.0015;

#include <view_projection.glsl>

// Reconstructs the view-space position at [uv] from the linear depth (the eye
// at the origin looking down +forward; see PostCameraInfo).
vec3 ViewPositionAt(vec2 uv) {
  return ViewPositionFromUv(
      uv, texture(input_depth, uv).r, cam.projection.xy,
      vec3(cam.camera_right.w, cam.camera_up.w, cam.camera_forward.w));
}

// The atlas UV of tile_uv in the cascade tile at grid [cell]. Tiles are
// stored top-down.
vec2 CascadeAtlasUv(vec2 cell, vec2 tile_uv) {
  return (cell + vec2(tile_uv.x, 1.0 - tile_uv.y)) * shadow.cascade_atlas.xy;
}

// The grid cell of cascade tile [index].
vec2 CascadeCell(float index) {
  float cols = max(shadow.cascade_atlas.z, 1.0);
  float row = floor((index + 0.5) / cols);
  return vec2(index - row * cols, row);
}

// Takes the first cascade containing light-clip coordinate LC. Literal
// indices avoid dynamic uniform indexing.
#define FIND_CASCADE(IDX, LC)                    \
  if (!found) {                                  \
    vec4 lc = (LC);                              \
    vec3 p = lc.xyz / lc.w;                      \
    if (abs(p.x) < 1.0 && abs(p.y) < 1.0 &&      \
        p.z >= 0.0 && p.z <= 1.0) {              \
      found = true;                              \
      proj = p;                                  \
      index = float(IDX);                        \
    }                                            \
  }

// Sunlight reaching ray step [fi]. Black in shadow, the nearest colored
// caster's transmittance behind one, white otherwise and outside every
// cascade.
vec3 SunlightAtStep(
    vec4 lc0_0, vec4 dlc_0,
    vec4 lc0_1, vec4 dlc_1,
    vec4 lc0_2, vec4 dlc_2,
    vec4 lc0_3, vec4 dlc_3,
    float fi, int count) {
  vec3 result = vec3(1.0);
  bool found = false;
  vec3 proj = vec3(0.0);
  float index = 0.0;
  if (count > 0) FIND_CASCADE(0, lc0_0 + fi * dlc_0)
  if (count > 1) FIND_CASCADE(1, lc0_1 + fi * dlc_1)
  if (count > 2) FIND_CASCADE(2, lc0_2 + fi * dlc_2)
  if (count > 3) FIND_CASCADE(3, lc0_3 + fi * dlc_3)
  if (found) {
    vec2 tile_uv = clamp(proj.xy * 0.5 + 0.5, vec2(0.001), vec2(0.999));
    float caster =
        textureLod(input_shadow, CascadeAtlasUv(CascadeCell(index), tile_uv),
                   0.0).r;
    if ((proj.z - kShadowBias) > caster) {
      result = vec3(0.0);
    } else if (shadow.light_color.w > 0.5) {
      // The companion tile holds the tint in rgb and the caster's depth in a.
      vec4 tint = textureLod(
          input_shadow,
          CascadeAtlasUv(CascadeCell(index + float(count)), tile_uv), 0.0);
      if (proj.z > tint.a + 1e-4) {
        result = tint.rgb;
      }
    }
  }
  return result;
}

// Interleaved gradient noise (Jimenez), animated by frame time, to jitter the
// ray start and trade banding for fine noise.
float DitherNoise(vec2 frag) {
  vec3 magic = vec3(0.06711056, 0.00583715, 52.9829189);
  return fract(magic.z * fract(dot(frag + post_frame.frame.x, magic.xy)));
}

void main() {
  vec4 scene = texture(input_color, v_uv);

  float density = god.params0.y;
  int steps = int(god.params0.w + 0.5);
  float max_distance = god.params1.x;

  // The ray from the camera to the reconstructed surface (clamped to the fog
  // range). Where no geometry drew (depth at the far plane) the ray still
  // marches the full range, so shafts cross the open sky.
  vec3 view_pos = ViewPositionAt(v_uv);
  vec3 world_end = cam.camera_position.xyz +
                   cam.camera_right.xyz * view_pos.x +
                   cam.camera_up.xyz * view_pos.y +
                   cam.camera_forward.xyz * view_pos.z;
  // Perspective rays leave the eye; orthographic rays enter the volume at the
  // near plane under this pixel.
  vec3 ray_origin = cam.camera_forward.w > 0.5
      ? world_end + cam.camera_forward.xyz * (cam.projection.z - view_pos.z)
      : cam.camera_position.xyz;
  vec3 to_end = world_end - ray_origin;
  float to_end_len = length(to_end);
  float ray_len = min(to_end_len, max_distance);
  vec3 ray_dir = to_end / max(to_end_len, 1e-4);

  float step_len = ray_len / float(steps);
  float offset = DitherNoise(gl_FragCoord.xy) * step_len * god.params1.y;

  // Henyey-Greenstein phase toward the light: brightest looking into the sun.
  vec3 to_sun = -normalize(shadow.light_direction.xyz);
  float cos_theta = dot(ray_dir, to_sun);
  float g = god.params0.z;
  float denom = 1.0 + g * g - 2.0 * g * cos_theta;
  float phase = (1.0 - g * g) / (4.0 * kPi * pow(max(denom, 1e-4), 1.5));

  // Accumulate the lit fraction of the ray. Averaging (rather than a strong
  // Beer-Lambert extinction) keeps the shafts long instead of collapsing all
  // the in-scatter into the first step near the camera; density scales the
  // overall thickness.
  int count = int(shadow.light_direction.w + 0.5);
  // Steps are affine, so each cascade's light-clip position is lc0 + i * dlc.
  vec3 start_pos = ray_origin + ray_dir * offset;
  vec3 step_vec = ray_dir * step_len;
  vec4 lc0_0 = vec4(0.0);
  vec4 dlc_0 = vec4(0.0);
  vec4 lc0_1 = vec4(0.0);
  vec4 dlc_1 = vec4(0.0);
  vec4 lc0_2 = vec4(0.0);
  vec4 dlc_2 = vec4(0.0);
  vec4 lc0_3 = vec4(0.0);
  vec4 dlc_3 = vec4(0.0);
  if (count > 0) {
    lc0_0 = shadow.light_space_matrix[0] * vec4(start_pos, 1.0);
    dlc_0 = shadow.light_space_matrix[0] * vec4(step_vec, 0.0);
  }
  if (count > 1) {
    lc0_1 = shadow.light_space_matrix[1] * vec4(start_pos, 1.0);
    dlc_1 = shadow.light_space_matrix[1] * vec4(step_vec, 0.0);
  }
  if (count > 2) {
    lc0_2 = shadow.light_space_matrix[2] * vec4(start_pos, 1.0);
    dlc_2 = shadow.light_space_matrix[2] * vec4(step_vec, 0.0);
  }
  if (count > 3) {
    lc0_3 = shadow.light_space_matrix[3] * vec4(start_pos, 1.0);
    dlc_3 = shadow.light_space_matrix[3] * vec4(step_vec, 0.0);
  }
  vec3 lit_sum = vec3(0.0);
  for (int i = 0; i < kMaxSteps; i++) {
    if (i >= steps) break;
    lit_sum += SunlightAtStep(
        lc0_0, dlc_0, lc0_1, dlc_1, lc0_2, dlc_2, lc0_3, dlc_3,
        float(i), count);
  }
  vec3 avg_lit = lit_sum / float(steps);

  // The shaft color is the god-rays color directly (default white), not the
  // light's direct radiance: a shadow-only sun (intensityScale 0, all lighting
  // from the IBL) has zero direct color, but its shafts should still show.
  // Additive single-scattering: adds light along the view path; coverage
  // (alpha) is unchanged. Premultiplied HDR, before tone mapping.
  // Shafts fade with the light's shadow strength, reaching none at 0, where
  // the cascades stop rendering and this pass is skipped.
  vec3 in_scatter = god.color.rgb * avg_lit * phase * density * god.params0.x *
                    clamp(shadow.cascade_atlas.w, 0.0, 1.0);
  frag_color = vec4(scene.rgb + in_scatter, scene.a);
}
