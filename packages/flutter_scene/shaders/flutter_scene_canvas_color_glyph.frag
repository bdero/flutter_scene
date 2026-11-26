// Shades color glyph records (COLR) by walking a paint program per pixel:
// layers of solid or gradient fill clipped by glyph outlines, composited
// through groups, every clip's coverage the exact area of the curve lane.
// The program layout is lib/src/text/color_glyphs.dart's, and
// lib/src/text/color_coverage.dart mirrors this shader in Dart. The op
// stream design follows the GPU paint renderer credited in
// THIRD_PARTY_NOTICES.md (Color glyph painting).
//
// A program block, offsets in texels from its first texel:
//
//   0      extents (x min, y min, x max, y max) in font units
//   1      (op count, first op, 0, 0)
//   ops    a layer is three texels:
//            (0 solid or 1 gradient, clip count, clip 0, clip 1)
//            (clip 2, clip 3, foreground, gradient)
//            straight RGBA (a solid's color; for the foreground, its alpha)
//          a group push is (2, 0, 0, 0) and a pop (3, mode, 0, 0)
//   then   clip blocks (curve lane glyph blocks) and gradient blocks
//
// A gradient block:
//
//   0      (0 linear, 1 radial or 2 sweep, extend, stop count, 0)
//   1, 2   the map from font units to gradient space (a, b, c, d), (e, f)
//   3, 4   linear (x0, y0, x1, y1); radial (x0, y0, r0, x1), (y1, r1);
//          sweep (cx, cy, start, end) in radians
//   5..    stops, two texels each: (offset, foreground, 0, 0), straight RGBA
//
// Colors come out premultiplied and multiplied by the record's tint.
// Display-referred, like the other canvas shaders.

precision highp float;

#include <glyph_coverage.glsl>

in vec4 v_color;  // the tint, premultiplied RGBA
in vec4 v_glyph;  // x the program's first texel, y units per em, z the
                  // foreground's 24-bit RGB, w its alpha
in vec3 v_pixel_to_em0;
in vec3 v_pixel_to_em1;
in vec3 v_pixel_to_em2;

out vec4 frag_color;

// Steps the walk may take: one per clip and one per op
// (kPaintMaxSteps in lib/src/text/color_glyphs.dart).
const int kMaxPaintSteps = 16384;
// Stops a gradient may have; the encoder keeps the first this many.
const int kMaxStops = 64;

// The coverage of a clip block, skipping pixels outside its extents.
float ClipCoverage(int clip, vec2 p, vec2 box) {
  vec4 extents = Fetch(clip);
  bool outside = p.x + box.x < extents.x || p.x - box.x > extents.z ||
                 p.y + box.y < extents.y || p.y - box.y > extents.w;
  float coverage = 0.0;
  if (!outside) coverage = Coverage(p, box, clip);
  return coverage;
}

float Extend(float t, int extend) {
  float repeated = t - floor(t);
  float folded = mod(abs(t), 2.0);
  float reflected = folded > 1.0 ? 2.0 - folded : folded;
  return extend == 1 ? repeated
       : (extend == 2 ? reflected : clamp(t, 0.0, 1.0));
}

// A stop's color, premultiplied, the foreground taking its alpha.
vec4 StopColor(int texel, vec4 foreground) {
  vec4 flags = Fetch(texel);
  vec4 c = Fetch(texel + 1);
  vec4 straight = flags.y > 0.5 ? vec4(foreground.rgb, foreground.a * c.a) : c;
  return vec4(straight.rgb * straight.a, straight.a);
}

// The color at t along a sorted color line, interpolated premultiplied.
vec4 EvalStops(int stops, int count, float t, vec4 foreground) {
  vec4 color = StopColor(stops, foreground);
  float previous = Fetch(stops).x;
  vec4 previous_color = color;
  bool done = t <= previous;
  for (int i = 1; i < kMaxStops; i++) {
    if (i >= count || done) break;
    int texel = stops + 2 * i;
    float offset = Fetch(texel).x;
    vec4 c = StopColor(texel, foreground);
    if (t < offset) {
      float span = offset - previous;
      float k = span > 0.0 ? (t - previous) / span : 0.0;
      color = mix(previous_color, c, k);
      done = true;
    } else {
      color = c;
    }
    previous = offset;
    previous_color = c;
  }
  return color;
}

