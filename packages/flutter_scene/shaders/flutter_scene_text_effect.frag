// The outline, shadow or glow under a text's glyphs (TextEffectInfo), drawn
// over the same glyph quads as the glyphs, expanded by the effects' reach,
// before them. Pairs with TextVertex, so it declares the standard varyings
// too (see flutter_scene_text_depth.frag).

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#define FLUTTER_SCENE_TEXT_EFFECTS
#include <text.glsl>

void main() {
  TextBegin();
  frag_color = TextEffects();
}
