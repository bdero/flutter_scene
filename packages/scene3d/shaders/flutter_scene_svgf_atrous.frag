#version 460 core

// Shared SVGF edge-stopping a-trous spatial wavelet filter
// (Schied et al. 2017, section 4.3).
//
// Runs iteratively with step sizes 1, 2, 4, ... using depth-gradient, optional
// normal, and Gaussian-prefiltered luminance variance edge stopping. When the
// pixel has low history length (h < 4, e.g. right after disocclusion), boosts
// variance from the local 3x3 spatial neighborhood so disoccluded areas are
// filtered cleanly instead of flickering.
//
// Writes filtered signal to location 0 and propagated moments (with updated
// variance) to location 1.

precision highp float;

#include <interleaved_gradient_noise.glsl>
#include <octahedral.glsl>
#include <ssao_depth_pack.glsl>

// Decodes a view-space normal octahedral-packed into [-1, 1] by
// LinearDepthNormalFragment (distinct from octahedral.glsl's [0, 1] bent
// normal packing used by pack_mode == 2).
vec3 DecodeDepthNormal(vec2 e) {
  vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
  float t = max(-n.z, 0.0);
  n.x += n.x >= 0.0 ? -t : t;
  n.y += n.y >= 0.0 ? -t : t;
  return normalize(n);
}

uniform SvgfAtrousInfo {
  vec4 texel_step;  // xy: 1/width, 1/height, z: step_size (1, 2, 4...), w: has_normals
  vec4 weights;     // x: phi_color, y: phi_normal, z: phi_depth, w: luma_mode (0=rgb, 1=red)
  vec4 output_mode; // x: pack_mode (0=raw, 1=ao_depth, 2=ao_bent, 3=ssgi_alpha), y: orthographic, zw: unused
} info;

uniform sampler2D signal_tex;
uniform sampler2D moments_tex;
uniform sampler2D linear_depth;

in vec2 v_uv;

layout(location = 0) out vec4 out_color;
layout(location = 1) out vec4 out_moments;

float SignalLuminance(vec4 v) {
  if (info.weights.w > 0.5 && info.weights.w < 1.5) {
    return v.r;
  }
  return dot(max(v.rgb, vec3(0.0)), vec3(0.2126, 0.7152, 0.0722));
}

float KernelWeight(int dx, int dy) {
  int ax = abs(dx);
  int ay = abs(dy);
  if (ax == 0 && ay == 0) return 0.25;
  if (ax + ay == 1) return 0.125;
  return 0.0625;
}

void main() {
  vec2 texel = info.texel_step.xy;
  float step_size = max(info.texel_step.z, 1.0);
  bool has_normals = info.texel_step.w > 0.5;

  vec4 center_color = textureLod(signal_tex, v_uv, 0.0);
  vec4 center_moments = textureLod(moments_tex, v_uv, 0.0);
  vec4 center_depth_sample = textureLod(linear_depth, v_uv, 0.0);
  float center_d = center_depth_sample.r;
  vec3 center_n = has_normals ? DecodeDepthNormal(center_depth_sample.gb) : vec3(0.0, 0.0, -1.0);
  float center_luma = SignalLuminance(center_color);

  // Depth gradient across immediate neighbors for slope-aware edge stopping.
  float d_dx = abs(textureLod(linear_depth, v_uv + vec2(texel.x, 0.0), 0.0).r - center_d);
  float d_dy = abs(textureLod(linear_depth, v_uv + vec2(0.0, texel.y), 0.0).r - center_d);
  float depth_grad = max(max(d_dx, d_dy), max(abs(center_d) * 0.004, 1e-4));

  // 3x3 Gaussian-filtered variance + disocclusion spatial variance bootstrap.
  float filtered_var = 0.0;
  float spatial_m1 = 0.0;
  float spatial_m2 = 0.0;
  float spatial_w = 0.0;
  for (int dy = -1; dy <= 1; dy++) {
    for (int dx = -1; dx <= 1; dx++) {
      vec2 tap_uv = clamp(v_uv + vec2(float(dx), float(dy)) * texel, vec2(0.0), vec2(1.0));
      float kw = KernelWeight(dx, dy);
      filtered_var += textureLod(moments_tex, tap_uv, 0.0).z * kw;
      if (center_moments.w < 4.0) {
        float tap_d = textureLod(linear_depth, tap_uv, 0.0).r;
        if (abs(tap_d - center_d) <= depth_grad * 4.0) {
          float tl = SignalLuminance(textureLod(signal_tex, tap_uv, 0.0));
          spatial_m1 += tl * kw;
          spatial_m2 += tl * tl * kw;
          spatial_w += kw;
        }
      }
    }
  }
  if (center_moments.w < 4.0 && spatial_w > 1e-4) {
    float sm1 = spatial_m1 / spatial_w;
    float sm2 = spatial_m2 / spatial_w;
    float spatial_var = max(0.0, sm2 - sm1 * sm1);
    filtered_var = max(filtered_var, spatial_var);
  }

  float phi_color = max(info.weights.x, 0.01);
  float phi_normal = max(info.weights.y, 1.0);
  float phi_depth = max(info.weights.z, 0.01);
  float luma_denom = phi_color * sqrt(max(filtered_var, 0.0)) + 1e-4;

  const float kCenterWeight = 0.25;
  vec4 sum_color = center_color * kCenterWeight;
  float sum_var = center_moments.z * (kCenterWeight * kCenterWeight);
  float sum_w = kCenterWeight;

  for (int dy = -1; dy <= 1; dy++) {
    for (int dx = -1; dx <= 1; dx++) {
      if (dx == 0 && dy == 0) {
        continue;
      }
      vec2 offset = vec2(float(dx), float(dy)) * step_size;
      vec2 tap_uv = clamp(v_uv + offset * texel, vec2(0.0), vec2(1.0));
      vec4 tap_depth_sample = textureLod(linear_depth, tap_uv, 0.0);
      float tap_d = tap_depth_sample.r;
      float w_z = exp(-abs(center_d - tap_d) / (phi_depth * depth_grad * length(offset) + 1e-4));

      float w_n = 1.0;
      if (has_normals) {
        vec3 tap_n = DecodeDepthNormal(tap_depth_sample.gb);
        w_n = pow(max(dot(center_n, tap_n), 0.0), phi_normal);
      }

      vec4 tap_color = textureLod(signal_tex, tap_uv, 0.0);
      float tap_luma = SignalLuminance(tap_color);
      float w_l = exp(-abs(center_luma - tap_luma) / luma_denom);

      float w = KernelWeight(dx, dy) * w_z * w_n * w_l;
      sum_color += tap_color * w;
      sum_var += textureLod(moments_tex, tap_uv, 0.0).z * (w * w);
      sum_w += w;
    }
  }

  vec4 result = sum_color / max(sum_w, 1e-5);
  float out_var = sum_var / max(sum_w * sum_w, 1e-5);

  int pack_mode = int(info.output_mode.x + 0.5);
  if (pack_mode > 0) {
    float dither = (InterleavedGradientNoise(gl_FragCoord.xy) - 0.5) / 255.0;
    if (pack_mode == 1) {
      result.ba = PackOcclusionDepth(center_d);
      result.r = clamp(result.r + dither, 0.0, 1.0);
    } else if (pack_mode == 2) {
      result.ba = OctEncode(OctDecode(result.ba));
      result.r = clamp(result.r + dither, 0.0, 1.0);
    } else if (pack_mode == 3) {
      result.a = clamp(result.a + dither, 0.0, 1.0);
    }
  }

  out_color = result;
  out_moments = vec4(center_moments.xy, out_var, center_moments.w);
}
