#version 460 core

// Separable 5-tap Gaussian blur for Variance Shadow Map (VSM) moment tiles.
// Clamps tap coordinates inside each tile's normalized bounds so adjacent
// cascade tiles in the shared atlas never bleed into one another.

precision highp float;

uniform VsmBlurInfo {
  vec4 texel_axis;  // xy: 1/atlas_w, 1/atlas_h, zw: blur axis * radius
  vec4 tile_bounds; // xy: tile min UV, zw: tile max UV (inscribed by half texel)
} info;

uniform sampler2D source_moments;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec2 step_uv = info.texel_axis.xy * info.texel_axis.zw;
  vec2 lo = info.tile_bounds.xy;
  vec2 hi = info.tile_bounds.zw;

  vec4 sum = textureLod(source_moments, clamp(v_uv, lo, hi), 0.0) * 0.2941176;
  sum += textureLod(source_moments, clamp(v_uv + step_uv * 1.0, lo, hi), 0.0) * 0.2352941;
  sum += textureLod(source_moments, clamp(v_uv - step_uv * 1.0, lo, hi), 0.0) * 0.2352941;
  sum += textureLod(source_moments, clamp(v_uv + step_uv * 2.0, lo, hi), 0.0) * 0.1176471;
  sum += textureLod(source_moments, clamp(v_uv - step_uv * 2.0, lo, hi), 0.0) * 0.1176471;
  frag_color = sum;
}
