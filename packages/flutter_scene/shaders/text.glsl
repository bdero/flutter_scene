// Glyph coverage for a material's text variant (FLUTTER_SCENE_TEXT): the
// exact area of the pixel's footprint the glyph covers, from the varyings
// TextVertex (flutter_scene_text.vert) writes and the curve lane's glyph
// data. Runs in highp, then restores the including shader's default.

precision highp float;

#include <glyph_coverage.glsl>

// x the glyph's first data texel, y units per em; a solid box (a
// decoration) has x below zero and its size in zw.
in highp vec4 v_glyph;
// Rows of the map from target pixels to font units.
in highp vec3 v_pixel_to_em0;
in highp vec3 v_pixel_to_em1;
in highp vec3 v_pixel_to_em2;
// The position in font units, interpolated.
in highp vec2 v_em;

// The share of the box centered on em, box its size in font units, that
// the record's glyph or solid box covers.
float TextShapeCoverage(vec2 em, vec2 box) {
  if (v_glyph.x < 0.0) {
    vec2 lo = max(em - 0.5 * box, vec2(0.0));
    vec2 hi = min(em + 0.5 * box, v_glyph.zw);
    vec2 overlap = max(hi - lo, vec2(0.0)) / box;
    return overlap.x * overlap.y;
  }
  return Coverage(em, box, int(v_glyph.x + 0.5));
}

// The pixel center's position in font units, from the pixel map rather
// than interpolated, and the footprint's extent along each font axis. Takes
// derivatives, so call it in uniform control flow.
void TextFootprint(out vec2 em, out vec2 box) {
  vec3 pixel = vec3(gl_FragCoord.xy, 1.0);
  vec3 h = vec3(dot(v_pixel_to_em0, pixel), dot(v_pixel_to_em1, pixel),
                dot(v_pixel_to_em2, pixel));
  em = h.xy / h.z;
  vec2 dx = dFdx(em);
  vec2 dy = dFdy(em);
  box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
}

// The same from the interpolated font-unit position, for passes whose pixel
// grid the vertex stage does not know (a shadow map's atlas tile). Exact
// where the rasterizer interpolates exactly; a software rasterizer's vertex
// snapping shifts it slightly, which a cut at half coverage does not
// notice.
void TextFootprintInterpolated(out vec2 em, out vec2 box) {
  em = v_em;
  vec2 dx = dFdx(v_em);
  vec2 dy = dFdy(v_em);
  box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
}

// The share of this pixel the glyph covers, in [0, 1]. Takes derivatives,
// so call it in uniform control flow.
// TODO(text-stem-darkening): darken stems of small scene-referred text,
// which takes linear coverage with no gamma.
float TextCoverage() {
  vec2 em, box;
  TextFootprint(em, box);
  return TextShapeCoverage(em, box);
}

// TextCoverage() from the interpolated position (TextFootprintInterpolated).
float TextCoverageInterpolated() {
  vec2 em, box;
  TextFootprintInterpolated(em, box);
  return TextShapeCoverage(em, box);
}

#ifdef FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION
precision FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION float;
#endif
