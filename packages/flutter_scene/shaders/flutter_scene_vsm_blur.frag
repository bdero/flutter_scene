#version 460 core

// Dense unit-step separable Gaussian blur for FP32 Variance Shadow Map (VSM)
// moment tiles. Clamps tap coordinates inside each tile's normalized bounds so
// adjacent cascade tiles in the shared atlas never bleed into one another.

precision highp float;

uniform VsmBlurInfo {
  vec4 texel_axis;  // xy: 1/atlas_w, 1/atlas_h, zw: blur axis * radius_texels
  vec4 tile_bounds; // xy: tile min UV, zw: tile max UV (inscribed by half texel)
} info;

uniform sampler2D source_moments;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec2 lo = info.tile_bounds.xy;
  vec2 hi = info.tile_bounds.zw;
  highp float radius_f = length(info.texel_axis.zw);
  int radius = clamp(int(radius_f + 0.5), 0, 16);
  if (radius == 0) {
    frag_color = textureLod(source_moments, clamp(v_uv, lo, hi), 0.0);
    return;
  }

  highp vec2 axis = info.texel_axis.zw / max(radius_f, 1e-4);
  highp vec2 step_uv = info.texel_axis.xy * axis;
  highp float sigma = max(float(radius) * 0.45, 0.5);
  highp float inv_two_sigma_sq = 0.5 / (sigma * sigma);

  highp vec4 sum = vec4(0.0);
  highp float weight_sum = 0.0;
  for (int i = -radius; i <= radius; i++) {
    highp float fi = float(i);
    highp float w = exp(-fi * fi * inv_two_sigma_sq);
    sum += textureLod(source_moments, clamp(v_uv + step_uv * fi, lo, hi), 0.0) * w;
    weight_sum += w;
  }
  frag_color = sum / max(weight_sum, 1e-6);
}
