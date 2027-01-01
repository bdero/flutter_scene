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
  // xyz: the point a world space mapping measures from, a whole number of
  // repeats from the world's origin and near the camera, so the coordinates
  // stay small far from the origin.
  highp vec4 origin;
  // x: repeats per unit. y: blend sharpness. z: above 0.5 to map in the
  // mesh's own space, from the rest pose its vertex stage passes.
  highp vec4 params;
}
triplanar_info;

// Where a fragment sits in the mapping's space, and how its three planes
// blend.
struct TriplanarMapping {
  // Scaled by the repeats per unit.
  highp vec3 position;
  // The surface's normal there.
  vec3 normal;
  // The side of each axis the surface faces, 1 or -1.
  vec3 side;
  // Each plane's share, summing to 1. x is the plane across the x axis.
  vec3 weights;
  // How the unscaled position and the world position change across the
  // screen, which carry a direction on the surface from one space to the
  // other.
  highp vec3 mapped_dx;
  highp vec3 mapped_dy;
  highp vec3 world_dx;
  highp vec3 world_dy;
};

TriplanarMapping BeginTriplanarMapping() {
  bool object_space = triplanar_info.params.z > 0.5;
  // The rest pose, in the varyings its vertex variants write it to (see
  // FLUTTER_SCENE_REST_POSE_VARYINGS). A back face turns the normal, as
  // GetWorldNormal does.
  highp vec3 rest_position = vec3(v_texture_coords, v_texture_coords_1.x);
  vec3 rest_normal = v_tangent.xyz * (gl_FrontFacing ? 1.0 : -1.0);
  highp vec3 mapped = object_space
      ? rest_position
      : v_position - triplanar_info.origin.xyz;
  TriplanarMapping mapping;
  mapping.normal = normalize(object_space ? rest_normal : GetWorldNormal());
  mapping.position = mapped * triplanar_info.params.x;
  mapping.side = vec3(mapping.normal.x >= 0.0 ? 1.0 : -1.0,
                      mapping.normal.y >= 0.0 ? 1.0 : -1.0,
                      mapping.normal.z >= 0.0 ? 1.0 : -1.0);
  mapping.weights =
      TriplanarWeights(mapping.normal, triplanar_info.params.y);
  mapping.mapped_dx = dFdx(mapped);
  mapping.mapped_dy = dFdy(mapped);
  mapping.world_dx = dFdx(v_position);
  mapping.world_dy = dFdy(v_position);
  return mapping;
}

// A direction on the surface, from the mapping's space to world space. The
// screen derivatives of the two positions span the surface in each space, so
// the direction's parts along one pair are its parts along the other. This
// holds for a mesh that is moved, instanced, skinned or morphed, with no
// matrix to bind. The length comes back unchanged under a uniform scale.
vec3 TriplanarDirectionToWorld(TriplanarMapping mapping, vec3 direction) {
  highp vec3 a = mapping.mapped_dx;
  highp vec3 b = mapping.mapped_dy;
  highp float aa = dot(a, a);
  highp float ab = dot(a, b);
  highp float bb = dot(b, b);
  highp float mapped_area = aa * bb - ab * ab;
  highp vec3 world_cross = cross(mapping.world_dx, mapping.world_dy);
  highp float world_area = dot(world_cross, world_cross);
  highp float along_a = dot(direction, a);
  highp float along_b = dot(direction, b);
  highp vec3 world =
      (mapping.world_dx * (bb * along_a - ab * along_b) +
       mapping.world_dy * (aa * along_b - ab * along_a)) /
      max(mapped_area, 1e-30);
  // The areas are squared, so their ratio is the fourth power of the scale.
  highp float scale = sqrt(sqrt(world_area / max(mapped_area, 1e-30)));
  // An edge-on or zero-area fragment has no surface to carry it along.
  return mapped_area > 1e-30 && world_area > 1e-30
      ? vec3(world / max(scale, 1e-15))
      : vec3(0.0);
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
  gradient -= mapping.normal * dot(gradient, mapping.normal);
  if (triplanar_info.params.z > 0.5) {
    gradient = TriplanarDirectionToWorld(mapping, gradient);
  }
  return ResolveSurfaceGradient(normal, gradient, strength);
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
