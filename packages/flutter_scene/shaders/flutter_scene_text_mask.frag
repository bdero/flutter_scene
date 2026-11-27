// The object mask fragment shader for glyph quads (see
// flutter_scene_mask.frag): the node's mask color where the glyph covers at
// least half the pixel, so a selection outlines glyphs rather than their
// quads. Coverage comes from the interpolated position, since a mask target
// need not match the view the pixel map was built for. Pairs with
// TextVertex, so it declares the standard varyings too (see
// flutter_scene_text_depth.frag).

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <text.glsl>

uniform MaskInfo {
  // rgb: the node's highlight color (linear); a: coverage (always 1).
  vec4 color;
}
mask_info;

void main() {
  if (TextCoverageInterpolated() < 0.5) {
    discard;
  }
  frag_color = mask_info.color;
}
