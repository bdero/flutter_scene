// Volumetric god rays (crepuscular rays), marched at a fraction of the view's
// size. Marches the view ray from the camera to the depth-buffer surface,
// sampling the directional light's cascaded shadow map per step to decide
// where sunlight reaches and what colored casters tint it, and accumulates
// single-scattering with a Henyey-Greenstein phase. Spots that ask add their
// cones the same way, and point lights that ask add a glow with no march.
// flutter_scene_god_rays_composite.frag adds the result to the scene color.
//
// Runs through the custom-pass API: `input_depth` is the engine's linear
// (view-space) depth and `input_shadow` the shadow atlas, with
// PostCameraInfo/PostShadowInfo describing how to reconstruct world positions
// and sample the cascades. Writes the in-scattered light in rgb and the depth
// it marched to in a.

uniform sampler2D input_depth;
uniform sampler2D input_shadow;
// The scene's light table, twelve texels a row (see punctual_lights.dart).
uniform highp sampler2D punctual_lights;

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

// The spots to march and the point lights to draw: each one's row in
// punctual_lights and its scattering strength.
// params: (spot count, steps per spot, point light count, -).
uniform GodRaysLightInfo {
  vec4 rows;
  vec4 scattering;
  vec4 point_rows;
  vec4 point_scattering;
  vec4 params;
}
spots;

in vec2 v_uv;
out vec4 frag_color;

const int kMaxSteps = 64;
const int kMaxSpots = 4;
const int kMaxPoints = 4;
const int kMaxSpotSteps = 32;
// A small light-clip-space bias so a lit volume sample does not shadow itself
// against the surface that cast into the same texel.
const float kShadowBias = 0.0015;

#include <scattering.glsl>
#include <spot_cookie.glsl>
#include <view_projection.glsl>

// What a half float holds, which is what the marched depth is stored in.
const float kMaxStoredDepth = 60000.0;

