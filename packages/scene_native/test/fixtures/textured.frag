precision mediump float;

uniform sampler2D source;

in vec2 v_uv;

out vec4 frag_color;

void main() {
  frag_color = texture(source, v_uv);
}
