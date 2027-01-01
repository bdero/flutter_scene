#ifndef FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_
#define FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_

// How the built-in materials read a texture slot and turn base color alpha
// into coverage. Their lit shaders and their depth passes share these, so a
// mapping that changes where a slot is read is written once, here.
//
// They are macros so an entry with no mapping feature compiles to the plain
// call. A function that reads a slot starts with SLOT_MAPPING_BEGIN, ahead of
// any discard. The parallax arms also read the caller's `parallax_offset` and
// `parallax_hit`, and need parallax.glsl and normals.glsl.
//
// A shader picks its mapping by what it defines ahead of this file.
//  * FLUTTER_SCENE_SLOTS_FROM_MESH_UVS, no mapping under any define.
//  * FLUTTER_SCENE_SLOTS_UNDISPLACED, no parallax displacement. A depth pass
//    defines it.
// TODO(parallax-mask-displacement): a silhouette material's alpha mask and
// its prepass roughness are read at the undisplaced UV, while its lit shader
// reads them at the march's hit. Run the march's offset through these too.
#ifndef FLUTTER_SCENE_SLOTS_FROM_MESH_UVS
#if defined(FLUTTER_SCENE_TRIPLANAR)
#define FLUTTER_SCENE_TRIPLANAR_SLOTS
#elif defined(FLUTTER_SCENE_PARALLAX_OCCLUSION) && \
    !defined(FLUTTER_SCENE_SLOTS_UNDISPLACED)
#define FLUTTER_SCENE_PARALLAX_SLOTS
#endif
#endif

#ifdef FLUTTER_SCENE_TRIPLANAR_SLOTS
#include <triplanar.glsl>

// The triplanar mapping, bound by the engine for the triplanar entries only.
uniform TriplanarInfo {
  // The rows of the matrix that takes a world position into the mapping's
  // space. World space mapping moves it to an origin near the camera, a whole
  // number of repeats away, so the coordinates stay small far from the
  // world's origin.
  highp vec4 position_row_0;
  highp vec4 position_row_1;
  highp vec4 position_row_2;
  // The rows of the matrix that takes a world normal there, in xyz.
  highp vec4 normal_row_0;
  highp vec4 normal_row_1;
  highp vec4 normal_row_2;
  // x: repeats per unit of the mapping's space. y: blend sharpness.
  highp vec4 params;
}
triplanar_info;

// Where a fragment sits in the mapping's space, and how its three planes
// blend.
struct TriplanarMapping {
  // Scaled by the repeats per unit.
  highp vec3 position;
  // The side of each axis the surface faces, 1 or -1.
  vec3 side;
  // Each plane's share, summing to 1. x is the plane across the x axis.
  vec3 weights;
};

// A world normal in the mapping's space.
vec3 TriplanarNormalToMapping(vec3 normal) {
  return normalize(vec3(dot(triplanar_info.normal_row_0.xyz, normal),
                        dot(triplanar_info.normal_row_1.xyz, normal),
                        dot(triplanar_info.normal_row_2.xyz, normal)));
}

TriplanarMapping BeginTriplanarMapping() {
  highp vec4 world = vec4(v_position, 1.0);
  vec3 normal = TriplanarNormalToMapping(GetWorldNormal());
  TriplanarMapping mapping;
  mapping.position = vec3(dot(triplanar_info.position_row_0, world),
                          dot(triplanar_info.position_row_1, world),
                          dot(triplanar_info.position_row_2, world)) *
                     triplanar_info.params.x;
  mapping.side = vec3(normal.x >= 0.0 ? 1.0 : -1.0,
                      normal.y >= 0.0 ? 1.0 : -1.0,
                      normal.z >= 0.0 ? 1.0 : -1.0);
  mapping.weights = TriplanarWeights(normal, triplanar_info.params.y);
  return mapping;
}

// Each plane's texture coordinates. A texture reads upright and unmirrored
// from outside the surface, its top toward +y on the four walls and toward
// -z on a floor or ceiling. v grows down the image, so it runs against +y.
// The directions here are the ones TriplanarSlotNormal lays slopes along.
highp vec2 TriplanarPlaneX(TriplanarMapping mapping) {
  return vec2(-mapping.side.x * mapping.position.z, -mapping.position.y);
}

highp vec2 TriplanarPlaneY(TriplanarMapping mapping) {
  return vec2(mapping.side.y * mapping.position.x, mapping.position.z);
}

highp vec2 TriplanarPlaneZ(TriplanarMapping mapping) {
  return vec2(mapping.side.z * mapping.position.x, -mapping.position.y);
}

vec4 TriplanarSlotTexture(sampler2D tex, TriplanarMapping mapping) {
  return texture(tex, TriplanarPlaneX(mapping)) * mapping.weights.x +
         texture(tex, TriplanarPlaneY(mapping)) * mapping.weights.y +
         texture(tex, TriplanarPlaneZ(mapping)) * mapping.weights.z;
}

