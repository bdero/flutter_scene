// Composites the screen-space reflection buffer (produced by
// flutter_scene_ssr.frag, possibly at a reduced resolution) over the
// full-resolution linear HDR scene color.
//
// In standard blend mode, ssr_reflection stores premultiplied reflected color
// (rgb = reflected * strength, a = strength). In replaceEnvironmentSpecular
// mode, ssr_reflection stores Fresnel-weighted reflected radiance premultiplied
// by hit coverage (a = hit coverage), and this pass subtracts the occluded
// environment and area-light specular across the hit coverage before adding the
// screen-space hit so dark reflectors are not washed out by unoccluded glare.

#include <texture.glsl>
#include <view_projection.glsl>

uniform sampler2D input_color;
uniform sampler2D ssr_reflection;
uniform sampler2D linear_depth;
uniform sampler2D brdf_lut;
uniform RadianceSampler prefiltered_radiance;

#define MAX_SSR_AREA_LIGHTS 4

uniform CompositeInfo {
  // x is debug view (0 = normal composite; nonzero shows reflection buffer),
  // y = 1 enables environment and area-light specular replacement,
  // z is scene environment intensity, w is active area-light count (0..4).
  vec4 params;
  // xy is projection scale, z is near plane, w is far plane.
  vec4 proj;
  // xy is NDC view axis offset, z = 1 for orthographic, w is unused.
  vec4 proj_offset;
  // Camera basis already rotated by the scene environment transform.
  vec4 env_right;
  vec4 env_up;
  vec4 env_forward;
  // World-space camera position and orthonormal basis for area-light LTC.
  vec4 cam_pos;
  vec4 cam_right;
  vec4 cam_up;
  vec4 cam_forward;
  // x = 1 enables reduced-res 2x2 bilateral upsample, y = 1 marks exact 2x
  // (2*tx, 2*ty) grid alignment, z is max roughness cutoff, w is unused.
  vec4 upsample;
  // Up to MAX_SSR_AREA_LIGHTS area lights, 4 vec4s each.
  // [0] world position xyz and type (1 = rect, 2 = sphere)
  // [1] radiance rgb and inverse range
  // [2] rect world right xyz and width, or sphere radius in x
  // [3] rect world up xyz and height
  vec4 area_lights[16];
}
composite;

in vec2 v_uv;
out vec4 frag_color;

const float kPi = 3.14159265359;

vec3 OctDecode(vec2 e) {
  vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
  float t = max(-n.z, 0.0);
  n.x += n.x >= 0.0 ? -t : t;
  n.y += n.y >= 0.0 ? -t : t;
  return normalize(n);
}

void UnpackSsrMaterial(highp float packed, out float roughness,
                       out float metallic, out vec3 f0) {
  if (packed >= 0.0 && packed < 1.5) {
    roughness = clamp(packed, 0.0, 1.0);
    metallic = 0.0;
    f0 = vec3(0.04);
    return;
  }
  bool high_m = packed < 0.0;
  highp float v = abs(packed) - 2.0;
  float mb = floor(v / 5505024.0);
  v -= mb * 5505024.0;
  float rq = floor(v / 262144.0);
  v -= rq * 262144.0;
  float bq = floor(v / 4096.0);
  v -= bq * 4096.0;
  float gq = floor(v / 64.0);
  float rq_r = v - gq * 64.0;
  roughness = clamp(rq / 20.0, 0.0, 1.0);
  metallic = clamp((mb + (high_m ? 4.0 : 1.0)) / 6.0, 0.0, 1.0);
  vec3 sf0 = clamp(vec3(rq_r, gq, bq) / 63.0, vec3(0.0), vec3(1.0));
  f0 = sf0 * sf0;
}

vec2 DfgLutUv(vec2 uv) { return vec2(uv.x / 3.0, uv.y); }

vec2 LtcLutUv(vec2 uv, float tile) {
  vec2 t = uv * (63.0 / 64.0) + 0.5 / 64.0;
  return vec2((t.x + tile) / 3.0, t.y);
}

vec3 LtcEdgeVector(vec3 v1, vec3 v2) {
  float x = dot(v1, v2);
  float y = abs(x);
  float a = 0.8543985 + (0.4965155 + 0.0145206 * y) * y;
  float b = 3.4175940 + (4.1616724 + y) * y;
  float v = a / b;
  float theta_sintheta =
      x > 0.0 ? v : 0.5 * inversesqrt(max(1.0 - x * x, 1e-7)) - v;
  return cross(v1, v2) * theta_sintheta;
}

