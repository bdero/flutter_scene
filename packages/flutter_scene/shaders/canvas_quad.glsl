// The fragment side of 2D canvas quad records, shared by the display- and
// scene-referred shaders. Include after the precision statement.

uniform sampler2D sprite_texture;

in vec2 v_uv;
in vec4 v_color;
// x is 1 for a solid quad (texture ignored), y is 1 for a straight-alpha
// texture that needs premultiplying, z is 1 to sample mipmapped.
in vec3 v_mode;

// The quad's display-encoded color, premultiplied by alpha.
vec4 CanvasQuadColor() {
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
  return texel * v_color;
}
