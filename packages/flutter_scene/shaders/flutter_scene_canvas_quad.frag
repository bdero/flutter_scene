// Shades 2D canvas quad records. Display-referred: texels and colors are
// display-encoded and blend as authored, with no linearization.

precision highp float;

uniform sampler2D sprite_texture;

in vec2 v_uv;
in vec4 v_color;
in vec3 v_mode;

out vec4 frag_color;

void main() {
  // The base level unless the record asks for mipmapping, which is how
  // Flutter samples images at FilterQuality none and low. Derivatives stay
  // outside any branch.
  vec2 texels = v_uv * vec2(textureSize(sprite_texture, 0));
  vec2 dx = dFdx(texels);
  vec2 dy = dFdy(texels);
  float lod = max(0.5 * log2(max(dot(dx, dx), dot(dy, dy))), 0.0);
  vec4 texel = textureLod(sprite_texture, v_uv, lod * step(0.5, v_mode.z));
  texel.rgb *= mix(1.0, texel.a, step(0.5, v_mode.y));
  texel = mix(texel, vec4(1.0), step(0.5, v_mode.x));
  frag_color = texel * v_color;
}
