// Adds the god rays' in-scattered light, marched at a fraction of the view's
// size, to the linear-HDR scene color. Each pixel blends the four marched
// texels around it, weighted toward those marched to its own depth, so a beam
// keeps the edges of the geometry in front of it.

uniform sampler2D input_color;
uniform sampler2D input_depth;
// rgb the in-scattered light, a the linear depth it was marched to.
uniform sampler2D input_scatter;

// scatter_size: (w, h, 1/w, 1/h) of input_scatter.
uniform GodRaysCompositeInfo {
  vec4 scatter_size;
}
info;

in vec2 v_uv;
out vec4 frag_color;

// What a half float holds, which is what the marched depth was stored in.
const float kMaxStoredDepth = 60000.0;

// One marched texel's light times its weight in rgb, and the weight in a.
// [bilinear] is its share by position and [depth] this pixel's depth.
vec4 WeightedTap(vec2 texel, float bilinear, float depth) {
  vec2 uv = clamp((texel + 0.5) * info.scatter_size.zw, vec2(0.0), vec2(1.0));
  vec4 tap = textureLod(input_scatter, uv, 0.0);
  float mismatch = abs(tap.a - depth) / max(depth, 1e-3);
  float weight = (bilinear + 1e-3) / (0.02 + mismatch);
  return vec4(tap.rgb * weight, weight);
}

void main() {
  vec4 scene = texture(input_color, v_uv);
  float depth = min(texture(input_depth, v_uv).r, kMaxStoredDepth);

  vec2 position = v_uv * info.scatter_size.xy - 0.5;
  vec2 base = floor(position);
  vec2 f = position - base;
  vec4 sum = WeightedTap(base, (1.0 - f.x) * (1.0 - f.y), depth) +
             WeightedTap(base + vec2(1.0, 0.0), f.x * (1.0 - f.y), depth) +
             WeightedTap(base + vec2(0.0, 1.0), (1.0 - f.x) * f.y, depth) +
             WeightedTap(base + vec2(1.0, 1.0), f.x * f.y, depth);

  // Additive single scattering. Coverage is unchanged.
  frag_color = vec4(scene.rgb + sum.rgb / max(sum.a, 1e-6), scene.a);
}
