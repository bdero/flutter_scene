// The fragment side of 2D canvas shape records, shared by the color shader
// and the depth prepass, shadow and motion vector outputs. Include after the
// precision statement.
//
// Shades analytic 2D canvas shapes the way Impeller's signed distance shapes
// do (impeller/entity/shaders/uber_sdf_common.glsl and sdf_utils.glsl), so
// edges match Flutter's canvas: the same distance functions, pixel sizes,
// one pixel of smoothstep coverage, and the luma-weighted gamma correction of
// partial coverage. Display-referred like the quad shader.
//
// Derivatives are taken in top-level code, never inside the branch on the
// shape type, which is uniform per primitive but not per draw.


in vec2 v_position;
in vec4 v_color;
in vec4 v_shape;
in vec4 v_radii;
in vec4 v_stroke;
in vec2 v_pixel_size;
in float v_scene;
in float v_cutout;
in vec4 v_gradient;
in vec4 v_gradient_points;
// Planar view depth, read only by the depth prepass output.
in float v_view_depth;

#ifdef CANVAS_MATERIAL
// For a material, after the varyings every shape shader reads so theirs keep
// their locations: xy 0 to 1 across the shape's bounds, zw the point in
// layer units.
in vec4 v_material;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item.glsl>
#endif
#endif

// One ramp of straight-alpha colors a row (GradientRamps).
uniform sampler2D gradient_ramp;

const float kHalfSqrtTwo = 0.70710678118;

float distanceFromCircle(vec2 p, float radius) {
  return length(p) - radius;
}

float distanceFromRect(vec2 p, vec2 b) {
  vec2 d = abs(p) - b;
  return length(max(d, 0.0)) + min(max(d.x, d.y), 0.0);
}

float distanceFromOval(vec2 p, vec2 ab) {
  p = abs(p);
  vec2 q = ab * (p - ab);
  float w = (q.x < q.y) ? 1.570796327 : 0.0;
  for (int i = 0; i < 5; i++) {
    vec2 cs = vec2(cos(w), sin(w));
    vec2 u = ab * vec2(cs.x, cs.y);
    vec2 v = ab * vec2(-cs.y, cs.x);
    w = w + dot(p - u, v) / (dot(p - u, u) + dot(v, v));
  }
  float d = length(p - ab * vec2(cos(w), sin(w)));
  return (dot(p / ab, p / ab) > 1.0) ? d : -d;
}

float distanceFromRoundedRect(vec2 p, vec2 b, vec4 r) {
  r.xy = (p.x > 0.0) ? r.xy : r.zw;
  r.x = (p.y > 0.0) ? r.x : r.y;
  vec2 q = abs(p) - b + r.x;
  return min(max(q.x, q.y), 0.0) + length(max(q, 0.0)) - r.x;
}

float distanceFromChamferRect(vec2 p, vec2 half_size, float chamfer_size) {
  p = abs(p);
  float d1 = max(p.x - half_size.x, p.y - half_size.y);
  float d2 =
      (p.x + p.y - half_size.x - half_size.y + chamfer_size) * kHalfSqrtTwo;
  return max(d1, d2);
}

float rectPixelSize(vec2 p, vec2 size) {
  vec2 distance = abs(abs(p) - size);
  return (distance.x < distance.y) ? v_pixel_size.x : v_pixel_size.y;
}

float roundRectPixelSize(vec2 p, vec2 size, vec2 device_pixel_size) {
  vec4 r = v_radii;
  r.xy = (p.x > 0.0) ? r.xy : r.zw;
  float radius = (p.y > 0.0) ? r.x : r.y;
  vec2 q = abs(p) - (size - radius);
  float pixel_size;
  if (q.x > 0.0 && q.y > 0.0) {
    pixel_size = length(normalize(q) * device_pixel_size);
  } else {
    pixel_size = (q.x > q.y) ? device_pixel_size.x : device_pixel_size.y;
  }
  return pixel_size;
}

