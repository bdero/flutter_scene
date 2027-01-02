#version 460 core

// Shared SVGF temporal reprojection and variance accumulation pass
// (Schied et al. 2017, "Spatiotemporal Variance-Guided Filtering").
//
// Reprojects the previous frame's filtered signal and luminance moments using
// motion vectors and camera reprojection, rejects disocclusions via depth and
// optional view-space normal checks (2x2 bilateral tap), accumulates history
// length, and emits both the temporally integrated signal (location 0) and
// (mu1, mu2, variance, history_length) moments (location 1).

precision highp float;

#include <motion_vectors.glsl>

// Decodes a view-space normal octahedral-packed into [-1, 1] by
// LinearDepthNormalFragment.
vec3 DecodeDepthNormal(vec2 e) {
  vec3 n = vec3(e, 1.0 - abs(e.x) - abs(e.y));
  float t = max(-n.z, 0.0);
  n.x += n.x >= 0.0 ? -t : t;
  n.y += n.y >= 0.0 ? -t : t;
  return normalize(n);
}

uniform SvgfTemporalInfo {
  mat4 current_to_previous_view_projection;
  vec4 projection_params; // xy: projection scale, z: far, w: near
  vec4 jitter_params;     // xy: current jitter NDC, zw: previous jitter NDC
  vec4 projection_offset; // xy: NDC axis offset, z: 1 ortho, w: has velocity tex
  vec4 screen_size;       // xy: width, height, zw: 1/width, 1/height
  vec4 blend_params;      // x: alpha_color, y: alpha_moments, z: depth_threshold, w: normal_threshold
  vec4 flags;             // x: has_history, y: has_normals, z: luma_mode (0=rgb, 1=red, 2=rgb+alpha), w: max_history
} info;

uniform sampler2D current_signal;
uniform sampler2D history_signal;
uniform sampler2D history_moments;
uniform sampler2D current_depth;
uniform sampler2D previous_depth;
uniform sampler2D velocity_texture;

in vec2 v_uv;

layout(location = 0) out vec4 out_color;
layout(location = 1) out vec4 out_moments;

float SignalLuminance(vec4 v) {
  if (info.flags.z > 0.5 && info.flags.z < 1.5) {
    return v.r;
  }
  return dot(max(v.rgb, vec3(0.0)), vec3(0.2126, 0.7152, 0.0722));
}

bool IsSurface(float d) {
  return d >= info.projection_params.w && d < info.projection_params.z;
}

bool ConsistentTap(
    float curr_depth,
    float expected_prev_depth,
    vec3 curr_normal,
    bool has_normals,
    vec4 prev_depth_sample,
    float depth_thresh,
    float normal_thresh) {
  float prev_d = prev_depth_sample.r;
  if (!IsSurface(prev_d)) {
    return false;
  }
  float rel = abs(prev_d - expected_prev_depth) / max(abs(curr_depth), 0.25);
  if (rel > depth_thresh) {
    return false;
  }
  if (has_normals) {
    vec3 prev_n = DecodeDepthNormal(prev_depth_sample.gb);
    if (dot(curr_normal, prev_n) < normal_thresh) {
      return false;
    }
  }
  return true;
}

void main() {
  vec4 curr = textureLod(current_signal, v_uv, 0.0);
  float luma = SignalLuminance(curr);
  vec4 curr_depth_sample = textureLod(current_depth, v_uv, 0.0);
  float curr_d = curr_depth_sample.r;
  bool has_normals = info.flags.y > 0.5;
  vec3 curr_n = has_normals ? DecodeDepthNormal(curr_depth_sample.gb) : vec3(0.0, 0.0, -1.0);

  if (info.flags.x < 0.5 || !IsSurface(curr_d)) {
    out_color = curr;
    out_moments = vec4(luma, luma * luma, 0.0, 1.0);
  } else {

    float expected_prev_d;
    bool reproj_ok;
    vec2 camera_motion = ComputeCameraMotionVector(
        v_uv,
        curr_d,
        info.current_to_previous_view_projection,
        info.projection_params,
        info.jitter_params,
        info.projection_offset,
        expected_prev_d,
        reproj_ok);

    vec2 object_delta = vec2(0.0);
    if (info.projection_offset.w > 0.5) {
      vec4 vel = textureLod(velocity_texture, v_uv, 0.0);
      if (vel.b > 0.5) {
        object_delta = vel.rg;
      }
    }
    vec2 jitter_uv_delta =
        (info.jitter_params.zw - info.jitter_params.xy) * vec2(0.5, -0.5);
    vec2 prev_uv =
        ReprojectUv(v_uv, camera_motion + object_delta) + jitter_uv_delta;

    if (!reproj_ok || !IsValidReprojectionUv(prev_uv)) {
      out_color = curr;
      out_moments = vec4(luma, luma * luma, 0.0, 1.0);
    } else {

      // 2x2 bilateral tap on previous frame history to avoid smearing across
      // geometry edges while preserving smooth sub-pixel reprojection.
      vec2 prev_pixel = prev_uv * info.screen_size.xy - vec2(0.5);
      vec2 base_coord = floor(prev_pixel);
      vec2 frac = clamp(prev_pixel - base_coord, vec2(0.0), vec2(1.0));
      vec2 texel = info.screen_size.zw;

      float depth_thresh = max(info.blend_params.z, 0.01);
      float normal_thresh = info.blend_params.w;

      vec4 sum_color = vec4(0.0);
      vec4 sum_moments = vec4(0.0);
      float sum_weight = 0.0;

      for (int dy = 0; dy <= 1; dy++) {
        for (int dx = 0; dx <= 1; dx++) {
          vec2 tap_uv = clamp((base_coord + vec2(float(dx), float(dy)) + vec2(0.5)) * texel,
                              vec2(0.0), vec2(1.0));
          float bx = dx == 0 ? (1.0 - frac.x) : frac.x;
          float by = dy == 0 ? (1.0 - frac.y) : frac.y;
          float w = bx * by;
          vec4 prev_d_sample = textureLod(previous_depth, tap_uv, 0.0);
          if (ConsistentTap(curr_d, expected_prev_d, curr_n, has_normals,
                            prev_d_sample, depth_thresh, normal_thresh)) {
            sum_color += textureLod(history_signal, tap_uv, 0.0) * w;
            sum_moments += textureLod(history_moments, tap_uv, 0.0) * w;
            sum_weight += w;
          }
        }
      }

      if (sum_weight <= 1e-4) {
        out_color = curr;
        out_moments = vec4(luma, luma * luma, 0.0, 1.0);
      } else {

        vec4 prev_color = sum_color / sum_weight;
        vec4 prev_moments = sum_moments / sum_weight;

        float max_history = max(info.flags.w, 1.0);
        float history_len = min(prev_moments.w + 1.0, max_history);

        float alpha_c = max(info.blend_params.x, 1.0 / history_len);
        float alpha_m = max(info.blend_params.y, 1.0 / history_len);

        vec4 integrated_color = mix(prev_color, curr, alpha_c);
        float mu1 = mix(prev_moments.x, luma, alpha_m);
        float mu2 = mix(prev_moments.y, luma * luma, alpha_m);
        float variance = max(0.0, mu2 - mu1 * mu1);

        out_color = integrated_color;
        out_moments = vec4(mu1, mu2, variance, history_len);
      }
    }
  }
}
