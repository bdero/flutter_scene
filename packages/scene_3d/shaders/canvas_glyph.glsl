// The fragment side of curve-lane glyph records, shared by the color shader
// and the depth prepass, shadow and motion vector outputs. Include after the
// precision statement.
//
// Shades curve-lane glyph records with the exact area of each pixel's
// footprint the glyph covers, computed from the glyph's quadratic curves.
//
// The data layout is lib/src/text/glyph_curves.dart's: row bands of sorted
// curve lists, with curves split to run one way in x and in y. Each curve's
// share of the footprint is integrated in closed form by Green's theorem, so
// coverage is exact area for a footprint aligned to the font's axes (the
// methods are credited in THIRD_PARTY_NOTICES.md, Glyph curve encoding).
// lib/src/text/area_coverage.dart mirrors this shader in Dart.
// Display-referred, like the other canvas shaders.


#include <text_gamma.glsl>

#include <glyph_coverage.glsl>

uniform TextInfo {
  // x contrast, y gamma, z unused (the vertex stage passes v_scene).
  vec4 params;
}
text_info;

in vec4 v_color;  // premultiplied RGBA
in vec4 v_glyph;  // x the glyph's first texel, y units per em
// The rows of the map from target pixels to font units (see the vertex
// stage).
in vec3 v_pixel_to_em0;
in vec3 v_pixel_to_em1;
in vec3 v_pixel_to_em2;
in float v_scene;
in float v_cutout;
// Planar view depth, read only by the depth prepass output.
in float v_view_depth;

#ifdef CANVAS_MATERIAL
// For a material, after the varyings every glyph shader reads so theirs
// keep their locations: xy 0 to 1 across the glyph's quad, zw the point in
// layer units.
in vec4 v_material;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item.glsl>
#endif
#endif

// How much of the pixel the glyph covers, corrected for its color. Call
// outside any branch, since it takes derivatives.
float CanvasGlyphCoverage() {
  // The footprint's extent along each font axis, its root mean square over
  // the screen axes so rotation neither blurs nor sharpens. Derivatives come
  // first, in uniform control flow.
  // TODO(text-curve-footprint): integrate over the pixel's true footprint,
  // a parallelogram in font units (rows clipped by its two slanted sides),
  // so rotated and skewed text is exact area too. The font-aligned box is
  // exact under any scale without rotation, and measured 2.4 levels mean
  // error at 16 px rotated 17 degrees and 5.3 under a 0.35 skew.
  // The sample's position in font units, from the pixel center rather than
  // interpolated, so it is exact however coarsely vertices snap.
  vec3 pixel = vec3(gl_FragCoord.xy, 1.0);
  vec3 h = vec3(dot(v_pixel_to_em0, pixel), dot(v_pixel_to_em1, pixel),
                dot(v_pixel_to_em2, pixel));
  vec2 em = h.xy / h.z;
  vec2 dx = dFdx(em);
  vec2 dy = dFdy(em);
  vec2 box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
  int glyph = int(v_glyph.x + 0.5);
  float coverage = Coverage(em, box, glyph);
  // TODO(text-stem-darkening): darken stems of small scene-referred text
  // (in 3D and linear layers), which this display-referred gamma does not.
  return TextPreblend(coverage, v_color, text_info.params.xy);
}

// The glyph's display-encoded color, premultiplied by alpha.
vec4 CanvasGlyphColor() {
  return v_color * CanvasGlyphCoverage();
}