// sdSuperellipse from the engine's sdf_functions.glsl: the distance to the
// superellipse |x|^n + |y|^n = 1, bisecting for the nearest point.
float distanceFromSuperellipse(vec2 p, float n) {
  p = abs(p);
  if (p.y > p.x) {
    p = p.yx;
  }
  n = 2.0 / n;
  float xa = 0.0;
  float xb = 6.28318530718 / 8.0;
  for (int i = 0; i < 6; i++) {
    float x = 0.5 * (xa + xb);
    float c = cos(x);
    float s = sin(x);
    float cn = pow(c, n);
    float sn = pow(s, n);
    float y = (p.x - cn) * cn * s * s - (p.y - sn) * sn * c * c;
    if (y < 0.0) {
      xa = x;
    } else {
      xb = x;
    }
  }
  vec2 qa = pow(vec2(cos(xa), sin(xa)), vec2(n));
  vec2 qb = pow(vec2(cos(xb), sin(xb)), vec2(n));
  vec2 pa = p - qa;
  vec2 ba = qb - qa;
  float h = clamp(dot(pa, ba) / dot(ba, ba), 0.0, 1.0);
  return length(pa - ba * h) * sign(pa.x * ba.y - pa.y * ba.x);
}

// Whether a point [p_rel] from an octant's corner circle center lies within
// the circle's span of the 45 degree midline (rse_sdf.glsl).
bool inCornerCircle(vec2 p_rel, float span) {
  float theta = atan(p_rel.y, p_rel.x);
  float d_theta = theta - 0.78539816340;
  d_theta = mod(d_theta + 3.14159265359, 6.28318530718) - 3.14159265359;
  return abs(d_theta) < abs(span);
}

// One octant of a rounded superellipse (rse_sdf.glsl): the corner circle's
// distance within its span of the 45 degree midline, else the
// superellipse's.
float distanceFromSuperellipseOctant(vec2 p_oct, vec2 circle_center,
                                     float radius, float span,
                                     float axis_length, float degree) {
  vec2 p_rel = p_oct - circle_center;
  if (inCornerCircle(p_rel, span)) {
    return length(p_rel) - radius;
  }
  return distanceFromSuperellipse(p_oct / axis_length, degree) * axis_length;
}

// distanceFromRSEOctantWithGrad (rse_sdf.glsl): the octant's distance and
// its approximate gradient.
vec3 distanceFromSuperellipseOctantWithGradient(vec2 p_oct, vec2 circle_center,
                                                float radius, float span,
                                                float axis_length,
                                                float degree) {
  vec2 p_rel = p_oct - circle_center;
  if (inCornerCircle(p_rel, span)) {
    return vec3(length(p_rel) - radius, normalize(p_rel));
  }
  vec2 clamped = max(p_oct, vec2(0.001));
  vec2 safe = clamped / max(clamped.x, clamped.y);
  vec2 gradient = normalize(pow(safe, vec2(degree - 1.0)));
  return vec3(
      distanceFromSuperellipse(p_oct / axis_length, degree) * axis_length,
      gradient);
}

// The quadrant Flutter's canvas assigns [p] in a rounded superellipse
// whose corners differ (complex_rse.frag): bottom right 0, top right 1,
// bottom left 2, top left 3, by the rays from the center to where each
// side splits (top, bottom, left, right in v_stroke).
float superellipseQuadrantOf(vec2 p, vec2 size) {
  vec4 splits = v_stroke;
  vec2 t = vec2(splits.x, -size.y);
  vec2 r = vec2(size.x, splits.w);
  vec2 b = vec2(splits.y, size.y);
  vec2 l = vec2(-size.x, splits.z);
  float ct = t.x * p.y - t.y * p.x;
  float cr = r.x * p.y - r.y * p.x;
  float cb = b.x * p.y - b.y * p.x;
  float cl = l.x * p.y - l.y * p.x;
  if ((cr < 0.0 || cr == 0.0 && p.x > 0.0) &&
      (ct > 0.0 || ct == 0.0 && p.x > 0.0)) {
    return 1.0;
  }
  if ((cb < 0.0 || cb == 0.0 && p.x > 0.0) &&
      (cr > 0.0 || cr == 0.0 && p.x > 0.0)) {
    return 0.0;
  }
  if (cb >= 0.0 && cl <= 0.0) {
    return 2.0;
  }
  return 3.0;
}

