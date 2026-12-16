#version 460 core

// Converts a depth shadow atlas into Variance Shadow Map (VSM) moments
// (Donnelly & Lauritzen 2006): r = depth, g = depth^2 + slope variance bias,
// ba = preserved transmission channels (or 1.0 when depth-only).

precision highp float;

uniform sampler2D source_depth;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 sample_val = textureLod(source_depth, v_uv, 0.0);
  highp float d = clamp(sample_val.r, 0.0, 1.0);
  highp float dx = dFdx(d);
  highp float dy = dFdy(d);
  highp float slope_var = min(dx * dx + dy * dy, 0.002);
  highp float moment2 = d * d + 0.25 * slope_var;
  frag_color = vec4(d, moment2, sample_val.g, sample_val.b);
}