// Reconstructs the view-space position at [uv] from its linear depth (the eye
// at the origin looking down +forward; see PostCameraInfo).
vec3 ViewPositionAt(vec2 uv, float linear_depth) {
  return ViewPositionFromUv(
      uv, linear_depth, cam.projection.xy,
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

vec4 LightTexel(float row, int col) {
  return texelFetch(punctual_lights, ivec2(col, int(row + 0.5)), 0);
}

// A light profile's texel, twelve to a row of the light table.
highp vec4 LightProfileTexel(int first_row, int texel) {
  int line = texel / 12;
  return texelFetch(punctual_lights, ivec2(texel - line * 12, first_row + line),
                    0);
}

#include <light_profile.glsl>

// The stretch of the ray origin + t * dir, t in [0, max_t], inside the cone
// around [axis] from [apex] whose half angle has cosine [cos_outer], as
// (start, end). Empty when end <= start.
vec2 RayConeRange(vec3 origin, vec3 dir, float max_t, vec3 apex, vec3 axis,
                  float cos_outer) {
  vec3 co = origin - apex;
  float c2 = cos_outer * cos_outer;
  float dv = dot(dir, axis);
  float cv = dot(co, axis);
  // Inside both nappes where a t^2 + b t + c >= 0. The lit one also has
  // cv + dv t >= 0.
  float a = dv * dv - c2;
  a = a < 0.0 ? min(a, -1e-6) : max(a, 1e-6);
  float b = 2.0 * (dv * cv - c2 * dot(dir, co));
  float c = cv * cv - c2 * dot(co, co);
  float disc = b * b - 4.0 * a * c;
  vec2 range = vec2(0.0);
  // The distance at which the ray crosses the apex's plane.
  float apex_t = -cv / (abs(dv) > 1e-6 ? dv : 1e-6);
  if (disc < 0.0) {
    // No crossing. A ray steeper than the cone is inside throughout.
    if (a > 0.0) {
      range = dv > 0.0 ? vec2(apex_t, max_t) : vec2(0.0, apex_t);
    }
  } else {
    float root = sqrt(disc);
    float t1 = (-b - root) / (2.0 * a);
    float t2 = (-b + root) / (2.0 * a);
    float lo = min(t1, t2);
    float hi = max(t1, t2);
    if (a < 0.0) {
      // Inside between the crossings, in one nappe or the other.
      if (cv + dv * 0.5 * (lo + hi) > 0.0) {
        range = vec2(lo, hi);
      }
    } else {
      // Inside outside the crossings, the lit nappe on the side dv heads to.
      range = dv > 0.0 ? vec2(hi, max_t) : vec2(0.0, lo);
    }
  }
  return vec2(max(range.x, 0.0), min(range.y, max_t));
}

// The light the spot in table row [row] scatters toward the eye along the
// ray, before the fog's density. [noise] in [0, 1) offsets the samples.
vec3 SpotInScatter(float row, vec3 origin, vec3 dir, float max_t, float g,
                   float noise) {
  vec3 sum = vec3(0.0);
  vec4 l0 = LightTexel(row, 0);  // position, type
  vec4 l1 = LightTexel(row, 1);  // color, inverse range
  vec4 l2 = LightTexel(row, 2);  // direction, cone scale
  vec4 l3 = LightTexel(row, 3);  // cone offset, shadow slot, falloff, radius
  vec3 axis = normalize(l2.xyz);
  // The cone ramp is cos * scale + offset, zero at the outer cone.
  float cos_outer = -l3.x / max(l2.w, 1e-4);
  float reach = l1.w > 0.0 ? min(max_t, length(l0.xyz - origin) + 1.0 / l1.w)
                           : max_t;
  vec2 range = cos_outer > 0.05
      ? RayConeRange(origin, dir, reach, l0.xyz, axis, cos_outer)
      : vec2(0.0, reach);
  if (range.y > range.x) {
    int steps = int(spots.params.y + 0.5);
    float step_len = (range.y - range.x) / float(steps);
    vec3 start = origin + dir * (range.x + noise * step_len);
    vec4 cookie = LightTexel(row, 10);
    bool has_cookie = cookie.x >= 0.5 && cookie.w > 0.0;
    bool has_shadow = l3.y > -0.5;
    // A light with a profile carries a quarter on its type.
    bool has_profile = l0.w - 2.0 > 0.125;
    vec4 profile = has_profile ? LightTexel(row, 11) : vec4(0.0);
    mat4 m = mat4(1.0);
    vec4 rect = vec4(0.0);
    vec4 shadow_params = vec4(0.0);
    if (has_cookie || has_shadow) {
      m = mat4(LightTexel(row, 4), LightTexel(row, 5), LightTexel(row, 6),
               LightTexel(row, 7));
      rect = LightTexel(row, 8);
      shadow_params = LightTexel(row, 9);
    }
    // Steps are affine, so the clip position is clip0 + i * dclip.
    vec4 clip0 = m * vec4(start, 1.0);
    vec4 dclip = m * vec4(dir * step_len, 0.0);
    float radius2 = max(l3.w * l3.w, 0.01);
    for (int i = 0; i < kMaxSpotSteps; i++) {
      if (i >= steps) break;
      float fi = float(i);
      vec3 from_light = start + dir * (step_len * fi) - l0.xyz;
      float dist_sq = dot(from_light, from_light);
      vec3 travel = from_light * inversesqrt(max(dist_sq, 1e-8));
      // The lit shader's windowed falloff and cone ramp.
      float factor = dist_sq * l1.w * l1.w;
      float window = clamp(1.0 - factor * factor, 0.0, 1.0);
      float cone = clamp(dot(axis, travel) * l2.w + l3.x, 0.0, 1.0);
      // Inside the outer cone a profile is the whole falloff, as it is on
      // surfaces.
      float angular = cone * cone;
      if (has_profile && cone > 0.0) {
        angular = LightProfileIntensity(int(profile.x + 0.5), l2.xyz,
                                        profile.yzw, travel);
      }
      float light = window * window * angular /
                    max(pow(max(dist_sq, radius2), l3.z * 0.5), 1e-4);
      if (light > 0.0 && (has_cookie || has_shadow)) {
        vec4 clip = clip0 + fi * dclip;
        if (clip.w > 0.0) {
          vec3 proj = clip.xyz / clip.w;
          vec2 uv = proj.xy * 0.5 + 0.5;
          bool inside = uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 &&
                        uv.y <= 1.0;
          if (has_cookie) {
            light *= inside ? SpotCookieMask(cookie, uv) : 0.0;
          }
          if (has_shadow && inside && proj.z >= 0.0 && proj.z <= 1.0) {
            float half_texel = 0.5 * shadow_params.w;
            vec2 cuv = clamp(uv, vec2(half_texel), vec2(1.0 - half_texel));
            // Tiles are stored top-down.
            vec2 atlas_uv = rect.xy + vec2(cuv.x, 1.0 - cuv.y) * rect.zw;
            float caster = textureLod(input_shadow, atlas_uv, 0.0).r;
            light *= (proj.z - shadow_params.x) <= caster ? 1.0 : 0.0;
          }
        } else if (has_cookie) {
          light = 0.0;
        }
      }
      sum += light * Phase(dot(-dir, travel), g);
    }
    sum *= l1.rgb * step_len;
  }
  return sum;
}

// The light the point light in table row [row] scatters toward the eye along
// the ray, before the fog's density, with no march. Along a straight ray the
// inverse-square falloff integrates to an arctangent. A light with a range
// has what it would give at that range taken off, so the glow ends there
// with no edge. Shadows do not cut it.
vec3 PointInScatter(float row, vec3 origin, vec3 dir, float max_t, float g) {
  vec3 result = vec3(0.0);
  vec4 l0 = LightTexel(row, 0);  // position, type
  vec4 l1 = LightTexel(row, 1);  // color, inverse range
  vec4 l3 = LightTexel(row, 3);  // -, -, falloff, radius
  vec3 to_light = l0.xyz - origin;
  // Where the ray passes closest, and how far off the light is there. The
  // source radius floors it, so the light itself is not a spike.
  float tc = dot(to_light, dir);
  float h2 = max(dot(to_light, to_light) - tc * tc, max(l3.w * l3.w, 1e-3));
  float h = sqrt(h2);
  float t0 = 0.0;
  float t1 = max_t;
  float at_range = 0.0;
  if (l1.w > 0.0) {
    // The stretch of the ray inside the light's range.
    float half_chord2 = 1.0 / (l1.w * l1.w) - h2;
    float half_chord = sqrt(max(half_chord2, 0.0));
    t0 = max(t0, tc - half_chord);
    t1 = min(t1, tc + half_chord);
    at_range = l1.w * l1.w;
  }
  if (t1 > t0) {
    float lit = (atan((t1 - tc) / h) - atan((t0 - tc) / h)) / h -
                (t1 - t0) * at_range;
    // The light crosses the ray at right angles where it is strongest.
    result = l1.rgb * max(lit, 0.0) * Phase(0.0, g);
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
  float linear_depth = texture(input_depth, v_uv).r;

  float density = god.params0.y;
  int steps = int(god.params0.w + 0.5);
  float max_distance = god.params1.x;

  // The ray from the camera to the reconstructed surface (clamped to the fog
  // range). Where no geometry drew (depth at the far plane) the ray still
  // marches the full range, so shafts cross the open sky.
  vec3 view_pos = ViewPositionAt(v_uv, linear_depth);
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

  // Brightest looking into the sun.
  vec3 to_sun = -normalize(shadow.light_direction.xyz + vec3(0.0, 1e-6, 0.0));
  float g = god.params0.z;
  float phase = Phase(dot(ray_dir, to_sun), g);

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
  // Shafts fade with the light's shadow strength, reaching none at 0, where
  // the cascades stop rendering and this pass is skipped.
  vec3 in_scatter = god.color.rgb * avg_lit * phase * density * god.params0.x *
                    clamp(shadow.cascade_atlas.w, 0.0, 1.0);

  // The spots add what their own radiance scatters over the distance the ray
  // spends in each cone, shaped by their shadows and cookies as surfaces are.
  int spot_count = int(spots.params.x + 0.5);
  float noise = DitherNoise(gl_FragCoord.xy) * god.params1.y;
  vec3 spot_scatter = vec3(0.0);
  for (int s = 0; s < kMaxSpots; s++) {
    if (s >= spot_count) break;
    float row = s == 0 ? spots.rows.x
        : (s == 1 ? spots.rows.y : (s == 2 ? spots.rows.z : spots.rows.w));
    float strength = s == 0 ? spots.scattering.x
        : (s == 1 ? spots.scattering.y
                  : (s == 2 ? spots.scattering.z : spots.scattering.w));
    spot_scatter +=
        strength * SpotInScatter(row, ray_origin, ray_dir, ray_len, g, noise);
  }
  int point_count = int(spots.params.z + 0.5);
  for (int p = 0; p < kMaxPoints; p++) {
    if (p >= point_count) break;
    float row = p == 0 ? spots.point_rows.x
        : (p == 1 ? spots.point_rows.y
                  : (p == 2 ? spots.point_rows.z : spots.point_rows.w));
    float strength = p == 0 ? spots.point_scattering.x
        : (p == 1 ? spots.point_scattering.y
                  : (p == 2 ? spots.point_scattering.z
                            : spots.point_scattering.w));
    spot_scatter +=
        strength * PointInScatter(row, ray_origin, ray_dir, ray_len, g);
  }
  in_scatter += spot_scatter * density * god.params0.x;
  frag_color = vec4(in_scatter, min(linear_depth, kMaxStoredDepth));
}