// atan(y, x) by polynomial, within 3e-7 radians on every backend. The
// built-in may be thousands of ulps off (Vulkan allows 4096), which a sweep
// repeated many times turns into visible color error.
float Atan2(float y, float x) {
  float ax = abs(x);
  float ay = abs(y);
  float hi = max(ax, ay);
  float a = hi > 0.0 ? min(ax, ay) / hi : 0.0;
  float s = a * a;
  float r = -0.004054559;
  r = r * s + 0.021862930;
  r = r * s - 0.055912290;
  r = r * s + 0.096421950;
  r = r * s - 0.139086291;
  r = r * s + 0.199465662;
  r = r * s - 0.333298594;
  r = (r * s + 0.999999344) * a;
  if (ay > ax) r = 1.5707963267948966 - r;
  if (x < 0.0) r = 3.141592653589793 - r;
  return y < 0.0 ? -r : r;
}

// The premultiplied color of the gradient block at gradient for the font
// unit position p.
vec4 Gradient(int gradient, vec2 p, vec4 foreground) {
  vec4 g0 = Fetch(gradient);
  vec4 m0 = Fetch(gradient + 1);
  vec2 m1 = Fetch(gradient + 2).xy;
  vec4 g3 = Fetch(gradient + 3);
  vec4 g4 = Fetch(gradient + 4);
  int kind = int(g0.x + 0.5);
  int extend = int(g0.y + 0.5);
  int count = int(g0.z + 0.5);
  vec2 q = vec2(m0.x * p.x + m0.z * p.y + m1.x, m0.y * p.x + m0.w * p.y + m1.y);
  float t = 0.0;
  bool valid = true;
  if (kind == 0) {
    vec2 d = g3.zw - g3.xy;
    float length2 = dot(d, d);
    valid = length2 > 0.0;
    t = valid ? dot(q - g3.xy, d) / length2 : 0.0;
  } else if (kind == 1) {
    // Two-point conical: the largest t whose circle, of non-negative
    // radius, passes through q.
    vec2 c0 = g3.xy;
    vec2 cd = vec2(g3.w, g4.x) - c0;
    float r0 = g3.z;
    float dr = g4.y - r0;
    vec2 pd = q - c0;
    float a = dot(cd, cd) - dr * dr;
    float b = dot(pd, cd) + r0 * dr;
    float c = dot(pd, pd) - r0 * r0;
    if (abs(a) > 1.0e-9) {
      float disc = b * b - a * c;
      valid = disc >= 0.0;
      float root = sqrt(max(disc, 0.0));
      float t1 = (b + root) / a;
      float t2 = (b - root) / a;
      t = r0 + t1 * dr >= 0.0 ? t1 : t2;
      valid = valid && r0 + t * dr >= 0.0;
    } else {
      valid = abs(b) > 1.0e-9;
      t = valid ? 0.5 * c / b : 0.0;
      valid = valid && r0 + t * dr >= 0.0;
    }
  } else {
    float span = g3.w - g3.z;
    valid = abs(span) > 1.0e-9;
    float angle = Atan2(q.y - g3.y, q.x - g3.x);
    angle = angle < 0.0 ? angle + 6.283185307179586 : angle;
    t = valid ? (angle - g3.z) / span : 0.0;
  }
  vec4 color = vec4(0.0);
  if (valid) color = EvalStops(gradient + 5, count, Extend(t, extend), foreground);
  return color;
}

float Luminosity(vec3 c) { return dot(c, vec3(0.299, 0.587, 0.114)); }

vec3 ClipColor(vec3 c) {
  float l = Luminosity(c);
  float lo = min(min(c.r, c.g), c.b);
  float hi = max(max(c.r, c.g), c.b);
  vec3 r = c;
  if (lo < 0.0 && l - lo > 0.0) r = l + (r - l) * l / (l - lo);
  if (hi > 1.0 && hi - l > 0.0) r = l + (r - l) * (1.0 - l) / (hi - l);
  return r;
}

