// Shades 2D canvas quad records. Display-referred: texels and colors are
// display-encoded and blend as authored, with no linearization.

precision highp float;

uniform sampler2D sprite_texture;

in vec2 v_uv;
in vec4 v_color;
in vec2 v_mode;

out vec4 frag_color;

void main() {
  vec4 texel = texture(sprite_texture, v_uv);
  texel.rgb *= mix(1.0, texel.a, step(0.5, v_mode.y));
  texel = mix(texel, vec4(1.0), step(0.5, v_mode.x));
  frag_color = texel * v_color;
}
