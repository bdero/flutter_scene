// Joint matrix reads shared by the skinned vertex shaders.
//
// Vulkan reads joints from uniform blocks (FLUTTER_SCENE_JOINT_PALETTE): a
// palette of affine joint matrices plus a remap from a vertex's skin joint to
// its palette slot. Other targets read the joints texture.
//
// TODO(vulkan-vertex-barrier): Impeller's Vulkan backend never makes a texture
// upload visible to the vertex stage (flutter/flutter#193371, fixed by
// flutter/flutter#197569), so a joints texture rewritten every frame is read
// stale. Once the minimum Flutter carries that fix, delete the palette path
// here and the joint partitions in SkinnedGeometry that serve it.

#ifdef IMPELLER_TARGET_VULKAN
#define FLUTTER_SCENE_JOINT_PALETTE 1

// Joints per palette. A stage's uniform blocks may total at most 6,208 bytes
// in impellerc, so a variant with larger blocks of its own lowers this.
#ifndef FLUTTER_SCENE_JOINT_PALETTE_CAPACITY
#define FLUTTER_SCENE_JOINT_PALETTE_CAPACITY 96
#endif

// The palette slot of each of a skin's first 512 joints, one byte each.
uniform JointRemap {
  uvec4 slots[32];
}
joint_remap;

uint JointSlot(float joint) {
  uint j = min(uint(max(joint, 0.0)), 511u);
  uint word = joint_remap.slots[j >> 4u][(j >> 2u) & 3u];
  uint slot = (word >> ((j & 3u) * 8u)) & 255u;
  return min(slot, uint(FLUTTER_SCENE_JOINT_PALETTE_CAPACITY - 1));
}

// Each joint's first row index in a palette of three affine rows per joint.
uvec4 JointRowIndices(vec4 joints) {
  return uvec4(JointSlot(joints.x), JointSlot(joints.y), JointSlot(joints.z),
               JointSlot(joints.w)) * 3u;
}

mat4 JointRowsToMatrix(vec4 r0, vec4 r1, vec4 r2) {
  return mat4(r0.x, r1.x, r2.x, 0.0,  //
              r0.y, r1.y, r2.y, 0.0,  //
              r0.z, r1.z, r2.z, 0.0,  //
              r0.w, r1.w, r2.w, 1.0);
}

#define FLUTTER_SCENE_BLEND_JOINT_ROW(palette, first, w, r) \
  (palette.rows[first.x + r] * w.x + palette.rows[first.y + r] * w.y + \
   palette.rows[first.z + r] * w.z + palette.rows[first.w + r] * w.w)

// The skin matrix blended from [palette] (a block with `vec4 rows[]`) for
// the row indices [first] and normalized weights [w].
#define FLUTTER_SCENE_PALETTE_SKIN_MATRIX(palette, first, w)          \
  JointRowsToMatrix(FLUTTER_SCENE_BLEND_JOINT_ROW(palette, first, w, 0u), \
                    FLUTTER_SCENE_BLEND_JOINT_ROW(palette, first, w, 1u), \
                    FLUTTER_SCENE_BLEND_JOINT_ROW(palette, first, w, 2u))

#else

const int kMatrixTexelStride = 4;

// One joint matrix from a square joints texture of [texture_size] texels,
// four texels per matrix along a row.
mat4 JointFromTexture(sampler2D joints_texture, float texture_size,
                      float joint_index) {
  float texel_size_uv = 1.0 / texture_size;
  float matrix_start = joint_index * float(kMatrixTexelStride);
  float x = mod(matrix_start, texture_size);
  float y = floor(matrix_start / texture_size);
  // Sample texel centers.
  y = (y + 0.5) * texel_size_uv;
  return mat4(texture(joints_texture, vec2((x + 0.5) * texel_size_uv, y)),
              texture(joints_texture, vec2((x + 1.5) * texel_size_uv, y)),
              texture(joints_texture, vec2((x + 2.5) * texel_size_uv, y)),
              texture(joints_texture, vec2((x + 3.5) * texel_size_uv, y)));
}

#endif

// Skin weights normalized to sum to one, or the first joint alone when they
// sum to zero. Exports often sum to slightly under 1, and since a joint matrix
// carries the model's world position the deficit scales that position too (a
// 0.98 vertex lands 60 m short at 3 km).
vec4 NormalizedSkinWeights(vec4 weights) {
  float weight_sum = weights.x + weights.y + weights.z + weights.w;
  return weight_sum > 0.0 ? weights / weight_sum : vec4(1.0, 0.0, 0.0, 0.0);
}