// A quadrant's frame (complex_rse.frag): [p] in its mirrored local space
// about its center where the sides split, and its extent from there.
void superellipseQuadrantFrame(vec2 p, vec2 size, float quadrant,
                               out vec2 p_local, out vec2 extents) {
  vec4 splits = v_stroke;
  vec2 q_sign = quadrant < 0.5   ? vec2(1.0, 1.0)
                : quadrant < 1.5 ? vec2(1.0, -1.0)
                : quadrant < 2.5 ? vec2(-1.0, 1.0)
                                 : vec2(-1.0, -1.0);
  vec2 q_center = vec2(q_sign.y > 0.0 ? splits.y : splits.x,
                       q_sign.x > 0.0 ? splits.w : splits.z);
  p_local = (p - q_center) * q_sign;
  extents = abs(size * q_sign - q_center);
}

// The distance to a quadrant's own rect, which is all of its distance
// along the flat sides where it meets the next quadrant.
float distanceFromQuadrantRect(vec2 p_local, vec2 extents) {
  vec2 d_rect = p_local - extents;
  return length(max(d_rect, 0.0)) + min(max(d_rect.x, d_rect.y), 0.0);
}

// getQuadrantDistance (complex_rse.frag): the distance to [quadrant] of a
// rounded superellipse whose corners differ, its two octants scaled from a
// square-like one about the quadrant's center where the sides split.
float distanceFromSuperellipseQuadrant(vec2 p, vec2 size, float quadrant) {
  vec2 p_local;
  vec2 extents;
  superellipseQuadrantFrame(p, size, quadrant, p_local, extents);
  float a_top = v_gradient_points.z;
  float a_right = v_gradient_points.w;
  // The scale from the normalized octants, one where an axis length is
  // zero.
  vec2 scale = vec2(a_top > 0.0 ? extents.x / a_top : 1.0,
                    a_right > 0.0 ? extents.y / a_right : 1.0);
  float dist_rect = distanceFromQuadrantRect(p_local, extents);
  // A sharp corner is all rect.
  if (p_local.x <= 0.0 || p_local.y <= 0.0 || v_radii.z < 0.5 ||
      v_radii.w < 0.5) {
    return dist_rect;
  }
  vec2 p_norm = max(p_local, 0.0) / scale;
  float c = a_top - a_right;
  bool top = p_norm.y + c > p_norm.x;
  vec3 dist_with_gradient =
      top ? distanceFromSuperellipseOctantWithGradient(
                p_norm + vec2(0.0, c), v_gradient.zw, v_radii.x, v_gradient.x,
                a_top, v_radii.z)
          : distanceFromSuperellipseOctantWithGradient(
                p_norm.yx - vec2(0.0, c), v_gradient_points.xy, v_radii.y,
                v_gradient.y, a_right, v_radii.w);
  vec2 gradient = top ? dist_with_gradient.yz : dist_with_gradient.zy;
  // Divided by the gradient's length, so it mixes with the rect's.
  float corner_dist = dist_with_gradient.x / length(gradient / scale);
  return max(dist_rect, corner_dist);
}

