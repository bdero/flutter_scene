// The vertex side of 2D canvas glyph records, shared by the glyph vertex
// shader and the motion vector one. Include after the precision statement.
//
// Expands curve-lane glyph records (128 bytes each, one per instance) into
// quads over each glyph's curve extents, dilated by a pixel on screen. The
// dilation is ported from the glyph vertex stage credited in
// THIRD_PARTY_NOTICES.md (Glyph curve encoding), which stays correct under
// perspective, at twice its half pixel: every
// sample of a pixel whose footprint reaches the glyph must lie inside the
// quad, or a multisampled target resolves the pixel's coverage scaled by the
// fraction of samples covered. See lib/src/canvas/quad_records.dart for the
// layout.


uniform GlyphInfo {
  // Layer space to clip space.
  mat4 view_transform;
  // xy the target size in pixels, z 1 in a layer placed in the 3D world, w
  // 1 when its colors are scene-referred.
  vec4 viewport;
  // x the alpha below which a sample of a cut out layer is discarded, or -1
  // to blend.
  vec4 cutout;
  // Maps a layer-space point (x, y, 0, 1) to its planar view depth, for a
  // world layer drawn into the depth prepass.
  vec4 depth_row;
}
glyph_info;

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The record (slot 1, per instance).
in vec4 i_axes;    // one font unit along x (xy) and y (zw), in layer units
in vec4 i_origin;  // xy the glyph origin in layer units, z flags, w depth
in vec4 i_color;   // premultiplied RGBA
in vec4 i_extents; // the curve extents in font units, min xy then max xy
in vec4 i_glyph;   // x the glyph's first data texel, y units per em, zw
                   // the record kind's own values

out vec4 v_color;
// x the first data texel, y units per em, zw what the record kind adds (a
// color glyph's foreground as 24-bit RGB and alpha).
out vec4 v_glyph;
// Rows of the map from target pixels (x, y, 1), y down, to font units
// (x, y, w); constant across the glyph, so rasterizer snapping cannot shift
// it the way it shifts interpolated values.
out vec3 v_pixel_to_em0;
out vec3 v_pixel_to_em1;
out vec3 v_pixel_to_em2;
// 1 to decode the color to linear light. Declared last so the other
// varyings keep their locations.
out float v_scene;
out float v_cutout;
// Planar view depth, read only by the depth prepass output.
out float v_view_depth;

#ifdef CANVAS_MATERIAL
// What a material reads beyond the above. See canvas_glyph.glsl.
out vec4 v_material;
#ifdef CANVAS_MATERIAL_ITEM
#include <canvas_item_vertex.glsl>
#endif
#endif

// Places the glyph's corner, sets its varyings, and returns the layer-space
// point it placed (xy) and the corner in font units (zw).
vec4 CanvasGlyphVertex() {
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
  gl_Position = m * vec4(position, 0.0, 1.0);
  // Depth is the record's, as for quads, so a view that moves the layer
  // out of its plane (a perspective tilt) is not clipped by depth, unless
  // the layer stands in the 3D world and keeps its projected depth.
  gl_Position.z = mix(i_origin.w * gl_Position.w, gl_Position.z,
                      step(0.5, glyph_info.viewport.z));
  v_scene = glyph_info.viewport.w;
  v_cutout = glyph_info.cutout.x;
  v_color = i_color;
  v_glyph = i_glyph;

  // Font units to target pixels as a projective map: font units to layer
  // (the record's axes and origin), layer to clip (the view's x, y and w
  // rows), clip to pixels with row 0 at the top. Its inverse by adjugate,
  // since WGSL has no matrix inverse.
  mat3 em_to_layer = mat3(vec3(i_axes.xy, 0.0), vec3(i_axes.zw, 0.0),
                          vec3(i_origin.xy, 1.0));
  mat3 layer_to_clip = mat3(vec3(m[0][0], m[0][1], m[0][3]),
                            vec3(m[1][0], m[1][1], m[1][3]),
                            vec3(m[3][0], m[3][1], m[3][3]));
  vec2 size = glyph_info.viewport.xy;
  mat3 clip_to_pixels = mat3(vec3(0.5 * size.x, 0.0, 0.0),
                             vec3(0.0, -0.5 * size.y, 0.0),
                             vec3(0.5 * size.x, 0.5 * size.y, 1.0));
  mat3 h = clip_to_pixels * layer_to_clip * em_to_layer;
  vec3 c0 = h[0], c1 = h[1], c2 = h[2];
  // Rows of the adjugate (the inverse up to scale, which the projective
  // divide removes).
  v_pixel_to_em0 = cross(c1, c2);
  v_pixel_to_em1 = cross(c2, c0);
  v_pixel_to_em2 = cross(c0, c1);
  v_view_depth = dot(glyph_info.depth_row, vec4(position, 0.0, 1.0));
#ifdef CANVAS_MATERIAL
  // TODO(canvas-material-item-rect): pass the item's rect, so a run's
  // glyphs share one uv across the text.
  v_material = vec4(corner, position);
#ifdef CANVAS_MATERIAL_ITEM
  CanvasItemVertex();
#endif
#endif
  return vec4(position, em);
}
