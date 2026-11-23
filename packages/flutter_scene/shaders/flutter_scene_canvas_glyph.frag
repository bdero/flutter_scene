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

precision highp float;

#include <text_gamma.glsl>

uniform highp sampler2D glyph_data;

uniform TextInfo {
  // x contrast, y gamma.
  vec4 params;
}
text_info;

// The most curves a band list may hold; lib/src/text/glyph_curves.dart
// refuses glyphs with more.
const int kMaxBandCurves = 4096;

in vec4 v_color;  // premultiplied RGBA
in vec2 v_glyph;  // x the glyph's first texel, y units per em
// The rows of the map from target pixels to font units (see the vertex
// stage).
in vec3 v_pixel_to_em0;
in vec3 v_pixel_to_em1;
in vec3 v_pixel_to_em2;

out vec4 frag_color;

vec4 Fetch(int texel) {
  return texelFetch(glyph_data, ivec2(texel & 1023, texel >> 10), 0);
}

// Component s % 4 of texel s / 4, relative to the glyph.
float FetchSlot(int glyph, int s) {
  vec4 v = Fetch(glyph + (s >> 2));
  int c = s & 3;
  return c == 0 ? v.x : (c == 1 ? v.y : (c == 2 ? v.z : v.w));
}

// The parameter in [0, 1] where the monotone quadratic a t^2 + b t + c
// equals target.
// Single return, as these inline into loops (see Portable shader rules in
// MATERIALS.md).
float MonotoneRoot(float a, float b, float c, float target) {
  float cc = c - target;
  bool linear = abs(a) <= 1.0e-7 * abs(b);
  float linear_root = b == 0.0 ? 0.0 : -cc / b;
  float q = -0.5 * (b + (b < 0.0 ? -1.0 : 1.0) *
                            sqrt(max(b * b - 4.0 * a * cc, 0.0)));
  float safe_a = linear ? 1.0 : a;
  float t1 = q / safe_a;
  float t2 = q == 0.0 ? t1 : cc / q;
  float d1 = max(-t1, t1 - 1.0);
  float d2 = max(-t2, t2 - 1.0);
  float root = linear ? linear_root : (d1 <= d2 ? t1 : t2);
  return clamp(root, 0.0, 1.0);
}

// One stretch [s0, s1] of a curve's share of the box: the area between it
// and the box's far side, signed by the curve's direction in v.
float Stretch(float s0, float s1, vec3 cu, vec3 cv, bool left) {
  float m = 0.5 * (s0 + s1);
  float delta = (cv.x * s1 + cv.y) * s1 - (cv.x * s0 + cv.y) * s0;
  float um = (cu.x * m + cu.y) * m + cu.z;
  // Two-point Gauss-Legendre is exact for the cubic u(t) v'(t).
  float r = (s1 - s0) * 0.28867513;
  float ta = m - r;
  float tb = m + r;
  float integral = 0.5 * (s1 - s0) *
      (((cu.x * ta + cu.y) * ta + cu.z) * (2.0 * cv.x * ta + cv.y) +
       ((cu.x * tb + cu.y) * tb + cu.z) * (2.0 * cv.x * tb + cv.y));
  float inside = left ? 0.5 * delta - integral : -(0.5 * delta + integral);
  float beside = um <= -0.5 ? (left ? delta : 0.0)
               : (um >= 0.5 ? (left ? 0.0 : -delta) : inside);
  return s1 <= s0 ? 0.0 : beside;
}

// The signed area the curves of one band list add inside the box, with the
// box's rows clipped to [slice_lo, slice_hi] (font units).
float Band(int glyph, int band, float slice_lo, float slice_hi, vec2 p,
           vec2 box) {
  vec4 header = Fetch(glyph + 2 + band);
  int count = int(header.x + 0.5);
  // Left of the split, sum crossings to the sample's left through the
  // ascending list; otherwise to its right through the descending one.
  bool left = p.x < header.w;
  int list = int((left ? header.z : header.y) + 0.5);
  float lo = (slice_lo - p.y) / box.y;
  float hi = (slice_hi - p.y) / box.y;
  float total = 0.0;
  // A constant bound with a dynamic break, as conformant ES drivers require.
  for (int i = 0; i < kMaxBandCurves; i++) {
    if (i >= count) break;
    int curve = glyph + int(FetchSlot(glyph, list + i) + 0.5);
    vec4 q12 = Fetch(curve);
    vec2 q3 = Fetch(curve + 1).xy;
    // Box units, centered on the sample.
    vec2 p1 = (q12.xy - p) / box;
    vec2 p2 = (q12.zw - p) / box;
    vec2 p3 = (q3 - p) / box;
    float u_min = min(min(p1.x, p2.x), p3.x);
    float u_max = max(max(p1.x, p2.x), p3.x);
    if (left ? u_min >= 0.5 : u_max <= -0.5) break;
    float va = clamp(p1.y, lo, hi);
    float vb = clamp(p3.y, lo, hi);
    if (va == vb) continue;
    if (u_max <= -0.5) {
      total += left ? vb - va : 0.0;
      continue;
    }
    if (u_min >= 0.5) {
      total += left ? 0.0 : va - vb;
      continue;
    }
    // Power basis p(t) = a t^2 + b t + c, as (a, b, c).
    vec3 cu = vec3(p1.x - 2.0 * p2.x + p3.x, 2.0 * (p2.x - p1.x), p1.x);
    vec3 cv = vec3(p1.y - 2.0 * p2.y + p3.y, 2.0 * (p2.y - p1.y), p1.y);
    float ta = va == p1.y ? 0.0 : MonotoneRoot(cv.x, cv.y, cv.z, va);
    float tb = vb == p3.y ? 1.0 : MonotoneRoot(cv.x, cv.y, cv.z, vb);
    float tm = clamp(MonotoneRoot(cu.x, cu.y, cu.z, -0.5), ta, tb);
    float tp = clamp(MonotoneRoot(cu.x, cu.y, cu.z, 0.5), ta, tb);
    float c1 = min(tm, tp);
    float c2 = max(tm, tp);
    total += Stretch(ta, c1, cu, cv, left) + Stretch(c1, c2, cu, cv, left) +
             Stretch(c2, tb, cu, cv, left);
  }
  return total;
}

// The covered fraction of the box centered on p, box being its size in font
// units.
float Coverage(vec2 p, vec2 box, int glyph) {
  vec4 extents = Fetch(glyph);
  int bands = int(Fetch(glyph + 1).x + 0.5);
  float band_size = max((extents.w - extents.y) / float(bands), 1.0e-6);
  float y0 = p.y - 0.5 * box.y;
  float y1 = p.y + 0.5 * box.y;
  int b0 = clamp(int(floor((y0 - extents.y) / band_size)), 0, bands - 1);
  int b1 = clamp(int(floor((y1 - extents.y) / band_size)), 0, bands - 1);
  float total = 0.0;
  if (b1 - b0 > 1) {
    // A footprint spanning many bands reads the every-curve list once.
    total = Band(glyph, bands, y0, y1, p, box);
  } else {
    for (int k = 0; k < 2; k++) {
      int b = b0 + k;
      if (b > b1) break;
      float lo = b == 0 ? y0 : max(y0, extents.y + float(b) * band_size);
      float hi = b == bands - 1 ? y1
                                : min(y1, extents.y + float(b + 1) * band_size);
      if (hi > lo) total += Band(glyph, b, lo, hi, p, box);
    }
  }
  return clamp(abs(total), 0.0, 1.0);
}

void main() {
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
  frag_color = v_color * TextPreblend(coverage, v_color, text_info.params.xy);
}
