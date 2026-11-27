// Expands curve-lane glyph records into quads on the node's local XY plane,
// facing -z, for text drawn in the scene under a material's text variant. Writes the
// engine's standard varyings, so the material's Surface() runs unchanged,
// plus the glyph varyings text.glsl turns into coverage.
//
// Each quad covers its glyph's curve extents dilated by a pixel on screen,
// as the canvas glyph stage does (its dilation is credited in
// THIRD_PARTY_NOTICES.md, Glyph curve encoding), so every sample of a pixel
// the glyph reaches lies inside it. Font units map to target pixels through
// a projective map passed as constant varyings, which stays exact however
// coarsely the rasterizer snaps vertices. See lib/src/text/text_glyphs.dart
// for the record layout.

#include <material_vertex.glsl>

uniform FrameInfo {
  mat4 camera_transform;
  mat4 model_transform;
  vec4 camera_position;  // xyz
  // xy the view's size in pixels, zw its top left in the target.
  vec4 viewport;
  // xy the layout box's top-left on the local plane, zw one over its width
  // and height, for texture coordinates over the whole text.
  vec4 uv_box;
  // The material's depth-layer offset (xy), see ApplyDepthOffset.
  vec4 depth_offset;
  // x how far the text's effects reach past its glyphs, in local units.
  vec4 effect;
}
frame_info;

#include <depth_bias.glsl>
#include <normal_transform.glsl>

// The shared unit quad (slot 0), corners in [0, 1].
in vec2 corner;

// The glyph record (slot 1, per instance), in the node's local space.
in vec4 i_axes;    // one font unit along x (xy) and y (zw)
in vec4 i_origin;  // xyz the glyph origin
in vec4 i_color;   // linear RGBA, straight alpha
in vec4 i_extents; // the curve extents in font units, min xy then max xy
in vec4 i_glyph;   // x the glyph's first data texel, y units per em

out highp vec4 v_glyph;
// Rows of the map from target pixels (x, y, 1), y down, to font units
// (x, y, w).
out highp vec3 v_pixel_to_em0;
out highp vec3 v_pixel_to_em1;
out highp vec3 v_pixel_to_em2;
// The position in font units, interpolated, for passes that cannot use the
// pixel map (see text.glsl).
out highp vec2 v_em;
// Font units per local unit along the glyph's axes.
out highp float v_local_to_em;

void main() {
  mat4 model = frame_info.model_transform;
  mat4 m = frame_info.camera_transform * model;
  // Font units per local unit; the axes are an equal, orthogonal pair.
  float local_to_em = 1.0 / max(length(i_axes.xy), 1.0e-12);
  // The quad grows to hold the effects drawn beneath the glyph.
  float reach = frame_info.effect.x * local_to_em;
  vec2 em = mix(i_extents.xy - reach, i_extents.zw + reach, corner);
  vec3 position =
      i_origin.xyz + vec3(i_axes.xy * em.x + i_axes.zw * em.y, 0.0);

  // Outward along both of the glyph's axes at this corner, then far enough
  // that the quad's edge moves a pixel on screen.
  vec2 side = corner * 2.0 - 1.0;
  vec2 normal = normalize(i_axes.xy) * side.x + normalize(i_axes.zw) * side.y;
  vec2 n = normalize(normal);
  vec4 clip_position = m * vec4(position, 1.0);
  vec4 clip_normal = m * vec4(n, 0.0, 0.0);
  float s = clip_position.w;
  float t = clip_normal.w;
  float u = (s * clip_normal.x - t * clip_position.x) * frame_info.viewport.x;
  float v = (s * clip_normal.y - t * clip_position.y) * frame_info.viewport.y;
  float s2 = s * s;
  float st = s * t;
  float uv = u * u + v * v;
  float denom = uv - st * st;
  float d = abs(denom) > 1.0 / 16777216.0 && frame_info.viewport.x > 0.0
                ? 2.0 * s2 * (st + sqrt(uv)) / denom
                : 0.0;
  vec2 shift = d * normal;
  position.xy += shift;

  vec4 world = model * vec4(position, 1.0);
  vec4 clip = frame_info.camera_transform * world;
  gl_Position = ApplyDepthOffset(
      clip, vec4(frame_info.depth_offset.xy, 0.0, 0.0), vec3(0.0),
      frame_info.camera_transform, world.xyz, frame_info.camera_position.xyz);

  // Text faces -z and reads along +x when viewed along +z, the node's
  // forward, with +y up (the engine's basis is left-handed). The bitangent,
  // cross(normal, tangent) times the sign, points up the text, against V.
  vec3 world_normal = WorldNormalMatrix(mat3(model)) * vec3(0.0, 0.0, -1.0);
  vec3 world_tangent = mat3(model) * vec3(1.0, 0.0, 0.0);
  float tangent_sign = determinant(mat3(model)) < 0.0 ? 1.0 : -1.0;
  v_position = world.xyz;
  v_viewvector = frame_info.camera_position.xyz - world.xyz;
  v_normal = UnitOrZero(world_normal);
  v_tangent = vec4(UnitOrZero(world_tangent), tangent_sign);
  // UV 0 spans the whole text's box, top-left at the origin; UV 1 spans
  // this glyph's curve extents, from its bottom-left.
  v_texture_coords = vec2(position.x - frame_info.uv_box.x,
                          frame_info.uv_box.y - position.y) *
                     frame_info.uv_box.zw;
  vec2 em_shift = vec2(dot(shift, i_axes.xy) / dot(i_axes.xy, i_axes.xy),
                       dot(shift, i_axes.zw) / dot(i_axes.zw, i_axes.zw));
  v_em = em + em_shift;
  v_texture_coords_1 = (v_em - i_extents.xy) / max(i_extents.zw - i_extents.xy, 1e-6);
  v_color = i_color;
  v_glyph = i_glyph;
  v_local_to_em = local_to_em;

  // Font units to target pixels as a projective map: font units to clip
  // (the record's axes and origin through the model and camera, keeping
  // clip x, y and w), then clip to the view's pixels with row 0 at the top,
  // offset by where the view sits in its target. Its inverse
  // by adjugate, since WGSL has no matrix inverse.
  vec4 per_x = m * vec4(i_axes.xy, 0.0, 0.0);
  vec4 per_y = m * vec4(i_axes.zw, 0.0, 0.0);
  vec4 at_origin = m * vec4(i_origin.xyz, 1.0);
  mat3 em_to_clip = mat3(vec3(per_x.x, per_x.y, per_x.w),
                         vec3(per_y.x, per_y.y, per_y.w),
                         vec3(at_origin.x, at_origin.y, at_origin.w));
  vec2 size = frame_info.viewport.xy;
  vec2 origin = frame_info.viewport.zw;
  mat3 clip_to_pixels =
      mat3(vec3(0.5 * size.x, 0.0, 0.0), vec3(0.0, -0.5 * size.y, 0.0),
           vec3(0.5 * size.x + origin.x, 0.5 * size.y + origin.y, 1.0));
  mat3 h = clip_to_pixels * em_to_clip;
  vec3 c0 = h[0], c1 = h[1], c2 = h[2];
  v_pixel_to_em0 = cross(c1, c2);
  v_pixel_to_em1 = cross(c2, c0);
  v_pixel_to_em2 = cross(c0, c1);
}
