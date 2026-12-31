#ifndef FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_
#define FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_

// How the built-in materials read a texture slot and turn base color alpha
// into coverage. Their lit shaders and their depth passes share these, so a
// mapping that changes where a slot is read is written once, here.
//
// They are macros so an entry with no mapping feature compiles to the plain
// call. The parallax arms read the caller's `parallax_offset` and
// `parallax_hit`, and need parallax.glsl and normals.glsl.

// Defined by a depth pass, which reads its slots where the mesh UVs put them.
// TODO(parallax-mask-displacement): a silhouette material's alpha mask and
// its prepass roughness are read at the undisplaced UV, while its lit shader
// reads them at the march's hit. Run the march's offset through these too.
#if defined(FLUTTER_SCENE_PARALLAX_OCCLUSION) && \
    !defined(FLUTTER_SCENE_SLOTS_UNDISPLACED)
#define FLUTTER_SCENE_PARALLAX_SLOTS
#endif

// A slot's texel at `uv`. `transformed` says whether the slot's record moves
// its UVs, and `transform` and `rotation` are that record, the rotation's
// cosine and sine in xy.
#ifdef FLUTTER_SCENE_PARALLAX_SLOTS
#define SLOT_TEXTURE(tex, uv, transformed, transform, rotation)          \
  ParallaxSlotTexture(tex, uv, transformed, parallax_offset, transform, \
                      rotation)
#else
#define SLOT_TEXTURE(tex, uv, transformed, transform, rotation) texture(tex, uv)
#endif

// SLOT_TEXTURE for a record that stores its rotation as an angle.
#define SLOT_TEXTURE_ANGLE(tex, uv, transform, angle) \
  SLOT_TEXTURE(tex, uv, true, transform,              \
               vec4(cos(angle), sin(angle), 0.0, 0.0))

// A slot's texel at `uv` with the gradients `ddx` and `ddy`, for a read under
// a condition, where an implicit level of detail is not allowed everywhere.
#define SLOT_TEXTURE_GRAD(tex, uv, ddx, ddy) textureGrad(tex, uv, ddx, ddy)

// `normal` bent by a slot's tangent-space normal map at `uv`.
#ifdef FLUTTER_SCENE_PARALLAX_SLOTS
#define SLOT_NORMAL(tex, normal, uv, scale)             \
  ParallaxPerturbNormal(tex, normal, v_viewvector, uv, \
                        parallax_hit.offset, vec2(scale))
#else
#define SLOT_NORMAL(tex, normal, uv, scale) \
  PerturbNormal(tex, normal, v_viewvector, uv, scale)
#endif

// The coverage a surface's base color leaves, from its texel's alpha, the
// vertex color's and the base color factor's. The alpha mask and alpha hash
// of every pass test this.
#define SURFACE_COVERAGE(texel_alpha, vertex_alpha, factor_alpha) \
  ((texel_alpha) * (vertex_alpha) * (factor_alpha))

#endif  // FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_