// The slope a tangent-space normal texel stands for, along +u and +v. Its
// green axis points up the image, against v.
vec2 TriplanarSlope(sampler2D tex, highp vec2 uv) {
  vec3 map = texture(tex, uv).xyz * 255. / 127. - 128. / 127.;
  return vec2(-map.x, map.y) / max(map.z, 1e-4);
}

// `normal` (world space) bent by a normal map projected from the three
// planes, in world space. The planes' slopes add up as one surface gradient
// in the mapping's space, so no plane needs a tangent frame.
vec3 TriplanarSlotNormal(sampler2D tex, TriplanarMapping mapping, vec3 normal,
                         float strength) {
  vec2 slope_x = TriplanarSlope(tex, TriplanarPlaneX(mapping));
  vec2 slope_y = TriplanarSlope(tex, TriplanarPlaneY(mapping));
  vec2 slope_z = TriplanarSlope(tex, TriplanarPlaneZ(mapping));
  // Each plane's slope along its +u and +v, as directions in the mapping's
  // space (see the planes above).
  vec3 gradient =
      vec3(0.0, -slope_x.y, -mapping.side.x * slope_x.x) * mapping.weights.x +
      vec3(mapping.side.y * slope_y.x, 0.0, slope_y.y) * mapping.weights.y +
      vec3(mapping.side.z * slope_z.x, -slope_z.y, 0.0) * mapping.weights.z;
  vec3 mapped = TriplanarNormalToMapping(normal);
  gradient -= mapped * dot(gradient, mapped);
  mapped = ResolveSurfaceGradient(mapped, gradient, strength);
  // A normal leaves the mapping's space by the transpose of the matrix that
  // takes a position in.
  return normalize(triplanar_info.position_row_0.xyz * mapped.x +
                   triplanar_info.position_row_1.xyz * mapped.y +
                   triplanar_info.position_row_2.xyz * mapped.z);
}

vec3 TriplanarSlotNormal(sampler2D tex, TriplanarMapping mapping, vec3 normal,
                         vec2 strength) {
  return TriplanarSlotNormal(tex, mapping, normal, strength.x);
}
#endif  // FLUTTER_SCENE_TRIPLANAR_SLOTS

// What a function that reads slots starts with.
#ifdef FLUTTER_SCENE_TRIPLANAR_SLOTS
#define SLOT_MAPPING_BEGIN \
  TriplanarMapping triplanar_mapping = BeginTriplanarMapping();
#else
#define SLOT_MAPPING_BEGIN
#endif

// A slot's texel at `uv`. `transformed` says whether the slot's record moves
// its UVs, and `transform` and `rotation` are that record, the rotation's
// cosine and sine in xy.
// TODO(triplanar-slot-transform): a triplanar slot ignores its record. Apply
// the record's scale and offset to each plane's coordinates.
#if defined(FLUTTER_SCENE_TRIPLANAR_SLOTS)
#define SLOT_TEXTURE(tex, uv, transformed, transform, rotation) \
  TriplanarSlotTexture(tex, triplanar_mapping)
#elif defined(FLUTTER_SCENE_PARALLAX_SLOTS)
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
// No mapping applies to it. Its one user is the unmasked depth and normal
// prepass, which a mapped material never draws with.
#define SLOT_TEXTURE_GRAD(tex, uv, ddx, ddy) textureGrad(tex, uv, ddx, ddy)

// `normal` bent by a slot's tangent-space normal map at `uv`.
#if defined(FLUTTER_SCENE_TRIPLANAR_SLOTS)
#define SLOT_NORMAL(tex, normal, uv, scale) \
  TriplanarSlotNormal(tex, triplanar_mapping, normal, scale)
#elif defined(FLUTTER_SCENE_PARALLAX_SLOTS)
#define SLOT_NORMAL(tex, normal, uv, scale)             \
  ParallaxPerturbNormal(tex, normal, v_viewvector, uv, \
                        parallax_hit.offset, vec2(scale))
#else
#define SLOT_NORMAL(tex, normal, uv, scale) \
  PerturbNormal(tex, normal, v_viewvector, uv, scale)
#endif

// SLOT_NORMAL for a normal map the parallax march does not displace.
#if defined(FLUTTER_SCENE_TRIPLANAR_SLOTS)
#define SLOT_NORMAL_UNDISPLACED(tex, normal, uv, scale) \
  TriplanarSlotNormal(tex, triplanar_mapping, normal, scale)
#else
#define SLOT_NORMAL_UNDISPLACED(tex, normal, uv, scale) \
  PerturbNormal(tex, normal, v_viewvector, uv, scale)
#endif

// The coverage a surface's base color leaves, from its texel's alpha, the
// vertex color's and the base color factor's. The alpha mask and alpha hash
// of every pass test this.
#define SURFACE_COVERAGE(texel_alpha, vertex_alpha, factor_alpha) \
  ((texel_alpha) * (vertex_alpha) * (factor_alpha))

#endif  // FLUTTER_SCENE_MATERIAL_SLOTS_GLSL_
