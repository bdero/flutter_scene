// The shadow-pass fragment shader for color glyph (COLR) quads: writes
// depth where the paint is at least half opaque, so color glyphs cast
// shaped shadows. With FLUTTER_SCENE_TEXT_MASK it writes the object mask's
// color there instead (flutter_scene_text_color_mask.frag). Coverage comes
// from the interpolated position (see flutter_scene_text_depth.frag).

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <text.glsl>
#include <color_glyph_paint.glsl>

#ifdef FLUTTER_SCENE_TEXT_MASK
uniform MaskInfo {
  // rgb: the node's highlight color (linear); a: coverage (always 1).
  vec4 color;
}
mask_info;
#endif

void main() {
  vec2 em, box;
  TextFootprintInterpolated(em, box);
  vec4 paint = PaintColorGlyph(int(v_glyph.x + 0.5), em, box,
                               ColorGlyphForeground(v_glyph));
  if (paint.a < 0.5) {
    discard;
  }
#ifdef FLUTTER_SCENE_TEXT_MASK
  frag_color = mask_info.color;
#else
  frag_color = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);
#endif
}