// distanceFromRoundedSuperellipse from the engine's uber_sdf_common.glsl:
// the first quadrant split along the line between its top and right
// octants, each a square-like rounded superellipse.
float distanceFromRoundedSuperellipse(vec2 p, vec2 size) {
  p = abs(p);
  float c = size.x - size.y;
  vec2 degree = v_radii.zw;
  vec2 radii = v_radii.xy;
  vec2 span = v_gradient.xy;
  if (p.y + c > p.x) {
    return distanceFromSuperellipseOctant(p + vec2(0.0, c), v_gradient.zw,
                                          radii.x, span.x, size.x, degree.x);
  }
  return distanceFromSuperellipseOctant(p.yx - vec2(0.0, c),
                                        v_gradient_points.xy, radii.y, span.y,
                                        size.y, degree.y);
}

// computeErf7 from the engine's rrect.glsl: the error function to seven
// terms.
float blurErf(float x) {
  x *= 1.1283791671;
  float xx = x * x;
  x = x + (0.24295 + (0.03395 + 0.0104 * xx) * xx) * (x * xx);
  return x / sqrt(1.0 + x * x);
}

// The coverage of a round rect blurred by a Gaussian
// (impeller/entity/shaders/rrect_blur.frag): its values ride in the radii
// (the adjusted half size, the radius and the corner's exponent) and the
// gradient points (one over the exponent, one over the standard deviation,
// the shorter side and the scale). See BlurredRoundRect.
float blurredRoundRectCoverage(vec2 p) {
  vec2 adjusted = abs(p) - v_radii.xy;
  // Never zero, which pow leaves undefined on some backends.
  vec2 positive = max(adjusted, vec2(1e-9));
  float d_pos = pow(pow(positive.x, v_radii.w) + pow(positive.y, v_radii.w),
                    v_gradient_points.x);
  float d = d_pos + min(max(adjusted.x, adjusted.y), 0.0) - v_radii.z;
  float s_inv = v_gradient_points.y;
  return v_gradient_points.w *
         (blurErf(s_inv * (v_gradient_points.z + d)) - blurErf(s_inv * d));
}

// Converts linear coverage alpha to perceptual alpha.
float gammaCorrectedAlpha(float alpha, vec3 foreground_rgb) {
  float alpha_dark = 1.0 - sqrt(1.0 - alpha);
  float alpha_light = sqrt(alpha);
  float luma = dot(foreground_rgb, vec3(0.2126, 0.7152, 0.0722));
  return mix(alpha_dark, alpha_light, luma);
}

