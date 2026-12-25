// Terrain patch vertex shader (CDLOD).
//
// One shared grid patch is drawn instanced; each instance places the patch
// over one quadtree node of a terrain region and the vertex stage fetches
// heights from the region's height texture. Near a node's outer range the
// odd vertices morph toward the parent grid, so a node fully becomes its
// parent before the selection switches and neighboring nodes at different
// levels meet without cracks, stitching, or skirts.
//
// Heights are fetched, never filtered, since linear filtering of 32-bit
// floats is optional.

uniform FrameInfo {
  mat4 camera_transform;
  mat4 model_transform;
  vec4 camera_position; // xyz world-space camera
  vec4 local_camera;    // xyz terrain-local camera
  // x, y: region origin in terrain-local units. z: units between samples.
  // w: samples per region side.
  vec4 region_info;
  // x: the level-0 range in terrain-local units. y: the fraction of a
  // level's range where morphing begins. z: quads per patch side.
  vec4 lod_info;
  // The draw's depth-layer offset, see ApplyDepthOffset.
  vec4 depth_offset;
}
frame_info;

uniform highp sampler2D height_texture;

#include <depth_bias.glsl>
#include <normal_transform.glsl>

// The shared patch grid, 0..1 across the patch.
in vec2 patch_uv;

// Per-instance node placement. x, y: node origin in region-local samples.
// z: node size in samples. w: the node's LOD level.
in vec4 i_patch;

out vec3 v_position;
out vec3 v_normal;
out vec3 v_viewvector;
out vec2 v_texture_coords;
out vec2 v_texture_coords_1;
out vec4 v_color;
out vec4 v_tangent;

float SampleHeight(ivec2 coord) {
  int edge = int(frame_info.region_info.w) - 1;
  return texelFetch(height_texture, clamp(coord, ivec2(0), ivec2(edge)), 0).r;
}

// Bilinear height at a fractional sample coordinate. Morphed vertices land
// between parent samples, and the average of the two neighbors is exactly the
// coarse edge's interpolated height, so a fully morphed edge matches its
// coarser neighbor.
float FetchHeight(vec2 sample_pos) {
  float edge = frame_info.region_info.w - 1.0;
  vec2 p = clamp(sample_pos, vec2(0.0), vec2(edge));
  ivec2 i0 = ivec2(floor(p));
  vec2 f = p - vec2(i0);
  return mix(mix(SampleHeight(i0), SampleHeight(i0 + ivec2(1, 0)), f.x),
             mix(SampleHeight(i0 + ivec2(0, 1)), SampleHeight(i0 + ivec2(1, 1)),
                 f.x),
             f.y);
}

// The terrain-local normal at a sample, differenced over `reach` samples. The
// color pass shades with the region's normal map instead.
vec3 FetchNormal(vec2 sample_pos, float reach) {
  int edge = int(frame_info.region_info.w) - 1;
  ivec2 center = ivec2(floor(sample_pos + 0.5));
  int span = max(int(reach), 1);
  ivec2 low = max(center - ivec2(span), ivec2(0));
  ivec2 high = min(center + ivec2(span), ivec2(edge));
  vec2 run = vec2(high - low) * frame_info.region_info.z;
  float rise_x = SampleHeight(ivec2(high.x, center.y)) -
                 SampleHeight(ivec2(low.x, center.y));
  float rise_z = SampleHeight(ivec2(center.x, high.y)) -
                 SampleHeight(ivec2(center.x, low.y));
  return normalize(vec3(-rise_x / run.x, 1.0, -rise_z / run.y));
}

void main() {
  float spacing = frame_info.region_info.z;
  float patch_quads = frame_info.lod_info.z;
  float lod_step = i_patch.z / patch_quads;

  // The unmorphed sample position, on this level's grid.
  vec2 grid = patch_uv * patch_quads;
  vec2 sample_pos = i_patch.xy + grid * lod_step;

  // Morph by the true 3D camera distance at this vertex, so a high camera
  // over a valley does not over-tessellate the ground below it. Measured in
  // terrain-local space, as the selection is.
  vec2 local_xz = frame_info.region_info.xy + sample_pos * spacing;
  vec3 unmorphed = vec3(local_xz.x, FetchHeight(sample_pos), local_xz.y);
  float dist = distance(frame_info.local_camera.xyz, unmorphed);
  // Morph completes slightly before the selection can hand this area to the
  // coarser level, so the edge is fully on the parent grid first.
  float morph_end = frame_info.lod_info.x * exp2(i_patch.w) * 0.95;
  float morph_start = morph_end * frame_info.lod_info.y;
  float morph =
      clamp((dist - morph_start) / (morph_end - morph_start), 0.0, 1.0);

  // Slide odd vertices toward the parent (even) grid.
  vec2 odd = fract(grid * 0.5) * 2.0;
  vec2 morphed_sample = i_patch.xy + (grid - odd * morph) * lod_step;
  vec2 morphed_xz = frame_info.region_info.xy + morphed_sample * spacing;
  vec3 local = vec3(morphed_xz.x, FetchHeight(morphed_sample), morphed_xz.y);
  vec4 world = frame_info.model_transform * vec4(local, 1.0);

  v_position = world.xyz;
  gl_Position = ApplyDepthOffset(
      frame_info.camera_transform * world, frame_info.depth_offset,
      frame_info.model_transform[3].xyz, frame_info.camera_transform,
      world.xyz, frame_info.camera_position.xyz);
  v_viewvector = frame_info.camera_position.xyz - world.xyz;
  mat3 rotation = mat3(frame_info.model_transform);
  v_normal = UnitOrZero(rotation * FetchNormal(morphed_sample, lod_step));
  // The terrain-local position, which the surface maps layers and the
  // region's maps from.
  v_texture_coords = local.xz;
  v_texture_coords_1 = vec2(local.y, 0.0);
  // The node's X and Y axes, to turn the terrain-local normal map to world.
  // TODO(terrain-non-uniform-scale): carry a normal matrix, since a node with
  // different scales per axis shades wrong.
  v_tangent = vec4(UnitOrZero(rotation[0]), 1.0);
  v_color = vec4(UnitOrZero(rotation[1]), 1.0);
}
