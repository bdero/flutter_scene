// Expands curve-lane glyph records (128 bytes each, one per instance) into
// quads over each glyph's curve extents, dilated by a pixel on screen. The
// dilation is ported from the glyph vertex stage credited in
// THIRD_PARTY_NOTICES.md (Glyph curve encoding), which stays correct under
// perspective, at twice its half pixel: every
// sample of a pixel whose footprint reaches the glyph must lie inside the
// quad, or a multisampled target resolves the pixel's coverage scaled by the
// fraction of samples covered. See lib/src/canvas/quad_records.dart for the
// layout.

precision highp float;

uniform GlyphInfo {
  // Layer space to clip space.
  mat4 view_transform;
  // xy the target size in pixels.
  vec4 viewport;
}
glyph_info;

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The record (slot 1, per instance).
in vec4 i_axes;    // one font unit along x (xy) and y (zw), in layer units
in vec4 i_origin;  // xy the glyph origin in layer units, z flags, w depth
in vec4 i_color;   // premultiplied RGBA
in vec4 i_extents; // the curve extents in font units, min xy then max xy
in vec4 i_glyph;   // x the glyph's first data texel, y units per em

out vec2 v_em;
out vec4 v_color;
out vec2 v_glyph;

void main() {
  vec2 em = mix(i_extents.xy, i_extents.zw, corner);
  vec2 position = i_origin.xy + i_axes.xy * em.x + i_axes.zw * em.y;

  // Outward along both of the glyph's axes at this corner.
  vec2 side = corner * 2.0 - 1.0;
  vec2 normal = normalize(i_axes.xy) * side.x + normalize(i_axes.zw) * side.y;
  vec2 n = normalize(normal);
  mat4 m = glyph_info.view_transform;
  vec4 clip_position = m * vec4(position, 0.0, 1.0);
  vec4 clip_normal = m * vec4(n, 0.0, 0.0);
  float s = clip_position.w;
  float t = clip_normal.w;
  float u = (s * clip_normal.x - t * clip_position.x) * glyph_info.viewport.x;
  float v = (s * clip_normal.y - t * clip_position.y) * glyph_info.viewport.y;
  float s2 = s * s;
  float st = s * t;
  float uv = u * u + v * v;
  float denom = uv - st * st;
  float d = abs(denom) > 1.0 / 16777216.0
                ? 2.0 * s2 * (st + sqrt(uv)) / denom
                : 0.0;
  vec2 shift = d * normal;
  position += shift;
  // Font units move by the inverse of the axes.
  float det = i_axes.x * i_axes.w - i_axes.y * i_axes.z;
  if (abs(det) > 0.0) {
    em += vec2(i_axes.w * shift.x - i_axes.z * shift.y,
               -i_axes.y * shift.x + i_axes.x * shift.y) / det;
  }

  gl_Position = m * vec4(position, 0.0, 1.0);
  // Depth is the record's, as for quads, so a view that moves the layer
  // out of its plane (a perspective tilt) is not clipped by depth.
  gl_Position.z = i_origin.w * gl_Position.w;
  v_em = em;
  v_color = i_color;
  v_glyph = i_glyph.xy;
}