// The shape's display-encoded color before its edge, straight alpha, and
// the coverage its edge, stroke and antialiasing leave of it. Call outside
// any branch, since it takes derivatives.
void CanvasShapeParts(out vec4 fill, out float coverage) {
  vec2 p = v_position;
  vec2 size = v_shape.zw;
  float type = v_shape.x;

  // Device pixel size in local units, from the position's derivatives (round
  // rects), taken here at the top level.
  vec2 device_dx = dFdx(v_position);
  vec2 device_dy = dFdy(v_position);
  vec2 device_pixel_size = vec2(length(vec2(device_dx.x, device_dy.x)),
                                length(vec2(device_dx.y, device_dy.y)));

  // The filled distance, and which pixel size measure the shape uses: its
  // own (rects, round rects) or the distance's gradient (circles, ovals).
  float base_sdf;
  // The quadrant a superellipse quadrant's pixel belongs to.
  float owner = -1.0;
  float own_pixel_size = 0.0;
  float use_own_pixel_size = 0.0;
  if (type < 0.5) {
    base_sdf = distanceFromCircle(p, size.x);
  } else if (type < 1.5) {
    base_sdf = distanceFromRect(p, size);
    own_pixel_size = rectPixelSize(p, size);
    use_own_pixel_size = 1.0;
  } else if (type < 2.5) {
    base_sdf = distanceFromOval(p, size);
  } else if (type < 3.5) {
    base_sdf = distanceFromRoundedRect(p, size, v_radii);
    own_pixel_size = roundRectPixelSize(p, size, device_pixel_size);
    use_own_pixel_size = 1.0;
  } else if (type < 4.5) {
    base_sdf = distanceFromRoundedSuperellipse(p, size);
  } else if (type < 5.5) {
    base_sdf = distanceFromCircle(p, size.x);
  } else if (type < 6.5) {
    // A record holds only its own quadrant, so at a neighbor's pixels,
    // which still feed its derivatives, it takes the neighbor's rect.
    // TODO(scene-canvas-superellipse): the rect stands in for the
    // neighbor's full distance, which bends away from it toward its
    // corner; matching that exactly takes every quadrant's parameters in
    // each record.
    owner = superellipseQuadrantOf(p, size);
    if (abs(owner - v_shape.y) < 0.5) {
      base_sdf = distanceFromSuperellipseQuadrant(p, size, v_shape.y);
    } else {
      vec2 p_local;
      vec2 extents;
      superellipseQuadrantFrame(p, size, owner, p_local, extents);
      base_sdf = distanceFromQuadrantRect(p_local, extents);
    }
  } else {
    // A gradient triangle or a blurred round rect, inside everywhere it
    // draws.
    base_sdf = -1.0;
  }
  float gradient_pixel_size = length(vec2(dFdx(base_sdf), dFdy(base_sdf)));
  float pixel_size =
      mix(gradient_pixel_size, own_pixel_size, use_own_pixel_size);

  float sdf = base_sdf;
  if (v_stroke.z > 0.5 && type < 5.5) {
    float half_stroke = max(v_stroke.x, pixel_size) * 0.5;
    if (type >= 0.5 && type < 1.5 && v_stroke.y < 0.5) {
      // Rect with a miter join.
      float outer = distanceFromRect(p, size + half_stroke);
      sdf = max(outer, -(base_sdf + half_stroke));
    } else if (type >= 0.5 && type < 1.5 && v_stroke.y < 1.5) {
      // Rect with a bevel join.
      float outer =
          distanceFromChamferRect(p, size + half_stroke, half_stroke);
      sdf = max(outer, -(base_sdf + half_stroke));
    } else {
      sdf = abs(base_sdf) - half_stroke;
    }
  }

  // A gradient replaces the color, keeping its alpha as opacity. The ramp is
  // sampled outside any branch, derivatives being implicit.
  // A superellipse carries its corner circles where gradients go.
  float kind = type > 3.5 && type < 6.5 ? 0.0 : v_gradient.x;
  vec2 to_end = v_gradient_points.zw - v_gradient_points.xy;
  float along = dot(p - v_gradient_points.xy, to_end) /
                max(dot(to_end, to_end), 1e-12);
  float out_from = length(p - v_gradient_points.xy) /
                   max(v_gradient_points.z, 1e-12);
  // A focal gradient is the two-point conical one dart:ui draws: circles
  // from radius 0 at the focal point (v_radii.zw) to the given circle, t
  // the largest root of |p - f - t (c - f)| = t r with t r at least 0.
  // Points no circle reaches stay clear.
  vec2 from_focal = p - v_radii.zw;
  vec2 focal_to_center = v_gradient_points.xy - v_radii.zw;
  float focal_radius = v_gradient_points.z;
  float qa = dot(focal_to_center, focal_to_center) -
             focal_radius * focal_radius;
  float qb = dot(from_focal, focal_to_center);
  float qc = dot(from_focal, from_focal);
  float focal_t;
  float reached = 1.0;
  if (abs(qa) < 1e-6 * focal_radius * focal_radius) {
    // The focal point on the circle: a single root.
    focal_t = qb > 0.0 ? qc / (2.0 * qb) : -1.0;
  } else {
    float disc = qb * qb - qa * qc;
    reached = step(0.0, disc);
    float root = sqrt(max(disc, 0.0));
    focal_t = qa > 0.0 ? (qb + root) / qa : (qb - root) / qa;
  }
  reached *= step(0.0, focal_t);
  float t = kind < 1.5 ? along : kind < 2.5 ? out_from : focal_t;
  // Clamp, repeat, mirror and decal, as dart:ui's TileMode numbers them.
  float tile = v_gradient.z;
  float inside = step(0.0, t) * step(t, 1.0);
  t = tile < 0.5   ? clamp(t, 0.0, 1.0)
      : tile < 1.5 ? fract(t)
      : tile < 2.5 ? 1.0 - abs(mod(t, 2.0) - 1.0)
                   : clamp(t, 0.0, 1.0);
  vec2 ramp_size = vec2(textureSize(gradient_ramp, 0));
  vec4 ramp = textureLod(
      gradient_ramp,
      vec2((t * (ramp_size.x - 1.0) + 0.5) / ramp_size.x,
           (v_gradient.y + 0.5) / ramp_size.y),
      0.0);
  ramp.a *= mix(1.0, inside, step(2.5, tile));
  ramp.a *= mix(1.0, reached, step(2.5, kind));
  vec4 color = kind > 0.5 ? vec4(ramp.rgb, ramp.a * v_color.a) : v_color;

  // No early return. One compiles to a loop the function breaks out of, and
  // Direct3D reads derivatives inside such a loop as zero, which would
  // harden every edge antialiased from the ones above.
  if (type > 7.5) {
    coverage = blurredRoundRectCoverage(p);
  } else if (type > 6.5) {
    // Whole pixels, multisampling smoothing the edges as it does for solid
    // path triangles.
    coverage = 1.0;
  } else if (type > 5.5) {
    // A superellipse quadrant shades only the pixels assigned it, with no
    // gamma correction (complex_rse.frag).
    if (abs(owner - v_shape.y) > 0.5) {
      discard;
    }
    float fade = pixel_size * 0.5;
    coverage = 1.0 - smoothstep(-fade, fade, sdf);
  } else if (type > 4.5) {
    // The engine's analytic circle where it draws no distance fields
    // (impeller/entity/shaders/circle.frag): half a pixel of smoothstep
    // measured toward the center, a stroke at least that wide, and no
    // gamma correction.
    float dist = length(p);
    vec2 toward = dist > 0.0 ? p / dist : vec2(1.0, 0.0);
    float local_toward =
        dot(vec2(length(device_dx), length(device_dy)), abs(toward));
    float half_width = max(v_stroke.x, local_toward) * 0.5;
    float filled = dist - size.x;
    float stroked =
        max(-(dist - (size.x - half_width)), dist - (size.x + half_width));
    float circle_sdf = mix(filled, stroked, step(0.5, v_stroke.z));
    float fade = local_toward * 0.5;
    coverage = 1.0 - smoothstep(-fade, fade, circle_sdf);
    // Nothing past the tessellated ring or disc the engine shades it on: a
    // pixel of padding past the stroke (at least a pixel wide) or the edge.
    float pixel = v_radii.x;
    float reach = mix(dist - size.x,
                      abs(dist - size.x) - 0.5 * max(v_stroke.x, pixel),
                      step(0.5, v_stroke.z));
    coverage *= step(reach, pixel);
  } else {
    // SDFAlpha with one pixel of antialiasing.
    float fade_size = pixel_size * 0.5;
    float alpha = 1.0 - smoothstep(-fade_size, fade_size, sdf);
    alpha = clamp(alpha, 0.0, 1.0);
    if (alpha < 1.0) {
      alpha = gammaCorrectedAlpha(alpha, color.rgb);
    }
    coverage = alpha;
  }
  fill = color;
}

// The shape's display-encoded color, premultiplied by alpha.
vec4 CanvasShapeColor() {
  vec4 fill;
  float coverage;
  CanvasShapeParts(fill, coverage);
  float a = fill.a * coverage;
  return vec4(fill.rgb * a, a);
}
