uniform sampler2D input_color;
uniform sampler2D strand_color;
uniform sampler2D strand_optical_depth;

in vec2 v_uv;
out vec4 frag_color;

void main() {
  vec4 behind = texture(input_color, v_uv);
  vec4 strands = texture(strand_color, v_uv);
  float transmittance = exp(-max(0.0, texture(strand_optical_depth, v_uv).r));
  vec3 radiance = strands.rgb / max(strands.a, 1e-6);
  frag_color = vec4(radiance, 1.0) * (1.0 - transmittance) + behind * transmittance;
}
