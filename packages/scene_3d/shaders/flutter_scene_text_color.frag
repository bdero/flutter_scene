// Shades color glyph (COLR) records in the scene, unlit: the paint
// program's color (color_glyph_paint.glsl) at the pixel, in linear light and
// premultiplied, times the record's tint. Pairs with TextVertex, so it
// declares the standard varyings too (see flutter_scene_text_depth.frag).
// TODO(text-scene-lit-color-glyphs): shade color glyphs with the text's
// material, the paint's color standing in for the base color.

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <text.glsl>
#include <color_glyph_paint.glsl>

vec3 SrgbToLinear(vec3 c) {
  return mix(c / 12.92, pow((c + 0.055) / 1.055, vec3(2.4)),
             greaterThan(c, vec3(0.04045)));
}

void main() {
  vec2 em, box;
  TextFootprint(em, box);
  vec4 paint = PaintColorGlyph(int(v_glyph.x + 0.5), em, box,
                               ColorGlyphForeground(v_glyph));
  vec3 straight = paint.a > 0.0 ? paint.rgb / paint.a : vec3(0.0);
  frag_color = vec4(SrgbToLinear(straight) * paint.a, paint.a) * v_color;
}
