precision mediump float;

uniform FragInfo {
  vec4 tint;
}
frag_info;

in vec4 v_color;

out vec4 frag_color;

void main() {
  frag_color = v_color * frag_info.tint;
}
