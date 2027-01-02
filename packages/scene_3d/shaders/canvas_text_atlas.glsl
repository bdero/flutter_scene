// The fragment side of atlas-lane glyph quads, shared by the color shader
// and the depth prepass, shadow and motion vector outputs: coverage from the
// single-channel atlas page, gamma corrected by text luminance
// (text_gamma.glsl), times the record's premultiplied color. The vertex
// stage is the quad pipeline's. Include after the precision statement.

#include <text_gamma.glsl>

uniform sampler2D glyph_coverage;

uniform TextInfo {
  // x contrast, y gamma, z 1 when colors are scene-referred, w the alpha
  // below which a sample of a cut out layer is discarded, or -1 to blend.
  vec4 params;
}
text_info;

in vec2 v_uv;
in vec4 v_color;
in vec4 v_mode;
// Planar view depth, read only by the depth prepass output.
in float v_view_depth;
// Unused here; declared so the motion varyings after it keep their
// locations.
in vec4 v_uv_rect;

#ifdef CANVAS_MATERIAL
// For a material, as the quad vertex stage writes them. See canvas_quad.glsl.
in vec2 v_corner;
in vec4 v_uv_span;
in vec2 v_layer_position;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item.glsl>
#endif
#endif

// How much of the pixel the glyph covers, corrected for its color.
float CanvasTextAtlasCoverage() {
  float coverage = texture(glyph_coverage, v_uv).r;
  return TextPreblend(coverage, v_color, text_info.params.xy);
}

// The glyph's display-encoded color, premultiplied by alpha.
vec4 CanvasTextAtlasColor() {
  return v_color * CanvasTextAtlasCoverage();
}
