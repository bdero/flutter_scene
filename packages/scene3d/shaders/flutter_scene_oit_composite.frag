// Lays the order-independent surfaces over the scene color. One texture
// holds the sum of their premultiplied colors with the sum of their alphas,
// the other how much of what is behind them all still shows, and the two
// give one premultiplied layer: their alpha-weighted average color, at the
// coverage they reach together.

uniform sampler2D accumulation;
uniform sampler2D revealage;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  highp vec4 sum = textureLod(accumulation, v_uv, 0.0);
  float coverage = 1.0 - textureLod(revealage, v_uv, 0.0).r;
  highp vec3 average = sum.rgb / max(sum.a, 1e-5);
  frag_color = vec4(average * coverage, coverage);
}
