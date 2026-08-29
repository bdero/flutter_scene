// Terrain patch vertex shader (CDLOD).
//
// One shared grid patch is drawn instanced; each instance places the patch
// over one quadtree node of a terrain region and the vertex stage fetches
// heights from the region's height texture. Near a node's outer range the
// odd vertices morph toward the parent grid, so a node fully becomes its
// parent before the selection switches and neighboring nodes at different
// levels meet without cracks, stitching, or skirts.
//
// The morph target height is fetched with a manual bilinear (texelFetch x4)
// so no float-texture filtering is required, which WebGL2 cannot guarantee.

uniform FrameInfo {
  mat4 camera_transform;
  mat4 model_transform;
  vec4 camera_position; // xyz world-space camera
  // x, y: region origin in terrain-local units. z: world units between
  // samples. w: samples per region side.
  vec4 region_info;
  // x: the level-0 morph range in world units. y: the fraction of a level's
  // range where morphing begins. z: quads per patch side. w: unused.
  vec4 lod_info;
}
frame_info;

uniform highp sampler2D height_texture;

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

// Bilinear height at a fractional sample coordinate, from unfiltered
// texelFetch. Morphed vertices land between parent samples, and the average
// of the two neighbors is exactly the coarse edge's interpolated height, so
// a fully morphed edge matches its coarser neighbor bit for bit.
float FetchHeight(vec2 sample_pos) {
  float edge = frame_info.region_info.w - 1.0;
  vec2 p = clamp(sample_pos, vec2(0.0), vec2(edge));
  ivec2 i0 = ivec2(floor(p));
  ivec2 i1 = min(i0 + ivec2(1), ivec2(int(edge)));
  vec2 f = p - vec2(i0);
  float h00 = texelFetch(height_texture, i0, 0).r;
  float h10 = texelFetch(height_texture, ivec2(i1.x, i0.y), 0).r;
  float h01 = texelFetch(height_texture, ivec2(i0.x, i1.y), 0).r;
  float h11 = texelFetch(height_texture, i1, 0).r;
  return mix(mix(h00, h10, f.x), mix(h01, h11, f.x), f.y);
}

void main() {
  float spacing = frame_info.region_info.z;
  float patch_quads = frame_info.lod_info.z;
  float lod_step = i_patch.z / patch_quads;

  // The unmorphed sample position, on this level's grid.
  vec2 grid = patch_uv * patch_quads;
  vec2 sample_pos = i_patch.xy + grid * lod_step;

  // Morph factor from the true 3D camera distance at this vertex, so a high
  // camera over a valley does not over-tessellate the ground below it.
  vec2 local_xz = frame_info.region_info.xy + sample_pos * spacing;
  float pre_height = FetchHeight(sample_pos);
  vec3 pre_world =
      (frame_info.model_transform * vec4(local_xz.x, pre_height, local_xz.y, 1.0))
          .xyz;
  float dist = distance(frame_info.camera_position.xyz, pre_world);
  // Morph completes slightly before the selection can hand this area to the
  // coarser level, so the edge is fully on the parent grid first.
  float morph_end = frame_info.lod_info.x * exp2(i_patch.w) * 0.95;
  float morph_start = morph_end * frame_info.lod_info.y;
  float morph = clamp((dist - morph_start) / (morph_end - morph_start), 0.0, 1.0);

  // Slide odd vertices toward the parent (even) grid.
  vec2 odd = fract(grid * 0.5) * 2.0;
  vec2 morphed_grid = grid - odd * morph;
  vec2 morphed_sample = i_patch.xy + morphed_grid * lod_step;

  float height = FetchHeight(morphed_sample);
  vec2 morphed_xz = frame_info.region_info.xy + morphed_sample * spacing;
  vec4 world =
      frame_info.model_transform * vec4(morphed_xz.x, height, morphed_xz.y, 1.0);

  v_position = world.xyz;
  gl_Position = frame_info.camera_transform * world;
  v_viewvector = frame_info.camera_position.xyz - world.xyz;
  // Region-relative UV, for the region-resolution control and normal maps.
  v_texture_coords = morphed_sample / (frame_info.region_info.w - 1.0);
  // World-plane coordinates, for layer tiling that crosses region seams.
  v_texture_coords_1 = world.xz;
  // The lighting normal comes from the region's normal map in the fragment
  // stage (LOD-invariant); the geometric normal here is only a fallback.
  v_normal = mat3(frame_info.model_transform) * vec3(0.0, 1.0, 0.0);
  v_color = vec4(1.0);
  // A zero tangent selects the derivative-based tangent frame fallback.
  v_tangent = vec4(0.0);
}
