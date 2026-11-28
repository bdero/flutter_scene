// Glyph coverage for a material's text variant (FLUTTER_SCENE_TEXT): the
// exact area of the pixel's footprint the glyph covers, from the varyings
// TextVertex (flutter_scene_text.vert) writes and the curve lane's glyph
// data. With FLUTTER_SCENE_TEXT_EFFECTS, the text's outline, shadow or glow
// from the exact distance to its curves instead. Runs in highp, then
// restores the including shader's default.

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
#ifdef FLUTTER_SCENE_TEXT_EFFECTS
// Font units per local unit along the glyph's axes, for effect sizes.
in highp float v_local_to_em;
#endif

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

// The distance from p to the monotone quadratic (p1, p2, p3), by Newton's
// method on the squared distance from the chord's nearest point, against
// both ends. A monotone piece turns at most a quarter, so the nearest point
// is the one stationary point the iteration finds.
float QuadraticDistance(vec2 p, vec2 p1, vec2 p2, vec2 p3) {
  vec2 a = p1 - 2.0 * p2 + p3;
  vec2 b = 2.0 * (p2 - p1);
  vec2 c = p1 - p;
  vec2 chord = p3 - p1;
  float chord2 = dot(chord, chord);
  float t = chord2 > 0.0 ? clamp(dot(p - p1, chord) / chord2, 0.0, 1.0) : 0.0;
  for (int k = 0; k < 4; k++) {
    vec2 q = (a * t + b) * t + c;
    vec2 d1 = 2.0 * a * t + b;
    float slope = dot(q, d1);
    // Gauss-Newton where the curvature term would stall the step.
    float bend = max(dot(d1, d1) + 2.0 * dot(q, a), 0.5 * dot(d1, d1));
    t = clamp(t - slope / max(bend, 1.0e-12), 0.0, 1.0);
  }
  vec2 q = (a * t + b) * t + c;
  return min(length(q), min(length(c), length(p3 - p)));
}

// The distance from p to the glyph's outline in font units, or reach when
// no curve is nearer. Walks the list of every curve from the sample's side
// of its split, sorted by the near end, so the walk stops at the first
// curve whose near end is out of reach.
float GlyphDistance(vec2 p, float reach, int glyph) {
  int bands = int(Fetch(glyph + 1).x + 0.5);
  vec4 header = Fetch(glyph + 2 + bands);
  int count = int(header.x + 0.5);
  bool left = p.x < header.w;
  int list = int((left ? header.z : header.y) + 0.5);
  float best = reach;
  // A constant bound with a dynamic break, as conformant ES drivers require.
  for (int i = 0; i < kMaxBandCurves; i++) {
    if (i >= count) break;
    int curve = glyph + int(FetchSlot(glyph, list + i) + 0.5);
    vec4 q12 = Fetch(curve);
    vec2 q3 = Fetch(curve + 1).xy;
    vec2 lo = min(min(q12.xy, q12.zw), q3);
    vec2 hi = max(max(q12.xy, q12.zw), q3);
    if (left ? lo.x - p.x >= best : p.x - hi.x >= best) break;
    vec2 outside = max(max(lo - p, p - hi), vec2(0.0));
    if (length(outside) < best) {
      best = min(best, QuadraticDistance(p, q12.xy, q12.zw, q3));
    }
  }
  return best;
}

// The signed distance from p to the record's glyph or solid box in font
// units, negative inside, clamped to reach either way. Inside is where the
// box centered on p is at least half covered.
float TextSignedDistance(vec2 p, vec2 box, float reach) {
  bool inside = TextShapeCoverage(p, box) >= 0.5;
  float d = reach;
  if (v_glyph.x < 0.0) {
    vec2 size = v_glyph.zw;
    vec2 out_of = max(max(-p, p - size), vec2(0.0));
    float outer = length(out_of);
    float inner = min(min(p.x, size.x - p.x), min(p.y, size.y - p.y));
    d = min(inside ? max(inner, 0.0) : outer, reach);
  } else {
    d = GlyphDistance(p, reach, int(v_glyph.x + 0.5));
  }
  return inside ? -d : d;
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

#if defined(FLUTTER_SCENE_TEXT) || defined(FLUTTER_SCENE_TEXT_EFFECTS)
highp vec2 text_em;
highp vec2 text_box;

// Starts a text fragment: its footprint, taken in uniform control flow, and
// the glyph's coverage of it.
// TODO(text-stem-darkening): darken stems of small scene-referred text,
// which takes linear coverage with no gamma.
float TextBegin() {
  TextFootprint(text_em, text_box);
  return TextShapeCoverage(text_em, text_box);
}
#endif

#ifdef FLUTTER_SCENE_TEXT
// Ends a text variant's fragment: the shaded color, premultiplied, cut to
// the glyph's coverage. Effects draw beneath it on their own.
vec4 TextFinish(vec4 color, float coverage) {
  return color * coverage;
}
#endif

#ifdef FLUTTER_SCENE_TEXT_EFFECTS
// The text's effects. Colors are premultiplied, linear or, for a
// display-referred text, display values; lengths are local units.
uniform TextEffectInfo {
  vec4 outline_color;
  vec4 shadow_color;
  // x the outline's width, y the shadow's spread, z its blur, w nonzero
  // when any effect draws.
  vec4 params;
  // xy the shadow's offset on the local plane.
  vec4 shadow_offset;
}
text_effect;

// The text's shadow with its outline over it at this pixel, premultiplied.
// TODO(text-effect-records): per-span effects as records in the glyph data.
vec4 TextEffects() {
  vec4 result = vec4(0.0);
  if (text_effect.params.w != 0.0) {
    float k = v_local_to_em;
    float pixel = 0.5 * (text_box.x + text_box.y);
    if (text_effect.shadow_color.a > 0.0) {
      vec2 p = text_em - text_effect.shadow_offset.xy * k;
      float spread = text_effect.params.y * k;
      float blur = max(text_effect.params.z * k, 0.5 * pixel);
      float d = TextSignedDistance(p, text_box, spread + blur + pixel);
      float alpha = 1.0 - smoothstep(spread - blur, spread + blur, d);
      result = text_effect.shadow_color * alpha;
    }
    float width = text_effect.params.x * k;
    if (text_effect.outline_color.a > 0.0 && width > 0.0) {
      float d = TextSignedDistance(text_em, text_box, width + pixel);
      vec4 outline =
          text_effect.outline_color * clamp((width - d) / pixel + 0.5, 0.0, 1.0);
      result = outline + result * (1.0 - outline.a);
    }
  }
  return result;
}
#endif

#ifdef FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION
precision FLUTTER_SCENE_DEFAULT_FLOAT_PRECISION float;
#endif
