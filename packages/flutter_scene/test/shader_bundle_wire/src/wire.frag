uniform FragInfo {
  vec4 base_color;
  float exposure;
}
frag_info;

uniform sampler2D albedo;
uniform sampler2D detail;

in vec2 v_texture_coords;
in vec4 v_color;

out vec4 frag_color;

void main() {
  vec4 a = texture(albedo, v_texture_coords);
  vec4 d = texture(detail, v_texture_coords * 4.0);
  frag_color = a * d * v_color * frag_info.base_color * frag_info.exposure;
}
