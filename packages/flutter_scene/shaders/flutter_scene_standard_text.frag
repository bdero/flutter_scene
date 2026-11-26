// The standard shader's text variant: the surface over glyph coverage (text.glsl),
// for glyph quads from TextVertex. Text blends, and screen-space occlusion
// applies only to opaque surfaces, so it leaves out the SSAO sampler, which
// keeps text variants within the fragment sampler budget with the glyph
// data texture added.
#define FLUTTER_SCENE_TEXT
#define FLUTTER_SCENE_SKIP_SSAO
#include <flutter_scene_standard.frag>