vec3 SetLuminosity(vec3 c, float l) { return ClipColor(c + (l - Luminosity(c))); }

float Saturation(vec3 c) {
  return max(max(c.r, c.g), c.b) - min(min(c.r, c.g), c.b);
}

vec3 SetSaturation(vec3 c, float s) {
  float lo = min(min(c.r, c.g), c.b);
  float hi = max(max(c.r, c.g), c.b);
  vec3 r = hi > lo ? (c - lo) * s / (hi - lo) : vec3(0.0);
  return r;
}

// The separable blend of modes 13 to 23 on straight colors, all three
// channels in one copy: three inlined per-channel copies in the paint loop
// took minutes to compile on SwiftShader under ANGLE.
vec3 BlendSeparable(vec3 s, vec3 d, int mode) {
  vec3 r = s * d;
  if (mode == 13) {
    r = s + d - s * d;
  } else if (mode == 14) {
    r = mix(2.0 * s * d, 1.0 - 2.0 * (1.0 - s) * (1.0 - d),
            greaterThan(d, vec3(0.5)));
  } else if (mode == 15) {
    r = min(s, d);
  } else if (mode == 16) {
    r = max(s, d);
  } else if (mode == 17) {
    vec3 q = min(vec3(1.0), d / max(1.0 - s, vec3(1.0e-30)));
    r = mix(mix(q, vec3(1.0), greaterThanEqual(s, vec3(1.0))), vec3(0.0),
            lessThanEqual(d, vec3(0.0)));
  } else if (mode == 18) {
    vec3 q = 1.0 - min(vec3(1.0), (1.0 - d) / max(s, vec3(1.0e-30)));
    r = mix(mix(q, vec3(0.0), lessThanEqual(s, vec3(0.0))), vec3(1.0),
            greaterThanEqual(d, vec3(1.0)));
  } else if (mode == 19) {
    r = mix(2.0 * s * d, 1.0 - 2.0 * (1.0 - s) * (1.0 - d),
            greaterThan(s, vec3(0.5)));
  } else if (mode == 20) {
    vec3 soft_d = mix(((16.0 * d - 12.0) * d + 4.0) * d, sqrt(d),
                      greaterThan(d, vec3(0.25)));
    r = mix(d - (1.0 - 2.0 * s) * d * (1.0 - d),
            d + (2.0 * s - 1.0) * (soft_d - d), greaterThan(s, vec3(0.5)));
  } else if (mode == 21) {
    r = abs(s - d);
  } else if (mode == 22) {
    r = s + d - 2.0 * s * d;
  }
  return r;
}

// Composites src over dst (both premultiplied) by a COLR composite mode.
vec4 Composite(vec4 src, vec4 dst, int mode) {
  float sa = src.a;
  float da = dst.a;
  vec4 r = src + dst * (1.0 - sa);
  if (mode == 0) r = vec4(0.0);
  if (mode == 1) r = src;
  if (mode == 2) r = dst;
  if (mode == 4) r = dst + src * (1.0 - da);
  if (mode == 5) r = src * da;
  if (mode == 6) r = dst * sa;
  if (mode == 7) r = src * (1.0 - da);
  if (mode == 8) r = dst * (1.0 - sa);
  if (mode == 9) r = src * da + dst * (1.0 - sa);
  if (mode == 10) r = dst * sa + src * (1.0 - da);
  if (mode == 11) r = src * (1.0 - da) + dst * (1.0 - sa);
  if (mode == 12) r = min(src + dst, vec4(1.0));
  if (mode >= 13) {
    vec3 us = sa > 0.0 ? src.rgb / sa : vec3(0.0);
    vec3 ud = da > 0.0 ? dst.rgb / da : vec3(0.0);
    vec3 b = BlendSeparable(us, ud, mode);
    if (mode == 24) {
      b = SetLuminosity(SetSaturation(us, Saturation(ud)), Luminosity(ud));
    } else if (mode == 25) {
      b = SetLuminosity(SetSaturation(ud, Saturation(us)), Luminosity(ud));
    } else if (mode == 26) {
      b = SetLuminosity(us, Luminosity(ud));
    } else if (mode == 27) {
      b = SetLuminosity(ud, Luminosity(us));
    }
    r = vec4(sa * da * b + sa * (1.0 - da) * us + (1.0 - sa) * da * ud,
             sa + da - sa * da);
  }
  return clamp(r, 0.0, 1.0);
}

