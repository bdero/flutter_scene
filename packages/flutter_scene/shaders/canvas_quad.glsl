// The fragment side of 2D canvas quad records, shared by the display- and
// scene-referred shaders and their cutout variants, which define
// CANVAS_QUAD_CUTOUT. Include after the precision statement.

uniform sampler2D sprite_texture;

in vec2 v_uv;
in vec4 v_color;
// x is 1 for a solid quad (texture ignored), y is 1 for a straight-alpha
// texture that needs premultiplying, z is 1 to sample mipmapped.
in vec3 v_mode;

#ifdef CANVAS_QUAD_CUTOUT
uniform CutoutInfo {
  // x the alpha below which a sample is discarded. For the depth prepass, yz
  // the layer's eye-facing view-space normal, octahedral encoded, and w its
  // roughness.
  vec4 cutout;
}
cutout_info;
#endif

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

#ifdef CANVAS_QUAD_CUTOUT
// [color] cut out: discarded below the cutoff, otherwise opaque.
vec4 CanvasQuadCutout(vec4 color) {
  if (color.a < cutout_info.cutout.x) {
    discard;
  }
  return vec4(color.rgb / max(color.a, 1e-6), 1.0);
}
#endif

vec3 SrgbToLinear(vec3 c) {
  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)),
             greaterThan(c, vec3(0.04045)));
}

// [color], premultiplied and display-encoded, decoded to linear light. The
// sRGB curve extends past 1, so a color above 1 decodes into HDR.
vec4 CanvasQuadLinear(vec4 color) {
  vec3 straight = color.a > 0.0 ? color.rgb / color.a : vec3(0.0);
  return vec4(SrgbToLinear(straight) * color.a, color.a);
}
