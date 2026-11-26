// Glyph coverage for a material's text variant (FLUTTER_SCENE_TEXT): the
// exact area of the pixel's footprint the glyph covers, from the varyings
// TextVertex (flutter_scene_text.vert) writes and the curve lane's glyph
// data. Runs in highp, then restores the including shader's default.

precision highp float;

#include <glyph_coverage.glsl>

// x the glyph's first data texel, y units per em.
in highp vec4 v_glyph;
// Rows of the map from target pixels to font units.
in highp vec3 v_pixel_to_em0;
in highp vec3 v_pixel_to_em1;
in highp vec3 v_pixel_to_em2;
// The position in font units, interpolated.
in highp vec2 v_em;

// The share of this pixel the glyph covers, in [0, 1]. Takes derivatives,
// so call it in uniform control flow.
// TODO(text-stem-darkening): darken stems of small scene-referred text,
// which takes linear coverage with no gamma.
float TextCoverage() {
  // The sample's position in font units, from the pixel center rather than
  // interpolated, and the footprint's extent along each font axis.
  vec3 pixel = vec3(gl_FragCoord.xy, 1.0);
  vec3 h = vec3(dot(v_pixel_to_em0, pixel), dot(v_pixel_to_em1, pixel),
                dot(v_pixel_to_em2, pixel));
  vec2 em = h.xy / h.z;
  vec2 dx = dFdx(em);
  vec2 dy = dFdy(em);
  vec2 box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
  return Coverage(em, box, int(v_glyph.x + 0.5));
}

// The same coverage from the interpolated font-unit position, for passes
// whose pixel grid the vertex stage does not know (a shadow map's atlas
// tile). Exact where the rasterizer interpolates exactly; a software
// rasterizer's vertex snapping shifts it slightly, which a depth test at
// half coverage does not notice.
float TextCoverageInterpolated() {
  vec2 dx = dFdx(v_em);
  vec2 dy = dFdy(v_em);
  vec2 box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));
  return Coverage(v_em, box, int(v_glyph.x + 0.5));
}

#ifdef FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION
precision FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION float;
#endif
