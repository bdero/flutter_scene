uniform sampler2D albedo;

in vec4 v_color;

out vec4 frag_color;

void main() {
  frag_color = v_color * texture(albedo, gl_FragCoord.xy / 64.0);
}