float LtcClippedSphere(vec3 f) {
  float l = length(f);
  return max((l * l + f.z) / (l + 1.0), 0.0);
}

float LtcIntegrateRect(vec3 n, vec3 v, highp vec3 p, mat3 inv_m, highp vec3 c0,
                       highp vec3 c1, highp vec3 c2, highp vec3 c3) {
  vec3 tangent = v - n * dot(v, n);
  float len_sq = dot(tangent, tangent);
  vec3 t1;
  if (len_sq > 1e-10) {
    t1 = tangent * inversesqrt(len_sq);
  } else {
    vec3 fallback = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    t1 = normalize(cross(fallback, n));
  }
  mat3 to_cosine = inv_m * transpose(mat3(t1, -cross(n, t1), n));
  vec3 l0 = normalize(to_cosine * (c0 - p));
  vec3 l1 = normalize(to_cosine * (c1 - p));
  vec3 l2 = normalize(to_cosine * (c2 - p));
  vec3 l3 = normalize(to_cosine * (c3 - p));
  vec3 form = LtcEdgeVector(l0, l1) + LtcEdgeVector(l1, l2) +
              LtcEdgeVector(l2, l3) + LtcEdgeVector(l3, l0);
  return LtcClippedSphere(form);
}

float LtcIntegrateSphere(vec3 n, vec3 v, vec3 axis, float sin_alpha,
                         mat3 inv_m) {
  vec3 tangent = v - n * dot(v, n);
  float len_sq = dot(tangent, tangent);
  vec3 t1;
  if (len_sq > 1e-10) {
    t1 = tangent * inversesqrt(len_sq);
  } else {
    vec3 fallback = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    t1 = normalize(cross(fallback, n));
  }
  mat3 to_cosine = inv_m * transpose(mat3(t1, -cross(n, t1), n));
  vec3 up_axis =
      abs(axis.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
  vec3 cap_u = normalize(cross(up_axis, axis)) * sin_alpha;
  vec3 cap_w = cross(cap_u, axis);
  vec3 cap_center = axis * sqrt(max(1.0 - sin_alpha * sin_alpha, 0.0));
  vec3 first = normalize(to_cosine * (cap_center + cap_u));
  vec3 prev = first;
  vec3 form = vec3(0.0);
  for (int k = 1; k < 12; k++) {
    float angle = float(k) * (kPi / 6.0);
    vec3 curr = normalize(
        to_cosine * (cap_center + cap_u * cos(angle) + cap_w * sin(angle)));
    form += LtcEdgeVector(prev, curr);
    prev = curr;
  }
  form += LtcEdgeVector(prev, first);
  return LtcClippedSphere(form);
}

// Joint bilateral upsample thresholds (depth as a fraction of center depth).
const float kBilateralDepthCutoff = 0.12;
const float kBilateralDepthSigma = 0.025;
const float kBilateralNormalExponent = 8.0;
const float kBilateralRoughnessVar = 0.02;
const float kBilateralMetallicVar = 0.08;

// Joint bilateral 2x2 upsample guided by full-res depth, normal, roughness,
// and metallic; single-return, falling back to a single tap at full res.
vec4 SampleBilateralReflection(vec2 uv, out vec4 center_depth_sample,
                               out bool has_center_depth) {
  vec4 result = vec4(0.0);
  has_center_depth = false;
  center_depth_sample = vec4(0.0);
  if (composite.upsample.x <= 0.5) {
    result = texture(ssr_reflection, uv);
  } else {
    ivec2 full_size = textureSize(linear_depth, 0);
    ivec2 trace_size = textureSize(ssr_reflection, 0);
    ivec2 full_px =
        clamp(ivec2(uv * vec2(full_size)), ivec2(0), full_size - ivec2(1));
    center_depth_sample = texelFetch(linear_depth, full_px, 0);
    has_center_depth = true;

    float center_depth = center_depth_sample.r;
    if (center_depth < composite.proj.w) {
      float center_roughness;
      float center_metallic;
      vec3 center_f0;
      UnpackSsrMaterial(center_depth_sample.a, center_roughness,
                        center_metallic, center_f0);
      float max_roughness = composite.upsample.z;
      if (center_roughness < max_roughness - 1e-4) {
        vec3 center_normal = OctDecode(center_depth_sample.gb);
        bool exact_2x = composite.upsample.y > 0.5;
        // Exact 2x DepthDownsampleFragment samples full-res (2*tx, 2*ty), so
        // trace coordinates align at full_px * 0.5 without a 0.5 px shift.
        vec2 t_coord = exact_2x ? vec2(full_px) * 0.5
                                : uv * vec2(trace_size) - vec2(0.5);
        ivec2 base = ivec2(floor(t_coord));
        vec2 frac = clamp(t_coord - vec2(base), vec2(0.0), vec2(1.0));

        vec4 sum = vec4(0.0);
        float weight_sum = 0.0;
        for (int dy = 0; dy <= 1; dy++) {
          float wy = dy == 0 ? (1.0 - frac.y) : frac.y;
          if (wy <= 0.0) {
            continue;
          }
          for (int dx = 0; dx <= 1; dx++) {
            float wx = dx == 0 ? (1.0 - frac.x) : frac.x;
            float w_spatial = wx * wy;
            if (w_spatial <= 0.0) {
              continue;
            }
            ivec2 tp =
                clamp(base + ivec2(dx, dy), ivec2(0), trace_size - ivec2(1));
            ivec2 tap_full_px =
                exact_2x
                    ? min(tp * 2, full_size - ivec2(1))
                    : clamp(ivec2(((vec2(tp) + vec2(0.5)) / vec2(trace_size)) *
                                  vec2(full_size)),
                            ivec2(0), full_size - ivec2(1));
            vec4 tap_depth_sample = texelFetch(linear_depth, tap_full_px, 0);
            if (tap_depth_sample.r >= composite.proj.w) {
              continue;
            }
            float rel_dz = abs(tap_depth_sample.r - center_depth) /
                           max(center_depth, 0.05);
            if (rel_dz > kBilateralDepthCutoff) {
              continue;
            }
            float tap_roughness;
            float tap_metallic;
            vec3 tap_f0;
            UnpackSsrMaterial(tap_depth_sample.a, tap_roughness, tap_metallic,
                              tap_f0);
            if (tap_roughness >= max_roughness - 1e-4) {
              continue;
            }
            vec3 tap_normal = OctDecode(tap_depth_sample.gb);
            float n_dot = max(dot(center_normal, tap_normal), 0.0);
            float w_depth = exp(-rel_dz * rel_dz /
                                (2.0 * kBilateralDepthSigma *
                                 kBilateralDepthSigma));
            float w_normal = pow(n_dot, kBilateralNormalExponent);
            float dr = tap_roughness - center_roughness;
            float dm = tap_metallic - center_metallic;
            float w_mat = exp(-(dr * dr) / kBilateralRoughnessVar -
                              (dm * dm) / kBilateralMetallicVar);
            float w = w_spatial * w_depth * w_normal * w_mat;
            if (w > 1e-5) {
              sum += texelFetch(ssr_reflection, tp, 0) * w;
              weight_sum += w;
            }
          }
        }
        if (weight_sum > 1e-4) {
          result = sum / weight_sum;
        }
      }
    }
  }
  return result;
}

void main() {
  int debug_view = int(composite.params.x + 0.5);
  if (debug_view != 0) {
    vec4 refl = texture(ssr_reflection, v_uv);
    frag_color = vec4(refl.rgb, 1.0);
  } else {
    vec4 center_depth_sample;
    bool has_center_depth;
    vec4 refl = SampleBilateralReflection(v_uv, center_depth_sample,
                                          has_center_depth);
    vec4 base = texture(input_color, v_uv);
    float weight = clamp(refl.a, 0.0, 1.0);
    if (composite.params.y > 0.5) {
      if (weight > 1e-4) {
        vec4 depth_sample = has_center_depth
                                ? center_depth_sample
                                : textureLod(linear_depth, v_uv, 0.0);
        vec3 occluded_spec = vec3(0.0);
        if (depth_sample.r < composite.proj.w) {
          vec3 origin = ViewPositionFromUv(
              v_uv, depth_sample.r, composite.proj.xy, composite.proj_offset.xyz);
          vec3 view_dir = ViewDirectionAt(origin, composite.proj_offset.xyz);
          vec3 normal = OctDecode(depth_sample.gb);
          float roughness;
          float metallic;
          vec3 f0;
          UnpackSsrMaterial(depth_sample.a, roughness, metallic, f0);
          float n_dot_v = clamp(dot(normal, view_dir), 1e-4, 1.0);
          vec3 reflectance = f0;

          if (composite.params.z > 0.0) {
            vec2 f_ab = textureLod(
                brdf_lut, DfgLutUv(clamp(vec2(n_dot_v, roughness), 0.0, 0.99)),
                0.0).rg;
            vec3 fss_ess = reflectance * f_ab.x + f_ab.y;
            vec3 r_view = reflect(-view_dir, normal);
            vec3 r_env = normalize(composite.env_right.xyz * r_view.x +
                                   composite.env_up.xyz * r_view.y +
                                   composite.env_forward.xyz * r_view.z);
            vec3 env_rad =
                SampleRadianceEnv(prefiltered_radiance, r_env, roughness) *
                composite.params.z;
            occluded_spec += env_rad * fss_ess;
          }

          int area_count = int(composite.params.w + 0.5);
          if (area_count > 0) {
            highp vec3 world_pos = composite.cam_pos.xyz +
                                   composite.cam_right.xyz * origin.x +
                                   composite.cam_up.xyz * origin.y +
                                   composite.cam_forward.xyz * origin.z;
            vec3 world_n = normalize(composite.cam_right.xyz * normal.x +
                                     composite.cam_up.xyz * normal.y +
                                     composite.cam_forward.xyz * normal.z);
            vec3 world_v = normalize(composite.cam_right.xyz * view_dir.x +
                                     composite.cam_up.xyz * view_dir.y +
                                     composite.cam_forward.xyz * view_dir.z);
            vec2 ltc_uv = clamp(vec2(roughness, sqrt(1.0 - n_dot_v)), 0.0, 1.0);
            vec4 t1 = textureLod(brdf_lut, LtcLutUv(ltc_uv, 1.0), 0.0);
            vec4 t2 = textureLod(brdf_lut, LtcLutUv(ltc_uv, 2.0), 0.0);
            mat3 inv_m = mat3(vec3(t1.x, 0.0, t1.y), vec3(0.0, 1.0, 0.0),
                              vec3(t1.z, 0.0, t1.w));
            vec3 ltc_spec_color =
                reflectance * t2.x + (vec3(1.0) - reflectance) * t2.y;

            for (int i = 0; i < MAX_SSR_AREA_LIGHTS; i++) {
              if (i >= area_count) {
                break;
              }
              highp vec4 l0 = composite.area_lights[i * 4];
              highp vec4 l1 = composite.area_lights[i * 4 + 1];
              highp vec4 l2 = composite.area_lights[i * 4 + 2];
              highp vec4 l3 = composite.area_lights[i * 4 + 3];
              highp vec3 to_center = l0.xyz - world_pos;
              highp float dist_sq = dot(to_center, to_center);
              highp float factor = dist_sq * l1.w * l1.w;
              float window = clamp(1.0 - factor * factor, 0.0, 1.0);
              if (window <= 0.0) {
                continue;
              }
              if (l0.w < 1.5) {
                highp vec3 half_w = -l2.xyz * (l2.w * 0.5);
                highp vec3 half_h = l3.xyz * (l3.w * 0.5);
                highp vec3 c0 = l0.xyz - half_w - half_h;
                highp vec3 c1 = l0.xyz + half_w - half_h;
                highp vec3 c2 = l0.xyz + half_w + half_h;
                highp vec3 c3 = l0.xyz - half_w + half_h;
                float facing =
                    step(0.0, dot(cross(c1 - c0, c3 - c0), world_pos - c0));
                if (facing > 0.0) {
                  float shape = LtcIntegrateRect(
                      world_n, world_v, world_pos, inv_m, c0, c1, c2, c3);
                  occluded_spec +=
                      l1.rgb * (window * window) * ltc_spec_color * shape;
                }
              } else {
                highp float radius = max(l2.x, 1e-4);
                highp float dist = sqrt(max(dist_sq, 1e-8));
                if (dist > radius * 1.001) {
                  vec3 axis = to_center / dist;
                  float sin_alpha = clamp(radius / dist, 1e-5, 0.9999);
                  float shape = LtcIntegrateSphere(
                      world_n, world_v, axis, sin_alpha, inv_m);
                  occluded_spec +=
                      l1.rgb * (window * window) * ltc_spec_color * shape;
                }
              }
            }
          }
        }
        vec3 replaced =
            max(base.rgb - occluded_spec * weight * base.a, vec3(0.0)) +
            refl.rgb * base.a;
        frag_color = vec4(replaced, base.a);
      } else {
        frag_color = base;
      }
    } else {
      frag_color = vec4(base.rgb * (1.0 - weight) + refl.rgb * base.a, base.a);
    }
  }
}