void main() {
  // Derivatives first, in uniform control flow (see the glyph shader).
  vec3 pixel = vec3(gl_FragCoord.xy, 1.0);
  vec3 h = vec3(dot(v_pixel_to_em0, pixel), dot(v_pixel_to_em1, pixel),
                dot(v_pixel_to_em2, pixel));
  vec2 em = h.xy / h.z;
  vec2 dx = dFdx(em);
  vec2 dy = dFdy(em);
  vec2 box = max(sqrt(dx * dx + dy * dy), vec2(1.0e-6));

  float rgb = v_glyph.z;
  vec4 foreground = vec4(floor(rgb / 65536.0) / 255.0,
                         floor(mod(rgb, 65536.0) / 256.0) / 255.0,
                         mod(rgb, 256.0) / 255.0, v_glyph.w);

  int base = int(v_glyph.x + 0.5);
  vec4 header = Fetch(base + 1);
  int remaining = int(header.x + 0.5);
  int cursor = base + int(header.y + 0.5);

  vec4 acc = vec4(0.0);
  // The group stack, eight deep (kPaintGroupDepth), as plain registers.
  vec4 g0 = vec4(0.0);
  vec4 g1 = vec4(0.0);
  vec4 g2 = vec4(0.0);
  vec4 g3 = vec4(0.0);
  vec4 g4 = vec4(0.0);
  vec4 g5 = vec4(0.0);
  vec4 g6 = vec4(0.0);
  vec4 g7 = vec4(0.0);
  int depth = 0;
  int clip_index = 0;
  float coverage = 1.0;

  // One step per clip and per op, so the coverage walk has one call site.
  for (int step = 0; step < kMaxPaintSteps; step++) {
    if (remaining <= 0) break;
    vec4 op = Fetch(cursor);
    int kind = int(op.x + 0.5);
    if (kind <= 1) {
      vec4 more = Fetch(cursor + 1);
      int clips = int(op.y + 0.5);
      if (clip_index < clips && coverage > 0.0) {
        float offset = clip_index == 0 ? op.z
                     : (clip_index == 1 ? op.w
                     : (clip_index == 2 ? more.x : more.y));
        coverage *= ClipCoverage(base + int(offset + 0.5), em, box);
        clip_index++;
      } else {
        vec4 color = vec4(0.0);
        if (coverage > 0.0) {
          if (kind == 1) {
            color = Gradient(base + int(more.w + 0.5), em, foreground);
          } else {
            vec4 c = Fetch(cursor + 2);
            vec4 straight = more.z > 0.5 ? vec4(foreground.rgb, foreground.a * c.a) : c;
            color = vec4(straight.rgb * straight.a, straight.a);
          }
        }
        vec4 src = color * clamp(coverage, 0.0, 1.0);
        acc = src + acc * (1.0 - src.a);
        cursor += 3;
        remaining--;
        clip_index = 0;
        coverage = 1.0;
      }
    } else if (kind == 2) {
      if (depth == 0) g0 = acc;
      if (depth == 1) g1 = acc;
      if (depth == 2) g2 = acc;
      if (depth == 3) g3 = acc;
      if (depth == 4) g4 = acc;
      if (depth == 5) g5 = acc;
      if (depth == 6) g6 = acc;
      if (depth == 7) g7 = acc;
      depth++;
      acc = vec4(0.0);
      cursor += 1;
      remaining--;
    } else {
      depth--;
      vec4 dst = depth < 4
          ? (depth == 0 ? g0 : (depth == 1 ? g1 : (depth == 2 ? g2 : g3)))
          : (depth == 4 ? g4 : (depth == 5 ? g5 : (depth == 6 ? g6 : g7)));
      acc = Composite(acc, dst, int(op.y + 0.5));
      cursor += 1;
      remaining--;
    }
  }
  frag_color = acc * v_color;
}
