// The fragment side of 2D canvas quad records, shared by the display- and
// scene-referred shaders and their cutout variants, which define
// CANVAS_QUAD_CUTOUT. Include after the precision statement.

uniform sampler2D sprite_texture;

in vec2 v_uv;
in vec4 v_color;
// x is 1 for a solid quad (texture ignored), y is 1 for a straight-alpha
// texture that needs premultiplying or 2 for a luminance mask, z is 1 to
// sample mipmapped.
in vec4 v_mode;
// Planar view depth, for the depth prepass.
in float v_view_depth;
// The uv rect a strict record samples within, before the half texel inset.
in vec4 v_uv_rect;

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
  vec2 size = vec2(textureSize(sprite_texture, 0));
  vec2 texels = v_uv * size;
  vec2 dx = dFdx(texels);
  vec2 dy = dFdy(texels);
  float lod = max(0.5 * log2(max(dot(dx, dx), dot(dy, dy))), 0.0);
  // A strict record clamps half a texel inside its rect, so no sample
  // reaches a neighbor's texels.
  vec2 half_texel = 0.5 / size;
  vec2 uv = clamp(v_uv, v_uv_rect.xy + half_texel,
                  max(v_uv_rect.zw - half_texel, v_uv_rect.xy + half_texel));
  vec4 texel = textureLod(sprite_texture, uv, lod * step(0.5, v_mode.z));
  // A coverage atlas texel holds winding-weighted area, which the fill
  // rule turns into coverage of white.
  float fade = v_mode.w;
  if (fade < -0.5) {
    float area = abs(texel.r);
    texel = vec4(fade < -1.5 ? 1.0 - abs(mod(area, 2.0) - 1.0)
                              : min(area, 1.0));
    fade = 1.0;
  }
  texel.rgb *= mix(1.0, texel.a, step(0.5, v_mode.y) * step(v_mode.y, 1.5));
  if (v_mode.y > 1.5) {
    // A luminance mask's alpha is its unpremultiplied luminance, as
    // dart:ui's luminance-to-alpha color matrix makes it.
    vec3 rgb = texel.a > 0.0 ? texel.rgb / texel.a : vec3(0.0);
    texel = vec4(vec3(0.0),
                 clamp(dot(rgb, vec3(0.2126, 0.7152, 0.0722)), 0.0, 1.0));
  }
  texel = mix(texel, vec4(1.0), step(0.5, v_mode.x));
  return texel * v_color * fade;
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

#include <canvas_linear.glsl>
