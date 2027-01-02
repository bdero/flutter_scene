// The shadow-pass fragment shader for glyph quads (see
// flutter_scene_depth_only.frag): writes depth where the glyph covers at
// least half the texel, so text casts glyph-shaped shadows. Cascades draw
// into tiles of an atlas, so coverage comes from the interpolated position
// rather than the pixel map. Pairs with
// TextVertex, whose standard varyings come first, so they are declared here
// too to keep the glyph varyings' interpolant locations.

// Varyings only; nothing here reads the view axis.
#define FLUTTER_SCENE_NO_VIEW_INFO
#include <material_varyings.glsl>
#include <text.glsl>

void main() {
  if (TextCoverageInterpolated() < 0.5) {
    discard;
  }
  frag_color = vec4(gl_FragCoord.z, 0.0, 0.0, 1.0);
}
