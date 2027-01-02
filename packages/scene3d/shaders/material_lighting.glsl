// The engine lighting framework. Takes a MaterialInputs filled by a material's
// Surface() function and produces the final fragment color: image-based
// lighting (diffuse SH + prefiltered radiance + split-sum BRDF with
// multiscatter compensation), a single analytic directional light with
// cascaded soft shadows, emissive, and the linear-HDR premultiplied-alpha
// output contract (exposure and tone mapping run later in the resolve pass).
//
// Requires, declared before this file is included: the FragInfo uniform block
// (as `frag_info`), the world-space varyings `v_position` and `v_viewvector`,
// the `prefiltered_radiance`, `brdf_lut`, and `shadow_map` samplers, the
// MaterialInputs struct (material_inputs.glsl), and pbr.glsl + texture.glsl.
//
// FLUTTER_SCENE_LEAN_LIGHTING compiles out the features a scene can leave off
// (irradiance field, rect area lights, environment cross-fade, parallax
// box reflections, screen-space occlusion and its bent-cone specular term,
// point-light shadows, the cross-fade between shadow cascades). Even unused,
// they size the register allocation, and on mobile GPUs the full program
// spills. The engine selects the lean entries only when every compiled-out
// feature is off for the draw (see Lighting.lightingShaderFeatureBits). Every
// sampler and block stays declared, through never-taken reads where the code
// that used it is gone, so both tiers keep one binding interface.

// Each feature the lean tier drops has its own define, so a build can compile
// out just the features a project never uses (the `lighting_features` hook
// user-define, see lighting_features.dart).
#ifdef FLUTTER_SCENE_LEAN_LIGHTING
#ifndef FLUTTER_SCENE_NO_IRRADIANCE_FIELD
#define FLUTTER_SCENE_NO_IRRADIANCE_FIELD
#endif
#ifndef FLUTTER_SCENE_NO_RECT_AREA_LIGHTS
#define FLUTTER_SCENE_NO_RECT_AREA_LIGHTS
#endif
#ifndef FLUTTER_SCENE_NO_ENVIRONMENT_BLEND
#define FLUTTER_SCENE_NO_ENVIRONMENT_BLEND
#endif
#ifndef FLUTTER_SCENE_NO_PARALLAX_REFLECTION
#define FLUTTER_SCENE_NO_PARALLAX_REFLECTION
#endif
#ifndef FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION
#define FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION
#endif
#ifndef FLUTTER_SCENE_NO_POINT_SHADOWS
#define FLUTTER_SCENE_NO_POINT_SHADOWS
#endif
#ifndef FLUTTER_SCENE_NO_CASCADE_BLENDING
#define FLUTTER_SCENE_NO_CASCADE_BLENDING
#endif
#endif

// Distance fog (the FogInfo block + ApplyFog), applied to the final lit color.
#include <fog.glsl>
#include <octahedral.glsl>
#include <ssao_depth_pack.glsl>
// The baked lightmap. Included only where it is used, so a plain lit entry
// compiles to exactly the same code it did before the slot existed.
#ifdef FLUTTER_SCENE_LIGHTMAP
#include <lightmap.glsl>
#endif

// Diffuse-irradiance spherical harmonics, fetched from rows 0 and 1 of the
// irradiance_field texture.
#include <diffuse_sh.glsl>
#if !defined(FLUTTER_SCENE_LIGHTMAP) && !defined(FLUTTER_SCENE_CUSTOM_AMBIENT)
// The world-space irradiance field's atlas addressing and its receiver.
#include <irradiance_field.glsl>
#include <irradiance_receiver.glsl>
#endif

#include <material_shadow_sampling.glsl>

// Optional material lighting hooks. A `.fmat` that defines `Light()`,
// `Ambient()`, or `Composite()` in its fragment source gets the matching
// FLUTTER_SCENE_HOOK_* define, and EvaluateLighting calls the material's
// function through the prototype below (the definition follows later in the
// generated source). Materials without hooks compile exactly as before.
#if defined(FLUTTER_SCENE_HOOK_LIGHT) || defined(FLUTTER_SCENE_HOOK_COMPOSITE)
#define FLUTTER_SCENE_LIGHTING_HOOKS
#endif

#ifdef FLUTTER_SCENE_HOOK_AMBIENT
// The image-based lighting inputs before the split-sum BRDF is applied.
// Ambient() may rescale or add to the incoming light and replace occlusion.
struct AmbientContext {
  highp vec3 irradiance;  // Diffuse irradiance (environment SH, intensity).
  highp vec3 radiance;    // Prefiltered specular radiance along reflection.
  vec3 diffuse_occlusion;
  float specular_occlusion;
  float screen_space_ao;  // Raw screen-space AO visibility (1 when off).
  vec3 normal;
  vec3 reflection;
  float n_dot_v;
  float roughness;
};

void Ambient(MaterialInputs material, inout AmbientContext ambient);
#endif

#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
// One analytic light as seen from the shaded point. `radiance` is what the
// default BRDF receives: `color` times every attenuation term and the shadow.
struct LightContext {
  highp vec3 light_vector;  // Surface to light, unit length.
  highp vec3 radiance;
  highp vec3 color;         // Color times intensity, unattenuated.
  highp vec3 position;      // World position (directional: unused).
  highp vec3 direction;     // Travel direction (directional and spot).
  float distance_attenuation;
  float cone_attenuation;
  float shadow;
  float contact_shadow;     // Screen-space contact shadow visibility (1 when off).
  float type;               // 0 directional, 1 point, 2 spot.
  // The light's row in the punctual light table and its shadow slot (-1 when
  // it casts none), so a hook can sample the shadow atlas itself. The
  // directional light reports row -1.
  float light_row;
  float shadow_slot;
  vec3 normal;              // Shading normal.
  vec3 view;                // Surface to camera, unit length.
  // Pre-integrated physical diffuse and specular lobes for area lights
  // (type 3 rect, 4 sphere, 5 tube); zero for directional, point, and spot.
  highp vec3 area_diffuse;
  highp vec3 area_specular;
};

// A light's contribution split into lobes, so Composite() can weigh them.
struct LightTerms {
  highp vec3 diffuse;
  highp vec3 specular;
};

// Every lobe of the lit result, before alpha premultiplication and fog.
struct LightingResult {
  highp vec3 direct_diffuse;
  highp vec3 direct_specular;
  highp vec3 indirect_diffuse;
  highp vec3 indirect_specular;
  highp vec3 emissive;
  float alpha;
};

#ifdef FLUTTER_SCENE_HOOK_LIGHT
LightTerms Light(MaterialInputs material, LightContext light);
#endif
#ifdef FLUTTER_SCENE_HOOK_COMPOSITE
// Returns linear HDR premultiplied by alpha; engine fog is applied after.
highp vec4 Composite(MaterialInputs material, LightingResult result);
#endif
#endif

// Parallax-corrected reflection for a local environment probe: intersects
// the reflected ray with the probe's box proxy and re-aims the lookup from
// the capture point (the box center) at the hit, so reflections track the
// surfaces the probe captured instead of floating at infinity. Follows
// Lagarde and Zanuttini 2012, "Local Image-based Lighting With
// Parallax-corrected Cubemap" (SIGGRAPH). Returns [r] unchanged when no
// proxy is active.
vec3 ParallaxCorrectReflection(highp vec3 world_pos, vec3 r) {
  vec3 corrected = r;
  if (frag_info.probe_box.w > 0.5) {
    highp vec3 center = frag_info.probe_box.xyz;
    highp vec3 half_ext = frag_info.probe_extents.xyz;
    // Nudge zero components so the slab division stays finite.
    highp vec3 safe_r = r + (step(vec3(0.0), r) * 2.0 - 1.0) * 1e-6;
    highp vec3 inv_r = vec3(1.0) / safe_r;
    highp vec3 t_a = (center + half_ext - world_pos) * inv_r;
    highp vec3 t_b = (center - half_ext - world_pos) * inv_r;
    highp vec3 t_max = max(t_a, t_b);
    highp float t = min(min(t_max.x, t_max.y), t_max.z);
    highp vec3 hit = world_pos + r * max(t, 0.0);
    corrected = normalize(hit - center);
  }
  return corrected;
}

// Tile remaps for the shared brdf_lut atlas: the DFG terms in tile 0, the
// linearly-transformed-cosine matrix fit in tile 1, and its
// magnitude/Fresnel fit in tile 2.
vec2 DfgLutUv(vec2 uv) { return vec2(uv.x / 3.0, uv.y); }

vec2 LtcLutUv(vec2 uv, float tile) {
  // Half-texel bias inside a 64-wide tile so bilinear taps interpolate
  // between fitted samples without crossing tile boundaries.
  vec2 t = uv * (63.0 / 64.0) + 0.5 / 64.0;
  return vec2((t.x + tile) / 3.0, t.y);
}

// Rect area lights via linearly transformed cosines, following "Real-Time
// Polygonal-Light Shading with Linearly Transformed Cosines" (Heitz, Dupuy,
// Hill, Neubelt 2016). The edge integral uses the course-notes polynomial
// fit for theta / sin(theta); the horizon uses the closed-form
// clipped-sphere approximation, which trades exact clipping for a
// branch-free evaluation.
vec3 LtcEdgeVector(vec3 v1, vec3 v2) {
  float x = dot(v1, v2);
  float y = abs(x);
  float a = 0.8543985 + (0.4965155 + 0.0145206 * y) * y;
  float b = 3.4175940 + (4.1616724 + y) * y;
  float v = a / b;
  float theta_sintheta =
      x > 0.0 ? v : 0.5 * inversesqrt(max(1.0 - x * x, 1e-7)) - v;
  return cross(v1, v2) * theta_sintheta;
}

float LtcClippedSphere(vec3 f) {
  float l = length(f);
  return max((l * l + f.z) / (l + 1.0), 0.0);
}

// Orthonormal tangent frame aligned to view vector [v] around surface normal
// [n], mapping world-space directions into the LTC frame (n -> +Z, projected
// view -> +X). Uses a safe fallback axis when v is collinear with n.
mat3 LtcTangentBasis(vec3 n, vec3 v) {
  vec3 tangent = v - n * dot(v, n);
  float len_sq = dot(tangent, tangent);
  vec3 t1;
  if (len_sq > 1e-10) {
    t1 = tangent * inversesqrt(len_sq);
  } else {
    vec3 fallback = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    t1 = normalize(cross(fallback, n));
  }
  vec3 t2 = cross(n, t1);
  return transpose(mat3(t1, t2, n));
}

// Integrates the transformed clamped-cosine over the rect [c0..c3] (counter
// clockwise seen from the lit side) as seen from point [p] with normal [n]
// and view direction [v].
float LtcIntegrate(vec3 n, vec3 v, highp vec3 p, mat3 inv_m, highp vec3 c0,
                   highp vec3 c1, highp vec3 c2, highp vec3 c3) {
  vec3 tangent = v - n * dot(v, n);
  float len_sq = dot(tangent, tangent);
  vec3 t1;
  if (len_sq > 1e-10) {
    t1 = tangent * inversesqrt(len_sq);
  } else {
    vec3 fallback = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    t1 = normalize(cross(fallback, n));
  }
  vec3 t2 = -cross(n, t1);
  mat3 to_cosine = inv_m * transpose(mat3(t1, t2, n));
  vec3 l0 = normalize(to_cosine * (c0 - p));
  vec3 l1 = normalize(to_cosine * (c1 - p));
  vec3 l2 = normalize(to_cosine * (c2 - p));
  vec3 l3 = normalize(to_cosine * (c3 - p));
  vec3 form = LtcEdgeVector(l0, l1) + LtcEdgeVector(l1, l2) +
              LtcEdgeVector(l2, l3) + LtcEdgeVector(l3, l0);
  return LtcClippedSphere(form);
}

// Analytical primitives for cosine-weighted cylindrical line integration
// (Heitz, Dupuy, Hill, Neubelt 2016).
highp float LtcLinePO(highp float d, highp float l) {
  highp float d2 = d * d;
  return l / (d * (d2 + l * l)) + atan(l, d) / d2;
}

highp float LtcLineWT(highp float d, highp float l) {
  highp float l2 = l * l;
  return l2 / (d * (d * d + l2));
}

// Exact horizon-clipped cosine-weighted line integral divided by pi, for a
// unit-radius cylinder segment [a, b] in the surface's tangent frame (+Z = N).
// Single-return so the surrounding punctual loop emits no nested do/break loop.
highp float LtcCosineLine(highp vec3 a, highp vec3 b) {
  highp float result = 0.0;
  if (a.z > 0.0 || b.z > 0.0) {
    highp vec3 p = a;
    highp vec3 q = b;
    if (p.z < 0.0) {
      p = (p * q.z - q * p.z) / max(q.z - p.z, 1e-6);
    }
    if (q.z < 0.0) {
      q = (q * p.z - p * q.z) / max(p.z - q.z, 1e-6);
    }
    highp vec3 delta = q - p;
    highp float seg_len = length(delta);
    if (seg_len > 1e-6) {
      highp vec3 axis = delta / seg_len;
      highp float l1 = dot(p, axis);
      highp float l2 = dot(q, axis);
      highp vec3 closest = p - axis * l1;
      highp float d = length(closest);
      if (d > 1e-4) {
        highp float integral =
            (LtcLinePO(d, l2) - LtcLinePO(d, l1)) * closest.z +
            (LtcLineWT(d, l2) - LtcLineWT(d, l1)) * axis.z;
        result = max(integral / kPi, 0.0);
      }
    }
  }
  return result;
}

// Transformed-cosine cylindrical tube integral for specular shading. Clips the
// segment against the surface hemisphere before applying inv_m so skewed lobes
// cannot pull below-horizon emitters into view. Single-return so the
// surrounding punctual loop emits no nested do/break loop.
float LtcTubeSpecular(highp vec3 a, highp vec3 b, highp float radius,
                      mat3 inv_m, mat3 inv_t) {
  float result = 0.0;
  if (a.z > 0.0 || b.z > 0.0) {
    highp vec3 p = a;
    highp vec3 q = b;
    if (p.z < 0.0) {
      p = (p * q.z - q * p.z) / max(q.z - p.z, 1e-6);
    }
    if (q.z < 0.0) {
      q = (q * p.z - p * q.z) / max(p.z - q.z, 1e-6);
    }
    highp vec3 perp = cross(p, q);
    highp float perp_len = length(perp);
    if (perp_len > 1e-6) {
      highp vec3 width = perp / perp_len;
      highp float correction = 1.0 / max(length(inv_t * width), 1e-4);
      result = clamp(LtcCosineLine(inv_m * p, inv_m * q) * radius * correction,
                     0.0, 1.0);
    }
  }
  return result;
}

// Horizon-clipped spherical cosine integral divided by pi (Lagarde 2014).
// Sign-safe across the full hemisphere, including centers below the horizon
// whose upper cap still illuminates the surface. Single-return so the
// surrounding punctual loop emits no nested do/break loop.
float LtcSphereDiffuse(float cosine, float sin2) {
  float c = clamp(cosine, -1.0, 1.0);
  float result;
  if (c * c > sin2) {
    result = sin2 * max(c, 0.0);
  } else {
    float s = sqrt(max(1.0 - c * c, 1e-8));
    float x = sqrt(max(1.0 / max(sin2, 1e-8) - 1.0, 1e-8));
    float y = clamp(-x * c / s, -1.0, 1.0);
    float h = s * sqrt(max(1.0 - y * y, 0.0));
    result = max((sin2 * (c * acos(y) - x * h) + atan(h / x)) / kPi, 0.0);
  }
  return result;
}

// 12-segment spherical-cap LTC specular integral. Uses the same clipped-sphere
// horizon approximation as LtcIntegrate for finite highlights on polished metal.
float LtcSphereSpecular(vec3 n, vec3 v, vec3 axis, float sin_alpha,
                        mat3 inv_m) {
  vec3 tangent = v - n * dot(v, n);
  float len_sq = dot(tangent, tangent);
  vec3 t1;
  if (len_sq > 1e-10) {
    t1 = tangent * inversesqrt(len_sq);
  } else {
    vec3 fallback = abs(n.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
    t1 = normalize(cross(fallback, n));
  }
  mat3 to_cosine = inv_m * transpose(mat3(t1, -cross(n, t1), n));
  vec3 up_axis =
      abs(axis.y) < 0.99 ? vec3(0.0, 1.0, 0.0) : vec3(1.0, 0.0, 0.0);
  vec3 cap_u = normalize(cross(up_axis, axis)) * sin_alpha;
  vec3 cap_w = cross(cap_u, axis);
  vec3 cap_center = axis * sqrt(max(1.0 - sin_alpha * sin_alpha, 0.0));
  vec3 first = normalize(to_cosine * (cap_center + cap_u));
  vec3 prev = first;
  vec3 form = vec3(0.0);
  for (int k = 1; k < 12; k++) {
    float angle = float(k) * (kPi / 6.0);
    vec3 curr = normalize(
        to_cosine * (cap_center + cap_u * cos(angle) + cap_w * sin(angle)));
    form += LtcEdgeVector(prev, curr);
    prev = curr;
  }
  form += LtcEdgeVector(prev, first);
  return LtcClippedSphere(form);
}

// Empirical specular occlusion derived from the diffuse occlusion factor,
// the view angle, and roughness (Lagarde and de Rousiers 2014, "Physically
// Based Rendering" course notes). Rough surfaces are returned unchanged;
// smoother surfaces lose indirect specular at normal incidence. Applied
// only to indirect specular.
float ComputeSpecularOcclusion(float n_dot_v, float occlusion,
                               float roughness) {
  return clamp(
      pow(n_dot_v + occlusion, exp2(-16.0 * roughness - 1.0)) - 1.0 +
          occlusion,
      0.0, 1.0);
}

// Occludes indirect specular by intersecting the unoccluded-direction cone
// around the bent normal (aperture from the visibility) with the specular
// lobe's cone around the reflection vector (aperture from roughness). The
// arc overlap uses a linear approximation instead of the exact spherical-cap
// intersection (Jimenez et al. 2016, section 6).
float ComputeBentConeOcclusion(vec3 bent_normal, vec3 reflection,
                               float visibility, float roughness) {
  float vis_angle = acos(sqrt(clamp(1.0 - visibility, 0.0, 1.0)));
  float lobe_angle = max(
      acos(clamp(exp2(-3.32193 * roughness * roughness), 0.0, 1.0)), 0.1);
  float between = acos(clamp(dot(bent_normal, reflection), -1.0, 1.0));
  float overlap = clamp(
      (between - vis_angle + lobe_angle) / (2.0 * lobe_angle), 0.0, 1.0);
  return 1.0 - smoothstep(0.0, 1.0, overlap);
}

// Approximates the light that keeps bouncing inside an occluded cavity,
// tinted by the surface albedo, so occlusion converges toward the surface
// color instead of black (cubic fit from Jimenez et al. 2016, "Practical
// Realtime Strategies for Accurate Indirect Occlusion"). Applied only to
// indirect diffuse.
vec3 MultiBounceOcclusion(float visibility, vec3 albedo) {
  vec3 a = 2.0404 * albedo - 0.3324;
  vec3 b = -4.7951 * albedo + 0.6417;
  vec3 c = 2.7552 * albedo + 0.6903;
  return max(vec3(visibility),
             ((visibility * a + b) * visibility + c) * visibility);
}

// Widens a specular lobe to cover unresolved normal variation in one pixel.
float SpecularAARoughness(vec3 normal, float roughness) {
  // Derivatives come before the branch and the function returns once. An
  // early return compiles to a one-iteration loop, and ANGLE writes a
  // derivative inside such a loop as 0.0.
  vec3 d_normal_x = dFdx(normal);
  vec3 d_normal_y = dFdy(normal);
  float filtered = roughness;
  if (frag_info.specular_aa_variance > 0.0) {
    float variance = frag_info.specular_aa_variance *
                     max(dot(d_normal_x, d_normal_x),
                         dot(d_normal_y, d_normal_y));
    float kernel = min(2.0 * variance, frag_info.specular_aa_threshold);
    float square_roughness = clamp(roughness * roughness + kernel,
                                   kMinRoughness * kMinRoughness, 1.0);
    filtered = sqrt(square_roughness);
  }
  return filtered;
}

#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
// One light's independent dielectric clearcoat lobe. The complete underlying
// material is attenuated by the view Fresnel only after every contribution has
// been accumulated.
highp vec3 EvaluateClearcoatLight(vec3 light_vector, highp vec3 radiance,
                            vec3 coat_normal, vec3 camera_normal,
                            float coat_roughness) {
  float n_dot_l = max(dot(coat_normal, light_vector), 0.0);
  if (n_dot_l <= 0.0) return vec3(0.0);

  vec3 h = light_vector + camera_normal;
  float h_len_sq = dot(h, h);
  if (h_len_sq <= 1e-8) return vec3(0.0);
  vec3 half_vector = h * inversesqrt(h_len_sq);
  float n_dot_v = max(dot(coat_normal, camera_normal), 1e-4);
  float distribution =
      DistributionGGX(coat_normal, half_vector, coat_roughness);
  float visibility = VisibilitySmithGGXCorrelated(
      n_dot_v, n_dot_l, coat_roughness);
  vec3 fresnel = FresnelSchlick(
      max(dot(half_vector, camera_normal), 0.0), vec3(0.04));
  return radiance * n_dot_l * distribution * visibility * fresnel;
}
#endif

// One analytic light's Cook-Torrance contribution. `light_vector` points from
// the surface toward the light (unit length); `radiance` is the light color
// premultiplied by intensity and any distance/cone attenuation. Returns the
// linear direct term; the caller multiplies in any shadow visibility. Shared by
// the directional light and every punctual light so the BRDF lives in one place.
// Returns the diffuse lobe (with sheen's partner, transmitted diffuse) and
// writes the specular lobe (with sheen) to `specular_out`.
highp vec3 EvaluateAnalyticLightTerms(MaterialInputs material, vec3 light_vector,
                                      highp vec3 radiance, vec3 normal,
                                      vec3 camera_normal, vec3 albedo,
                                      float metallic, float roughness,
                                      vec3 reflectance, float n_dot_v,
                                      float specular_scale,
                                      vec3 anisotropic_tangent,
                                      vec3 anisotropic_bitangent,
                                      out highp vec3 specular_out) {
  specular_out = vec3(0.0);
  float signed_n_dot_l = dot(normal, light_vector);
  float n_dot_l = max(signed_n_dot_l, 0.0);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  highp vec3 transmitted_diffuse = material.diffuse_transmission_color *
                             (1.0 / kPi) * radiance *
                             max(-signed_n_dot_l, 0.0) *
                             material.diffuse_transmission;
#endif
  if (n_dot_l <= 0.0) {
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
    return transmitted_diffuse;
#else
    return vec3(0.0);
#endif
  }
  float n_dot_v_safe = max(n_dot_v, 1e-4);
  // GetWorldNormal already faces the visible side, so back-side light exits
  // above. Strong normal-map perturbations can still let light_vector approach
  // -camera_normal while n_dot_l remains positive. Avoid normalizing that
  // degenerate half vector and introducing a NaN.
  vec3 h = light_vector + camera_normal;
  float h_len_sq = dot(h, h);
  vec3 specular = vec3(0.0);
  vec3 specular_fresnel = reflectance;
  if (h_len_sq > 1e-8) {
    vec3 half_vector = h * inversesqrt(h_len_sq);
    highp float distribution =
        DistributionGGX(normal, half_vector, roughness);
    highp float visibility =
        VisibilitySmithGGXCorrelated(n_dot_v_safe, n_dot_l, roughness);
#ifdef FLUTTER_SCENE_PHYSICAL_ANISOTROPY
    float anisotropy = clamp(material.anisotropy, 0.0, 1.0);
    if (anisotropy > 1e-4) {
      float alpha_b = max(roughness * roughness, 0.001);
      float alpha_t = mix(alpha_b, 1.0, anisotropy * anisotropy);
      distribution = DistributionGGXAnisotropic(
          normal, half_vector, anisotropic_tangent,
          anisotropic_bitangent, alpha_t, alpha_b);
      visibility = VisibilityGGXAnisotropic(
          n_dot_l, n_dot_v_safe,
          dot(anisotropic_tangent, camera_normal),
          dot(anisotropic_bitangent, camera_normal),
          dot(anisotropic_tangent, light_vector),
          dot(anisotropic_bitangent, light_vector), alpha_t, alpha_b);
    }
#endif
    specular_fresnel =
        FresnelSchlick(max(dot(half_vector, camera_normal), 0.0), reflectance);
    // `visibility` already folds in 1 / (4 * NoL * NoV).
    // The product overflows half precision at sharp peaks, and the Inf
    // turns into NaN against any zero channel of the radiance.
    specular = min(distribution * visibility, kMediumpFloatMax) *
               specular_fresnel * specular_scale;
  }
  vec3 diffuse =
      (vec3(1.0) - specular_fresnel) * (1.0 - metallic) * albedo * (1.0 / kPi);
#ifdef FLUTTER_SCENE_PHYSICAL_MATERIAL
  float specular_transmission =
      clamp(material.transmission, 0.0, 1.0) * (1.0 - metallic);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  float total_transmission = clamp(
      material.diffuse_transmission + specular_transmission, 0.0, 1.0);
#else
  float total_transmission = specular_transmission;
#endif
  diffuse *= 1.0 - total_transmission;
#endif
  highp vec3 result = diffuse * radiance * n_dot_l;
  specular_out = specular * radiance * n_dot_l;
#ifdef FLUTTER_SCENE_PHYSICAL_SHEEN
  if (dot(material.sheen_color, material.sheen_color) > 0.0) {
    float sheen_r = max(material.sheen_roughness, kMinRoughness);
    float sheen_max = max(material.sheen_color.r,
                          max(material.sheen_color.g, material.sheen_color.b));
    float sheen_albedo_v = SheenDirectionalAlbedo(n_dot_v_safe, sheen_r);
    float sheen_albedo_l = SheenDirectionalAlbedo(n_dot_l, sheen_r);
    float sheen_scaling = clamp(
        1.0 - sheen_max * max(sheen_albedo_v, sheen_albedo_l), 0.0, 1.0);
    result *= sheen_scaling;
    specular_out *= sheen_scaling;

    vec3 sheen_half = normalize(light_vector + camera_normal);
    float n_dot_h = max(dot(normal, sheen_half), 0.0);
    float sheen_distribution = DistributionCharlie(sheen_r, n_dot_h);
    float sheen_visibility = VisibilitySheen(n_dot_l, n_dot_v_safe, sheen_r);
    specular_out += material.sheen_color * sheen_distribution *
                    sheen_visibility * radiance * n_dot_l;
  }
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  result += transmitted_diffuse;
#endif
  return result;
}

// EvaluateAnalyticLightTerms with the lobes summed.
highp vec3 EvaluateAnalyticLight(MaterialInputs material, vec3 light_vector,
                                 highp vec3 radiance, vec3 normal,
                                 vec3 camera_normal, vec3 albedo,
                                 float metallic, float roughness,
                                 vec3 reflectance, float n_dot_v,
                                 float specular_scale,
                                 vec3 anisotropic_tangent,
                                 vec3 anisotropic_bitangent) {
  highp vec3 specular;
  highp vec3 diffuse = EvaluateAnalyticLightTerms(
      material, light_vector, radiance, normal, camera_normal, albedo,
      metallic, roughness, reflectance, n_dot_v, specular_scale,
      anisotropic_tangent, anisotropic_bitangent, specular);
  return diffuse + specular;
}

#if !defined(FLUTTER_SCENE_SKIP_SSAO) && \
    !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION)
// Upsamples a reduced-resolution occlusion texture whose ba carry each texel's
// packed depth. Bilinear weights are scaled by how close each texel's depth
// lies to this surface's plane, predicted from [view_depth] and its screen
// derivative [depth_slope]. When no texel lies on the plane, the one closest
// in depth is used.
vec4 SampleOcclusionBilateral(highp vec2 screen_uv, highp float view_depth,
                              highp vec2 depth_slope) {
  ivec2 size = textureSize(ssao_texture, 0);
  highp vec2 position = screen_uv * vec2(size) - 0.5;
  highp vec2 base = floor(position);
  highp vec2 fraction = position - base;
  highp vec2 pixels_per_texel = 1.0 / (vec2(size) * frag_info.ssao_params.zw);
  bool orthographic = frag_info.view_projection.z > 0.5;
  // A plane is linear in reciprocal depth under perspective.
  highp float inverse_depth = 1.0 / max(view_depth, 1e-6);
  highp vec2 inverse_slope = -depth_slope * inverse_depth * inverse_depth;
  // Half a pixel of slope covers the gap between a texel's center and the
  // pixel its depth was taken from.
  highp float tolerance = 0.02 * abs(view_depth) +
                          0.5 * (abs(depth_slope.x) + abs(depth_slope.y)) +
                          1e-4;
  vec4 sum = vec4(0.0);
  float weight_sum = 0.0;
  vec4 closest = vec4(1.0);
  highp float closest_delta = 1e30;
  for (int i = 0; i < 4; i++) {
    ivec2 corner = ivec2(i - (i / 2) * 2, i / 2);
    ivec2 coord = clamp(ivec2(base) + corner, ivec2(0), size - ivec2(1));
    vec4 texel = texelFetch(ssao_texture, coord, 0);
    highp vec2 offset = (vec2(coord) - position) * pixels_per_texel;
    highp float expected =
        orthographic
            ? view_depth + dot(depth_slope, offset)
            : 1.0 / max(inverse_depth + dot(inverse_slope, offset), 1e-12);
    highp float delta = abs(UnpackOcclusionDepth(texel.ba) - expected);
    vec2 bilinear = mix(1.0 - fraction, fraction, vec2(corner));
    float weight = bilinear.x * bilinear.y *
                   clamp(1.0 - delta / tolerance, 0.0, 1.0);
    sum += texel * weight;
    weight_sum += weight;
    if (delta < closest_delta) {
      closest_delta = delta;
      closest = texel;
    }
  }
  return weight_sum > 1e-4 ? sum / weight_sum : closest;
}
#endif

// Lights a surface described by `material` and returns the final fragment
// color (linear HDR, premultiplied by alpha). This is the engine-owned half of
// the material contract; a material's Surface() function fills `material` and
// main() calls this.
highp vec4 EvaluateLighting(MaterialInputs material) {
  vec3 albedo = material.base_color.rgb;
  float alpha = material.base_color.a;
  vec3 normal = material.normal;
  float metallic = material.metallic;
  float roughness = SpecularAARoughness(normal, material.roughness);

#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
  vec3 coat_normal = normalize(material.clearcoat_normal);
  float coat_roughness = SpecularAARoughness(
      coat_normal, material.clearcoat_roughness);
  float coat_n_dot_v = clamp(abs(dot(coat_normal, GetViewDirection())),
                             0.0, 0.99);
  highp vec3 coat_direct = vec3(0.0);
  highp vec3 coat_ibl = vec3(0.0);
#endif

  // Diffuse occlusion: the material's (baked) occlusion modulated by the
  // screen-space ambient occlusion when it is enabled. Occlusion only ever
  // affects indirect lighting, never the analytic direct light below.
  float occlusion = material.occlusion;
  float raw_screen_space_ao = 1.0;
  float sun_contact_shadow = 1.0;
  vec3 diffuse_occlusion = vec3(occlusion);
  vec3 ao_bent_normal = vec3(0.0);
  float ao_bent_valid = 0.0;
  vec4 ssao_sample = vec4(1.0);
#if !defined(FLUTTER_SCENE_SKIP_SSAO) && \
    !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION)
  // Taken before any branch so the derivatives stay in uniform control flow.
  highp float occlusion_view_depth = GetFragmentViewDepth();
  highp vec2 occlusion_depth_slope =
      vec2(dFdx(occlusion_view_depth), dFdy(occlusion_view_depth));
#endif
#if defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION) && \
    !defined(FLUTTER_SCENE_SKIP_SSAO)
  // Keeps ssao_texture declared (the engine binds it); never taken.
  if (frag_info.ssao_params.x > 1e30) {
    occlusion = texture(ssao_texture, vec2(0.0)).r;
  }
#endif
#if !defined(FLUTTER_SCENE_SKIP_SSAO) && !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION)
  if (frag_info.ssao_params.x > 0.5) {
    highp vec2 screen_uv = gl_FragCoord.xy * frag_info.ssao_params.zw;
    // TODO(flutter_scene): the occlusion target is stored top-down like the
    // other render-to-texture targets, which matches gl_FragCoord here. If a
    // backend reports gl_FragCoord with a flipped origin, this sample needs
    // screen_uv.y = 1.0 - screen_uv.y; verify against the depth prepass on
    // each backend.
    // Both terms estimate the same visibility. Multiplying them counts the
    // same blocked hemisphere twice and over-darkens surfaces with baked AO.
    // The uniforms name the layout the pass produced, so a build without
    // advanced AO still reads an advanced layout's visibility correctly.
    if (frag_info.ssao_lighting.z < 0.5 && frag_info.camera_up.w < 0.5) {
      ssao_sample = SampleOcclusionBilateral(screen_uv, occlusion_view_depth,
                                             occlusion_depth_slope);
    } else {
      // TODO(ssao-upsample): the bent normal and indirect light layouts have
      // no free channel for depth, so they upsample bilinearly and blur across
      // silhouettes at half resolution. Once rendering into an array layer is
      // in the Flutter floor, carry depth in a second layer of this sampler
      // and give them the bilateral path.
      ssao_sample = textureLod(ssao_texture, screen_uv, 0.0);
    }
    // With indirect light active the texture carries radiance in rgb and
    // visibility in a; otherwise visibility rides in r.
    raw_screen_space_ao =
        frag_info.camera_up.w > 0.5 ? ssao_sample.a : ssao_sample.r;
    occlusion = min(occlusion, raw_screen_space_ao);
#ifndef FLUTTER_SCENE_NO_ADVANCED_SSAO
    if (frag_info.ssao_lighting.z > 0.5 && frag_info.camera_up.w < 0.5) {
      // The packed view-space bent normal, rotated into world space with the
      // camera basis the depth prepass rendered from.
      vec3 bent_view = OctDecode(ssao_sample.ba);
      ao_bent_normal = normalize(
          frag_info.camera_right.xyz * bent_view.x +
          frag_info.camera_up.xyz * bent_view.y +
          frag_info.camera_forward.xyz * bent_view.z);
      ao_bent_valid = 1.0;
    }
#endif
    // Occluded creases keep albedo-tinted bounce light instead of darkening
    // to gray.
    diffuse_occlusion = mix(
        vec3(occlusion), MultiBounceOcclusion(occlusion, albedo),
        clamp(frag_info.ssao_lighting.y, 0.0, 1.0));
  }
#endif

  // The sun's visibility comes first: its shadow lookup is the largest block
  // in the shader, and here little else is live, so it does not force the
  // later terms out of registers.
  float geometric_n_dot_l = 0.0;
  vec3 light_vector = vec3(0.0);
  // FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT (`directional_light: false`) compiles
  // the directional light out: the material shades as if the scene had none.
#ifndef FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT
  if (frag_info.has_directional_light > 0.5) {
    light_vector = -normalize(frag_info.directional_light_direction.xyz);
    geometric_n_dot_l = dot(GetWorldNormal(), light_vector);
  }
#endif
  // Whether the surface faces the sun is a geometric property, so gate the
  // shadow terms on the geometric normal. Using the perturbed normal lets a
  // normal map's relief push n_dot_l across the terminator on a nearly sun-
  // facing face (worst near a low sun), spuriously darkening the shadow-ambient
  // term on bumpy top faces.
  float facing = clamp(geometric_n_dot_l / 0.15, 0.0, 1.0);

  // Sun-shadow visibility (1 lit .. 0 shadowed). The shadow map is only
  // meaningful for sun-facing surfaces; a back face receives no sun by
  // definition, so it is treated as fully shadowed (facing = 0) without a
  // shadow-map lookup, whose normal-offset bias assumes a sun-facing receiver
  // and would otherwise stripe the back face with acne.
  float shadow = 1.0;
  vec3 shadow_tint = vec3(1.0);
#if !defined(FLUTTER_SCENE_SKIP_SHADOWS) && \
    !defined(FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT)
  if (frag_info.has_directional_light > 0.5 && frag_info.casts_shadow > 0.5 &&
      facing > 0.0) {
    shadow = SampleShadow(v_position, GetWorldNormal());
#ifndef FLUTTER_SCENE_NO_SHADOW_TRANSMISSION
    if (frag_info.cloud_shadow_offset.w > 0.5) {
      shadow_tint = SampleDirectionalShadowTransmission(
          v_position, GetWorldNormal());
    }
#endif
  }
#endif
#ifndef FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT
  if (frag_info.has_directional_light > 0.5 &&
      frag_info.cloud_shadow_params.x > 0.0) {
    shadow *= EvaluateDirectionalCloudShadow(v_position);
  }
#endif
#if !defined(FLUTTER_SCENE_SKIP_SSAO) && \
    !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION) && \
    !defined(FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT)
  // Screen-space contact shadow for the sun, marched by the occlusion pass.
  // Applies whether or not a shadow map is active, grounding small contacts
  // that shadow-map resolution and bias miss.
  if (frag_info.ssao_lighting.w > 0.5 && frag_info.camera_up.w < 0.5) {
    sun_contact_shadow = ssao_sample.g;
    shadow = min(shadow, sun_contact_shadow);
  }
#endif
#ifdef FLUTTER_SCENE_PARALLAX_OCCLUSION
  // Parallax self-shadowing, the relief's own occlusion of the sun.
  shadow = min(shadow, material.parallax_sun_visibility);
#endif
  float sun_visibility = facing * shadow;

  vec3 camera_normal = GetViewDirection();

  vec3 anisotropic_tangent = vec3(1.0, 0.0, 0.0);
  vec3 anisotropic_bitangent = vec3(0.0, 1.0, 0.0);
#ifdef FLUTTER_SCENE_PHYSICAL_ANISOTROPY
  vec3 geometric_normal = GetWorldNormal();
  mat3 tangent_frame = TangentFrame(
      geometric_normal, -v_viewvector, material.anisotropy_uv);
  vec3 tangent_candidate =
      tangent_frame[0] * material.anisotropy_direction.x +
      tangent_frame[1] * material.anisotropy_direction.y;
  float tangent_length_squared = dot(tangent_candidate, tangent_candidate);
  if (tangent_length_squared > 1e-10) {
    anisotropic_tangent =
        tangent_candidate * inversesqrt(tangent_length_squared);
  } else if (abs(geometric_normal.z) < 0.999) {
    anisotropic_tangent =
        normalize(cross(vec3(0.0, 0.0, 1.0), geometric_normal));
  } else {
    anisotropic_tangent = vec3(1.0, 0.0, 0.0);
  }
  anisotropic_bitangent =
      normalize(cross(geometric_normal, anisotropic_tangent));
#endif

#ifdef FLUTTER_SCENE_PHYSICAL_MATERIAL
  float ior_f0 = pow((max(material.ior, 1.0) - 1.0) /
                         (max(material.ior, 1.0) + 1.0),
                     2.0);
  vec3 dielectric_reflectance = clamp(
      vec3(ior_f0) * material.specular_color * material.specular_weight,
      vec3(0.0), vec3(1.0));
#else
  // The standard path takes its dielectric F0 from the draw's FragInfo, the
  // same ior * specular_color * specular_weight product the physical path
  // forms above, precomputed on the CPU. A default material packs 0.04, so
  // a scalar ior or specular tweak no longer needs the physical shader.
  vec3 dielectric_reflectance = frag_info.dielectric_f0.xyz;
#endif
  vec3 reflectance = mix(dielectric_reflectance, albedo, metallic);

  // 1 when the surface is facing the camera, 0 when it's perpendicular to the
  // camera.
  float n_dot_v = max(dot(normal, camera_normal), 0.0);

  // The view angle for the image-based specular energy (Fresnel and the split-
  // sum LUT) uses the geometric normal, not the perturbed one. That energy term
  // is a macro-surface quantity, and near grazing the Fresnel is steep, so
  // feeding it the normal-mapped n_dot_v turns sub-pixel normal detail into a
  // blotchy brightness aliasing. The reflection direction below still uses the
  // perturbed normal, so surface relief is preserved where it belongs.
  float n_dot_v_energy = max(dot(GetWorldNormal(), camera_normal), 0.0);
#ifdef FLUTTER_SCENE_PHYSICAL_IRIDESCENCE
  if (material.iridescence > 0.0) {
    reflectance = mix(
        reflectance,
        ThinFilmFresnel(reflectance, material.iridescence_ior,
                        material.iridescence_thickness, n_dot_v_energy),
        material.iridescence);
  }
#endif

  // reflect() needs the incident ray (camera -> surface); camera_normal
  // points surface -> camera, so negate it. Sampling the environment with
  // the un-negated vector would mirror reflections to the opposite side.
  vec3 reflection_normal = reflect(-camera_normal, normal);
#ifdef FLUTTER_SCENE_PHYSICAL_ANISOTROPY
  float anisotropy = clamp(material.anisotropy, 0.0, 1.0);
  vec3 anisotropic_normal =
      cross(cross(anisotropic_bitangent, camera_normal),
            anisotropic_bitangent);
  float anisotropic_normal_length_squared =
      dot(anisotropic_normal, anisotropic_normal);
  if (anisotropic_normal_length_squared > 1e-10) {
    anisotropic_normal *= inversesqrt(anisotropic_normal_length_squared);
  } else {
    anisotropic_normal = normal;
  }
  // Tighten the lookup toward the anisotropy direction for smooth, strongly
  // anisotropic surfaces while rough surfaces return toward the normal.
  // TODO(anisotropic-ibl): prefilter radiance for anisotropic GGX instead of
  // bending an isotropic lookup direction.
  float bend = 1.0 - anisotropy * (1.0 - roughness);
  bend *= bend;
  bend *= bend;
  vec3 bent_normal = normalize(mix(anisotropic_normal, normal, bend));
  reflection_normal = reflect(-camera_normal, bent_normal);
  reflection_normal = normalize(
      mix(reflection_normal, bent_normal, roughness * roughness));
#elif defined(FLUTTER_SCENE_PHYSICAL_MATERIAL)
  // The lookup above for an isotropic surface.
  reflection_normal = normalize(
      mix(reflection_normal, normal, roughness * roughness));
#endif

  highp vec3 direct = vec3(0.0);
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
  // The hooked path accumulates each light's lobes separately for Composite().
  highp vec3 direct_diffuse = vec3(0.0);
  highp vec3 direct_specular = vec3(0.0);
  LightContext light_context;
  light_context.normal = normal;
  light_context.view = camera_normal;
  light_context.position = vec3(0.0);
#endif
  // Additional analytic lights (point, spot, and directional lights past the
  // first). The scene may hold any number of lights; per-object culling (or
  // the froxel lookup below) gives this fragment a contiguous slice of the
  // light-index buffer, and the loop shades only that slice. Every fetch is a
  // computed-UV texture read, so no uniform array is dynamically indexed.
  //
  // punctual_dims.x is the parameters-texture row count; 0 means the scene has
  // no punctual lights this frame, so ignore any stale per-object count (and
  // never divide by the zero texture height in the fetch helpers).
  //
  // Froxel mode (froxel_grid.z > 0): the fragment's light slice comes from
  // its froxel instead of the per-draw uniforms (PunctualLightSlice in
  // material_shadow_sampling.glsl), so no draw carries light state and the
  // loop budget applies per froxel, not per object.
  //
  // The loop runs before the image-based and sun terms so none of their
  // values stay live across it. Otherwise small register files spill them on
  // every fragment, including ones no punctual light reaches.
#ifdef FLUTTER_SCENE_NO_PUNCTUAL_LIGHTS
  // Compiled out, for a scene whose only light is its first directional one.
  // Keeps punctual_lights and punctual_index declared (the engine binds
  // them); never taken.
  if (frag_info.punctual_dims.x > 1e30) {
    highp vec3 kept = FetchPunctualTexel(0, 0).rgb * FetchPunctualIndex(0);
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
    direct_diffuse += kept;
#else
    direct += kept;
#endif
  }
#else
  highp uint node_channel_mask = uint(round(frag_info.model_scale.w));
  bool froxel_mode = frag_info.froxel_grid.z > 0.5;
  int punctual_offset = 0;
  int punctual_count = 0;
  if (!froxel_mode || node_channel_mask != 0u) {
    // Offsets pass 2048, where fp16 skips odd integers.
    highp vec2 punctual_slice = PunctualLightSlice();
    punctual_offset = int(punctual_slice.x + 0.5);
    punctual_count = int(punctual_slice.y + 0.5);
  }
  // A dynamically bounded loop: every shader dialect this compiles to is
  // GLSL ES 3.00 or newer, where runtime loop bounds are legal, so no driver
  // can unroll it and the budget is a CPU-side data choice
  // (kMaxPunctualLights per object, kMaxFroxelLights per froxel).
#if !defined(FLUTTER_SCENE_NO_RECT_AREA_LIGHTS) && !defined(FLUTTER_SCENE_CUSTOM_AMBIENT)
  // Lazily populated once on the first rect or tube area light so scenes with
  // many area emitters pay only two LTC table lookups per fragment.
  bool ltc_ready = false;
  mat3 ltc_basis = mat3(1.0);
  mat3 ltc_inv_m = mat3(1.0);
  mat3 ltc_inv_t = mat3(1.0);
  vec3 ltc_spec_color = vec3(0.0);
#endif
  for (int i = 0; i < punctual_count; i++) {
    // Resolve this slot to a light row (.r) and its 24-bit channel mask (.g).
    // In froxel mode, skip lights outside this draw's channels before reading
    // light parameters.
    highp vec2 punctual_record = FetchPunctualRecord(punctual_offset + i);
    if (froxel_mode &&
        (uint(round(punctual_record.y)) & node_channel_mask) == 0u) {
      continue;
    }
    int light_row = int(punctual_record.x + 0.5);
    highp vec4 l0 = FetchPunctualTexel(light_row, 0); // position.xyz, type
    highp vec4 l1 = FetchPunctualTexel(light_row, 1); // color.rgb, inverse range
    // A point or spot light with a light profile adds a quarter to its type.
    float type = floor(l0.w + 0.5);
    highp vec3 radiance = l1.rgb;
    // A sized point or spot light (radius in texel 3.w) widens the specular
    // lobe by its apparent half-angle, so a glossy surface reflects a bulb
    // rather than a point of unbounded radiance.
    float light_roughness = roughness;
#ifndef FLUTTER_SCENE_NO_RECT_AREA_LIGHTS
    if (type > 3.5 && type < 4.5) {
#ifdef FLUTTER_SCENE_CUSTOM_AMBIENT
      // TODO(custom-ambient-area-lights): the LTC tables ride brdf_lut, which
      // a custom-ambient material does not declare, so sphere area lights are
      // skipped. Give the LTC tables their own binding to light these too.
      continue;
#else
      // Sphere area light: Lagarde (2014) horizon-clipped solid-angle diffuse +
      // 12-segment spherical-cap LTC specular integration.
      highp vec4 s2 = FetchPunctualTexel(light_row, 2);
      highp float sphere_radius = max(s2.x, 1e-4);
      highp vec3 to_center = l0.xyz - v_position;
      highp float dist_sq = dot(to_center, to_center);
      highp float factor = dist_sq * l1.w * l1.w;
      float window = clamp(1.0 - factor * factor, 0.0, 1.0);
      if (window <= 0.0) continue;
      highp float dist = sqrt(max(dist_sq, 1e-8));
      // Skip fragments inside or on the luminous emitter shell itself.
      if (dist <= sphere_radius * 1.001) continue;
      vec3 l_center = to_center / dist;
      float sin_alpha = clamp(sphere_radius / dist, 1e-5, 0.9999);
      if (!ltc_ready) {
        ltc_basis = LtcTangentBasis(normal, camera_normal);
        vec2 ltc_uv = clamp(vec2(roughness, sqrt(1.0 - n_dot_v)), 0.0, 1.0);
        vec4 t1 = textureLod(brdf_lut, LtcLutUv(ltc_uv, 1.0), 0.0);
        vec4 t2_lut = textureLod(brdf_lut, LtcLutUv(ltc_uv, 2.0), 0.0);
        float det = max(t1.x * t1.w - t1.y * t1.z, 1e-8);
        ltc_inv_m = mat3(
            vec3(t1.x, 0.0, t1.y), vec3(0.0, 1.0, 0.0), vec3(t1.z, 0.0, t1.w));
        ltc_inv_t = mat3(
            vec3(t1.w, 0.0, -t1.z) / det, vec3(0.0, 1.0, 0.0),
            vec3(-t1.y, 0.0, t1.x) / det);
        ltc_spec_color =
            reflectance * t2_lut.x + (vec3(1.0) - reflectance) * t2_lut.y;
        ltc_ready = true;
      }
      float diff_shape =
          LtcSphereDiffuse(dot(normal, l_center), sin_alpha * sin_alpha);
      float spec_shape = LtcSphereSpecular(
          normal, camera_normal, l_center, sin_alpha, ltc_inv_m);
      highp vec3 sphere_rad = radiance * (window * window);
      highp vec3 sphere_diff =
          sphere_rad * albedo * (1.0 - metallic) * diff_shape;
      highp vec3 sphere_spec =
          sphere_rad * ltc_spec_color * spec_shape * material.specular;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
#ifdef FLUTTER_SCENE_HOOK_LIGHT
      light_context.color = radiance;
      light_context.radiance = sphere_rad;
      light_context.position = l0.xyz;
      light_context.direction = vec3(0.0);
      light_context.light_vector = l_center;
      light_context.distance_attenuation = window * window;
      light_context.cone_attenuation = 1.0;
      light_context.shadow = 1.0;
      light_context.contact_shadow = 1.0;
      light_context.type = type;
      light_context.light_row = float(light_row);
      light_context.shadow_slot = -1.0;
      light_context.area_diffuse = sphere_diff;
      light_context.area_specular = sphere_spec;
      LightTerms sphere_terms = Light(material, light_context);
      direct_diffuse += sphere_terms.diffuse;
      direct_specular += sphere_terms.specular;
#else
      direct_diffuse += sphere_diff;
      direct_specular += sphere_spec;
#endif
#else
      direct += sphere_diff + sphere_spec;
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
      if (material.clearcoat > 0.0) {
        vec2 coat_ltc_uv = clamp(
            vec2(coat_roughness, sqrt(1.0 - coat_n_dot_v)), 0.0, 1.0);
        vec4 ct1 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 1.0), 0.0);
        vec4 ct2 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 2.0), 0.0);
        mat3 coat_inv_m = mat3(
            vec3(ct1.x, 0.0, ct1.y), vec3(0.0, 1.0, 0.0),
            vec3(ct1.z, 0.0, ct1.w));
        float coat_shape = LtcSphereSpecular(
            coat_normal, camera_normal, l_center, sin_alpha, coat_inv_m);
        coat_direct +=
            sphere_rad * coat_shape * (0.04 * ct2.x + 0.96 * ct2.y);
      }
#endif
#endif
    } else if (type >= 4.5) {
#ifdef FLUTTER_SCENE_CUSTOM_AMBIENT
      // TODO(custom-ambient-area-lights): the LTC tables ride brdf_lut, which
      // a custom-ambient material does not declare, so tube area lights are
      // skipped. Give the LTC tables their own binding to light these too.
      continue;
#else
      // Tube area light: Heitz et al. (2016) LTC cylindrical line integration.
      // Texel 2 carries axis.xyz and half_length; texel 3 carries radius.
      highp vec4 t2 = FetchPunctualTexel(light_row, 2);
      highp vec4 t3 = FetchPunctualTexel(light_row, 3);
      highp vec3 axis = t2.xyz;
      highp float half_len = max(t2.w, 1e-4);
      highp float tube_radius = max(t3.x, 1e-4);
      highp vec3 to_mid = l0.xyz - v_position;
      highp float mid_dist_sq = dot(to_mid, to_mid);
      highp float factor = mid_dist_sq * l1.w * l1.w;
      float window = clamp(1.0 - factor * factor, 0.0, 1.0);
      if (window <= 0.0) continue;
      if (!ltc_ready) {
        ltc_basis = LtcTangentBasis(normal, camera_normal);
        vec2 ltc_uv = clamp(vec2(roughness, sqrt(1.0 - n_dot_v)), 0.0, 1.0);
        vec4 t1 = textureLod(brdf_lut, LtcLutUv(ltc_uv, 1.0), 0.0);
        vec4 t2_lut = textureLod(brdf_lut, LtcLutUv(ltc_uv, 2.0), 0.0);
        float det = max(t1.x * t1.w - t1.y * t1.z, 1e-8);
        ltc_inv_m = mat3(
            vec3(t1.x, 0.0, t1.y), vec3(0.0, 1.0, 0.0), vec3(t1.z, 0.0, t1.w));
        ltc_inv_t = mat3(
            vec3(t1.w, 0.0, -t1.z) / det, vec3(0.0, 1.0, 0.0),
            vec3(-t1.y, 0.0, t1.x) / det);
        ltc_spec_color =
            reflectance * t2_lut.x + (vec3(1.0) - reflectance) * t2_lut.y;
        ltc_ready = true;
      }
      highp vec3 a_local = ltc_basis * (to_mid - axis * half_len);
      highp vec3 b_local = ltc_basis * (to_mid + axis * half_len);
      float diff_shape =
          clamp(LtcCosineLine(a_local, b_local) * tube_radius, 0.0, 1.0);
      float spec_shape = LtcTubeSpecular(
          a_local, b_local, tube_radius, ltc_inv_m, ltc_inv_t);
      highp vec3 tube_rad = radiance * (window * window);
      highp vec3 tube_diff = tube_rad * albedo * (1.0 - metallic) * diff_shape;
      highp vec3 tube_spec =
          tube_rad * ltc_spec_color * spec_shape * material.specular;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
#ifdef FLUTTER_SCENE_HOOK_LIGHT
      light_context.color = radiance;
      light_context.radiance = tube_rad;
      light_context.position = l0.xyz;
      light_context.direction = axis;
      light_context.light_vector = to_mid * inversesqrt(max(mid_dist_sq, 1e-8));
      light_context.distance_attenuation = window * window;
      light_context.cone_attenuation = 1.0;
      light_context.shadow = 1.0;
      light_context.contact_shadow = 1.0;
      light_context.type = type;
      light_context.light_row = float(light_row);
      light_context.shadow_slot = -1.0;
      light_context.area_diffuse = tube_diff;
      light_context.area_specular = tube_spec;
      LightTerms tube_terms = Light(material, light_context);
      direct_diffuse += tube_terms.diffuse;
      direct_specular += tube_terms.specular;
#else
      direct_diffuse += tube_diff;
      direct_specular += tube_spec;
#endif
#else
      direct += tube_diff + tube_spec;
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
      if (material.clearcoat > 0.0) {
        mat3 coat_basis = LtcTangentBasis(coat_normal, camera_normal);
        vec2 coat_ltc_uv = clamp(
            vec2(coat_roughness, sqrt(1.0 - coat_n_dot_v)), 0.0, 1.0);
        vec4 ct1 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 1.0), 0.0);
        vec4 ct2 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 2.0), 0.0);
        float cdet = max(ct1.x * ct1.w - ct1.y * ct1.z, 1e-8);
        mat3 coat_inv_m = mat3(
            vec3(ct1.x, 0.0, ct1.y), vec3(0.0, 1.0, 0.0),
            vec3(ct1.z, 0.0, ct1.w));
        mat3 coat_inv_t = mat3(
            vec3(ct1.w, 0.0, -ct1.z) / cdet, vec3(0.0, 1.0, 0.0),
            vec3(-ct1.y, 0.0, ct1.x) / cdet);
        highp vec3 coat_a = coat_basis * (to_mid - axis * half_len);
        highp vec3 coat_b = coat_basis * (to_mid + axis * half_len);
        float coat_shape = LtcTubeSpecular(
            coat_a, coat_b, tube_radius, coat_inv_m, coat_inv_t);
        coat_direct += tube_rad * coat_shape * (0.04 * ct2.x + 0.96 * ct2.y);
      }
#endif
#endif
    } else if (type > 2.5) {
#ifdef FLUTTER_SCENE_CUSTOM_AMBIENT
      // TODO(custom-ambient-area-lights): the LTC tables ride brdf_lut, which
      // a custom-ambient material does not declare, so rect area lights are
      // skipped. Give the LTC tables their own binding to light these too.
      continue;
#else
      // Rect area light. Texel 2 carries the world right axis and width,
      // texel 3 the up axis and height; the light emits along
      // -cross(right, up) (local -Z). The LTC form factor bakes in the cosine
      // lobe and inverse-square falloff, so only the range window applies here.
      highp vec4 a2 = FetchPunctualTexel(light_row, 2);
      highp vec4 a3 = FetchPunctualTexel(light_row, 3);
      highp vec3 half_w = -a2.xyz * (a2.w * 0.5);
      highp vec3 half_h = a3.xyz * (a3.w * 0.5);
      highp vec3 c0 = l0.xyz - half_w - half_h;
      highp vec3 c1 = l0.xyz + half_w - half_h;
      highp vec3 c2 = l0.xyz + half_w + half_h;
      highp vec3 c3 = l0.xyz - half_w + half_h;
      highp vec3 to_center = l0.xyz - v_position;
      highp float dist_sq = dot(to_center, to_center);
      highp float factor = dist_sq * l1.w * l1.w;
      float window = clamp(1.0 - factor * factor, 0.0, 1.0);
      float facing =
          step(0.0, dot(cross(c1 - c0, c3 - c0), v_position - c0));
      if (!ltc_ready) {
        ltc_basis = LtcTangentBasis(normal, camera_normal);
        vec2 ltc_uv = clamp(vec2(roughness, sqrt(1.0 - n_dot_v)), 0.0, 1.0);
        vec4 t1 = textureLod(brdf_lut, LtcLutUv(ltc_uv, 1.0), 0.0);
        vec4 t2_lut = textureLod(brdf_lut, LtcLutUv(ltc_uv, 2.0), 0.0);
        float det = max(t1.x * t1.w - t1.y * t1.z, 1e-8);
        ltc_inv_m = mat3(
            vec3(t1.x, 0.0, t1.y), vec3(0.0, 1.0, 0.0), vec3(t1.z, 0.0, t1.w));
        ltc_inv_t = mat3(
            vec3(t1.w, 0.0, -t1.z) / det, vec3(0.0, 1.0, 0.0),
            vec3(-t1.y, 0.0, t1.x) / det);
        ltc_spec_color =
            reflectance * t2_lut.x + (vec3(1.0) - reflectance) * t2_lut.y;
        ltc_ready = true;
      }
      float spec_shape = LtcIntegrate(
          normal, camera_normal, v_position, ltc_inv_m, c0, c1, c2, c3);
      float diff_shape = LtcIntegrate(
          normal, camera_normal, v_position, mat3(1.0), c0, c1, c2, c3);
      highp vec3 rect_rad = radiance * (window * window) * facing;
      highp vec3 rect_diff = rect_rad * albedo * (1.0 - metallic) * diff_shape;
      highp vec3 rect_spec =
          rect_rad * ltc_spec_color * spec_shape * material.specular;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
#ifdef FLUTTER_SCENE_HOOK_LIGHT
      light_context.color = radiance;
      light_context.radiance = rect_rad;
      light_context.position = l0.xyz;
      light_context.direction = normalize(-cross(a2.xyz, a3.xyz));
      light_context.light_vector =
          to_center * inversesqrt(max(dist_sq, 1e-8));
      light_context.distance_attenuation = window * window;
      light_context.cone_attenuation = facing;
      light_context.shadow = 1.0;
      light_context.contact_shadow = 1.0;
      light_context.type = type;
      light_context.light_row = float(light_row);
      light_context.shadow_slot = -1.0;
      light_context.area_diffuse = rect_diff;
      light_context.area_specular = rect_spec;
      LightTerms rect_terms = Light(material, light_context);
      direct_diffuse += rect_terms.diffuse;
      direct_specular += rect_terms.specular;
#else
      direct_diffuse += rect_diff;
      direct_specular += rect_spec;
#endif
#else
      direct += rect_diff + rect_spec;
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
      // The clearcoat's own LTC lobe over the same rect, with the coat's
      // normal and roughness and the dielectric F0 of 0.04. The base layer's
      // coat attenuation is applied once at the final composite.
      if (material.clearcoat > 0.0) {
        vec2 coat_ltc_uv = clamp(
            vec2(coat_roughness, sqrt(1.0 - coat_n_dot_v)), 0.0, 1.0);
        vec4 ct1 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 1.0), 0.0);
        vec4 ct2 = textureLod(brdf_lut, LtcLutUv(coat_ltc_uv, 2.0), 0.0);
        mat3 coat_inv_m = mat3(
            vec3(ct1.x, 0.0, ct1.y), vec3(0.0, 1.0, 0.0),
            vec3(ct1.z, 0.0, ct1.w));
        float coat_shape = LtcIntegrate(
            coat_normal, camera_normal, v_position, coat_inv_m,
            c0, c1, c2, c3);
        coat_direct += rect_rad * coat_shape * (0.04 * ct2.x + 0.96 * ct2.y);
      }
#endif
#endif
    } else
#endif  // FLUTTER_SCENE_NO_RECT_AREA_LIGHTS
    {
    vec3 punctual_light_vector;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
    light_context.color = radiance;
    light_context.position = l0.xyz;
    light_context.type = type;
    light_context.light_row = float(light_row);
    light_context.shadow_slot = -1.0;
    light_context.distance_attenuation = 1.0;
    light_context.cone_attenuation = 1.0;
    light_context.shadow = 1.0;
    light_context.contact_shadow = 1.0;
    light_context.direction = vec3(0.0);
    light_context.area_diffuse = vec3(0.0);
    light_context.area_specular = vec3(0.0);
#endif
    if (type < 0.5) {
      // Directional: the travel direction is in texel 2; no attenuation.
      punctual_light_vector = -normalize(FetchPunctualTexel(light_row, 2).xyz);
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
      light_context.direction = -punctual_light_vector;
#endif
    } else {
      highp vec3 to_light = l0.xyz - v_position;
      highp float dist_sq = dot(to_light, to_light);
      punctual_light_vector = to_light * inversesqrt(max(dist_sq, 1e-8));
      // Windowed distance falloff: with an inverse range of 0 (infinite
      // range) the window is 1. The falloff exponent (texel 3.z) is 2 for
      // the physical inverse square; lower exponents reach further without
      // brightening the near field (an artistic control), and pow(dist_sq,
      // e/2) = dist^e.
      highp float inv_range = l1.w;
      highp float factor = dist_sq * inv_range * inv_range;
      float window = clamp(1.0 - factor * factor, 0.0, 1.0);
#ifndef FLUTTER_SCENE_LIGHTING_HOOKS
      // The slice is culled per object or froxel, so it can hold lights that
      // stop short of this fragment. They add nothing, so skip their fetches
      // and shading. Hooks still see every light in the slice.
      if (window <= 0.0) {
        continue;
      }
#endif
      // spot offset, shadow slot, falloff exponent
      highp vec4 l3 = FetchPunctualTexel(light_row, 3);
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
      light_context.shadow_slot = l3.y;
#endif
      // The source radius floors the distance, so a surface inside the
      // bulb is not lit beyond its surface.
      highp float source_radius = l3.w;
      highp float distance_attenuation =
          (window * window) /
          max(pow(max(dist_sq, source_radius * source_radius), l3.z * 0.5),
              1e-4);
      if (source_radius > 0.0) {
        float widened = roughness * roughness +
                        source_radius * 0.5 * inversesqrt(max(dist_sq, 1e-8));
        light_roughness = sqrt(min(widened, 1.0));
      }
      radiance *= distance_attenuation;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
      light_context.distance_attenuation = distance_attenuation;
#endif
      // A spot's cone, a squared linear ramp on the cosine between the inner
      // and outer cone from the precomputed scale (texel 2.w) and offset.
      float cone = 1.0;
      highp vec4 l2 = vec4(0.0); // direction.xyz, angular scale
      if (type > 1.5) {
        l2 = FetchPunctualTexel(light_row, 2);
        float cd = dot(normalize(l2.xyz), -punctual_light_vector);
        cone = clamp(cd * l2.w + l3.x, 0.0, 1.0);
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
        light_context.direction = normalize(l2.xyz);
#else
        if (cone <= 0.0) {
          continue;
        }
#endif
      }
      highp float angular = cone * cone;
#ifndef FLUTTER_SCENE_NO_LIGHT_PROFILES
      // A light profile, the relative intensity by direction from the light
      // (texel 11, read only for a light whose type carries the quarter).
      // Inside a spot's outer cone it is the whole falloff, and the spot stays
      // dark outside, where its shadow map and cookie do not reach.
      if (l0.w - type > 0.125 && cone > 0.0) {
        highp vec4 l11 = FetchPunctualTexel(light_row, 11);
        if (type < 1.5) {
          // A point light keeps its profile's axis in the direction texel.
          l2 = FetchPunctualTexel(light_row, 2);
        }
        // Half precision resolves the cosine near the axis only to a few
        // degrees.
        highp vec3 to_receiver = -to_light * inversesqrt(max(dist_sq, 1e-8));
        angular = LightProfileIntensity(int(l11.x + 0.5), l2.xyz, l11.yzw,
                                        to_receiver);
#ifndef FLUTTER_SCENE_LIGHTING_HOOKS
        if (angular <= 0.0) {
          continue;
        }
#endif
      }
#endif
      radiance *= angular;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
      light_context.cone_attenuation = angular;
#endif
      if (type > 1.5) {
        if (cone > 0.0) {
          radiance *= EvaluateSpotCookie(light_row, v_position);
        }
        // Spot shadow, when this spot has a slot in the shared atlas. Gate on
        // the geometric normal (the shadow is a geometric property).
#if !defined(FLUTTER_SCENE_SKIP_SHADOWS) && \
    !defined(FLUTTER_SCENE_NO_SPOT_SHADOWS)
        if (cone > 0.0 && l3.y > -0.5 &&
            frag_info.shadow_atlas_params.x > 0.5) {
          float spot_softness_scale = 1.0;
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
          // Backlit diffuse-transmissive sheets scatter projected shadows
          // across a wider penumbra than opaque surfaces.
          spot_softness_scale += clamp(material.diffuse_transmission, 0.0, 1.0) * 5.0;
#endif
          float spot_shadow = SampleSpotShadowScaled(
              light_row, v_position, GetWorldNormal(), spot_softness_scale);
          radiance *= spot_shadow;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
          light_context.shadow = spot_shadow;
#endif
        }
#endif
      }
#if !defined(FLUTTER_SCENE_SKIP_SHADOWS) && !defined(FLUTTER_SCENE_NO_POINT_SHADOWS)
      else if (type > 0.5 && l3.y > -0.5 &&
               frag_info.shadow_atlas_params.x > 0.5) {
        // Point shadow, when this light's cube faces ride the shared atlas
        // (l3.y is its shadow slot).
        float point_shadow =
            SamplePointShadow(light_row, v_position, GetWorldNormal());
        radiance *= point_shadow;
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
        light_context.shadow = point_shadow;
#endif
      }
#endif
    }
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
    light_context.light_vector = punctual_light_vector;
    light_context.radiance = radiance;
#ifdef FLUTTER_SCENE_HOOK_LIGHT
    LightTerms punctual_terms = Light(material, light_context);
    direct_diffuse += punctual_terms.diffuse;
    direct_specular += punctual_terms.specular;
#else
    highp vec3 punctual_specular;
    direct_diffuse += EvaluateAnalyticLightTerms(
        material, punctual_light_vector, radiance, normal, camera_normal,
        albedo, metallic, light_roughness, reflectance, n_dot_v,
        material.specular, anisotropic_tangent, anisotropic_bitangent,
        punctual_specular);
    direct_specular += punctual_specular;
#endif
#else
    direct += EvaluateAnalyticLight(
        material, punctual_light_vector, radiance, normal, camera_normal,
        albedo, metallic, light_roughness, reflectance, n_dot_v,
        material.specular, anisotropic_tangent, anisotropic_bitangent);
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
    coat_direct += EvaluateClearcoatLight(
        punctual_light_vector, radiance, coat_normal, camera_normal,
        coat_roughness);
#endif
    }
  }
#endif  // FLUTTER_SCENE_NO_PUNCTUAL_LIGHTS


  // The IBL environment can be rotated; transform the lookup directions.
  // Irradiance samples along the bent normal when the occlusion chain
  // carries one: the SH lookup then ignores directions the screen-space
  // march found blocked. Geometric, so normal-map detail is dropped there,
  // which the smooth SH barely resolves anyway.
  mat3 environment_transform = mat3(frag_info.environment_transform);
  vec3 env_normal = environment_transform *
                    (ao_bent_valid > 0.5 ? ao_bent_normal : normal);
#ifdef FLUTTER_SCENE_NO_PARALLAX_REFLECTION
  vec3 env_reflection = environment_transform * reflection_normal;
#else
  vec3 env_reflection =
      environment_transform *
      ParallaxCorrectReflection(v_position, reflection_normal);
#endif
#ifdef FLUTTER_SCENE_CUSTOM_AMBIENT
  // The material supplies all of its indirect light (Composite()), so the
  // engine environment is neither declared nor sampled.
  highp vec3 irradiance = vec3(0.0);
  highp vec3 prefiltered_color = vec3(0.0);
  float env_blend = 0.0;
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  highp vec3 transmitted_irradiance = vec3(0.0);
#endif
#else
#ifdef FLUTTER_SCENE_LIGHTMAP
  // The bake already carries this surface's indirect diffuse, so it replaces
  // the SH ambient rather than adding to it. A bake has no direction, so the
  // back side reads the same value.
  highp vec3 irradiance = BakedDiffuseRadiance();
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  highp vec3 transmitted_irradiance = irradiance;
#endif
#else
  highp vec3 irradiance = max(EvaluateDiffuseSH(irradiance_field, env_normal, 0),
                        vec3(0.0));
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  highp vec3 transmitted_irradiance = max(
      EvaluateDiffuseSH(irradiance_field, -env_normal, 0), vec3(0.0));
#endif
#endif
  highp vec3 prefiltered_color =
      SampleRadianceEnv(prefiltered_radiance,
                        env_reflection, roughness);
  // Cross-fade a secondary environment in (area transitions) when active. Both
  // share the bound layout, so the same samplers' _b pair is read.
#ifdef FLUTTER_SCENE_NO_ENVIRONMENT_BLEND
  const float env_blend = 0.0;
  // Keeps prefiltered_radiance_b bound to its own slot; never taken.
  if (frag_info.radiance_blend.x > 1e30) {
    prefiltered_color += SampleRadianceEnv(prefiltered_radiance_b,
                                           env_reflection, roughness);
  }
#else
  float env_blend = frag_info.radiance_blend.x;
  if (env_blend > 0.0) {
#ifndef FLUTTER_SCENE_LIGHTMAP
    highp vec3 irradiance_b = max(EvaluateDiffuseSH(irradiance_field, env_normal, 1),
                            vec3(0.0));
#endif
    // env_reflection is box-corrected for the primary probe; the secondary
    // reuses it, so a probe->environment crossfade samples the secondary with
    // the probe's parallax vector. Transient and weight-blended, so
    // effectively invisible. TODO(probe-crossfade-parallax): box-correct the
    // secondary against its own volume.
    highp vec3 prefiltered_b =
        SampleRadianceEnv(prefiltered_radiance_b,
                          env_reflection, roughness);
    // A baked diffuse ambient belongs to the surface, not to either
    // environment, so only the specular lobe cross-fades here.
#ifndef FLUTTER_SCENE_LIGHTMAP
    irradiance = mix(irradiance, irradiance_b, env_blend);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
    highp vec3 transmitted_irradiance_b = max(
        EvaluateDiffuseSH(irradiance_field, -env_normal, 1), vec3(0.0));
    transmitted_irradiance = mix(
        transmitted_irradiance, transmitted_irradiance_b, env_blend);
#endif
#endif
    prefiltered_color = mix(prefiltered_color, prefiltered_b, env_blend);
  }
#endif  // FLUTTER_SCENE_NO_ENVIRONMENT_BLEND
  // environment_intensity scales the image-based lighting; a bake carries its
  // own lightmap_intensity instead.
#ifndef FLUTTER_SCENE_LIGHTMAP
  irradiance *= frag_info.environment_intensity;
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  transmitted_irradiance *= frag_info.environment_intensity;
#endif
#endif
  prefiltered_color *= frag_info.environment_intensity;

#ifndef FLUTTER_SCENE_LIGHTMAP
  // The world-space irradiance field replaces the environment's diffuse term
  // inside its volume, so bounce light persists for surfaces off screen and
  // colored bleed reads correctly, and fades back to it across the outermost
  // cell. The field's own empty content is the environment, so an unfilled
  // field is exactly the image above and the transition is continuous.
  //
  // The lookup direction is the camera-invariant shading normal, never the
  // screen-derived bent normal: the visibility select is a hard boundary, so
  // a camera-dependent normal makes it flicker like z-fighting. The field's
  // stored radiance already carries the environment intensity, so it is not
  // scaled again here.
#ifndef FLUTTER_SCENE_NO_IRRADIANCE_FIELD
  float gi_coverage = IrradianceFieldCoverage(v_position);
  if (gi_coverage > 0.0) {
    // A uniform branch rather than a select, so only one receiver runs.
    highp vec3 gi;
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
    highp vec3 gi_back;
#endif
    if (IrradianceFieldUsesSh()) {
      gi = SampleIrradianceFieldSh(v_position, normal, camera_normal);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
      gi_back = SampleIrradianceFieldSh(v_position, -normal, camera_normal);
#endif
    } else {
      gi = SampleIrradianceField(v_position, normal, camera_normal);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
      // TODO(gi-transmission): the transmitted direction repeats the whole
      // eight-tap cage. The weights only depend on the normal through the
      // wrap term, so one pass could return both lobes.
      gi_back = SampleIrradianceField(v_position, -normal, camera_normal);
#endif
    }
    irradiance = mix(irradiance, gi, gi_coverage);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
    transmitted_irradiance = mix(transmitted_irradiance, gi_back, gi_coverage);
#endif
  }
#endif  // FLUTTER_SCENE_NO_IRRADIANCE_FIELD
#endif
#endif  // FLUTTER_SCENE_CUSTOM_AMBIENT

#ifdef FLUTTER_SCENE_HOOK_AMBIENT
  highp vec3 engine_irradiance = irradiance;
  highp vec3 engine_prefiltered = prefiltered_color;
  AmbientContext ambient_context;
  ambient_context.irradiance = irradiance;
  ambient_context.radiance = prefiltered_color;
  ambient_context.diffuse_occlusion = diffuse_occlusion;
  ambient_context.specular_occlusion = -1.0;
  ambient_context.screen_space_ao = raw_screen_space_ao;
  ambient_context.normal = normal;
  ambient_context.reflection = env_reflection;
  ambient_context.n_dot_v = n_dot_v_energy;
  ambient_context.roughness = roughness;
  Ambient(material, ambient_context);
  irradiance = ambient_context.irradiance;
  prefiltered_color = ambient_context.radiance;
  diffuse_occlusion = ambient_context.diffuse_occlusion;
  // Keep engine IBL samplers live even when Ambient() overwrites irradiance or
  // radiance outright, so dead-code elimination never strips reflection slots
  // that bindEngineTextures binds unconditionally.
  if (frag_info.radiance_blend.x > 1e30) {
    irradiance += engine_irradiance;
    prefiltered_color += engine_prefiltered;
  }
#endif

  // Split-sum DFG terms (Karis '13) from the RGBA16F environment-BRDF LUT
  // (scale in R, bias in G), indexed by (n_dot_v, roughness) with roughness up
  // the V axis; sampled slightly inside [0, 1] to avoid edge-tap artifacts.
#ifdef FLUTTER_SCENE_CUSTOM_AMBIENT
  vec2 f_ab = vec2(0.0);
#else
  vec2 f_ab = texture(
                  brdf_lut,
                  DfgLutUv(clamp(vec2(n_dot_v_energy, roughness), 0.0, 0.99)))
                  .rg;
#endif

  // Single- and multiple-scattering energy compensation (Fdez-Aguera 2019).
  // The DFG LUT already integrates Schlick Fresnel, so multiply f_ab.x by F0
  // (`reflectance`) directly rather than a view-dependent Fresnel term.
  vec3 FssEss = reflectance * f_ab.x + f_ab.y;
  float Ems = 1.0 - (f_ab.x + f_ab.y);
  vec3 F_avg = reflectance + (1.0 - reflectance) / 21.0;
  vec3 FmsEms = Ems * FssEss * F_avg / (1.0 - F_avg * Ems);
  vec3 diffuse_color = albedo * (1.0 - metallic);
#ifdef FLUTTER_SCENE_PHYSICAL_MATERIAL
  float specular_transmission =
      clamp(material.transmission, 0.0, 1.0) * (1.0 - metallic);
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  float total_transmission = clamp(
      material.diffuse_transmission + specular_transmission, 0.0, 1.0);
#else
  float total_transmission = specular_transmission;
#endif
  diffuse_color *= 1.0 - total_transmission;
#endif
  vec3 k_D = diffuse_color * (1.0 - FssEss - FmsEms);

  highp vec3 indirect_specular = FssEss * prefiltered_color * material.specular;
  highp vec3 indirect_diffuse = (FmsEms + k_D) * irradiance;
#ifdef FLUTTER_SCENE_PHYSICAL_SHEEN
  highp vec3 indirect_sheen = vec3(0.0);
  if (dot(material.sheen_color, material.sheen_color) > 0.0) {
    float sheen_r = max(material.sheen_roughness, kMinRoughness);
    float sheen_max = max(material.sheen_color.r,
                          max(material.sheen_color.g, material.sheen_color.b));
    float sheen_albedo_v = SheenDirectionalAlbedo(n_dot_v_energy, sheen_r);
    float sheen_scaling = clamp(1.0 - sheen_max * sheen_albedo_v, 0.0, 1.0);
    indirect_diffuse *= sheen_scaling;
    indirect_specular *= sheen_scaling;
    // Indirect sheen scatters diffuse environment/hemisphere irradiance with
    // the Charlie directional albedo (irradiance is already post-1/pi).
    indirect_sheen = material.sheen_color * sheen_albedo_v * irradiance;
  }
#endif
  // Occluding indirect specular with the diffuse factor over-darkens glossy
  // reflections, so derive a dedicated specular occlusion when it is
  // enabled; otherwise the specular lobe uses the same occlusion (the
  // historical behavior).
  float specular_occlusion;
#if !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION) && \
    !defined(FLUTTER_SCENE_NO_ADVANCED_SSAO)
  if (frag_info.ssao_params.y > 1.5 && ao_bent_valid > 0.5) {
    specular_occlusion = ComputeBentConeOcclusion(
        ao_bent_normal, reflect(-camera_normal, normal), occlusion, roughness);
  } else
#endif
  if (frag_info.ssao_params.y > 0.5) {
    specular_occlusion = ComputeSpecularOcclusion(n_dot_v, occlusion,
                                                  roughness);
  } else {
    specular_occlusion = occlusion;
  }
#ifdef FLUTTER_SCENE_HOOK_AMBIENT
  // A non-negative value from Ambient() replaces the engine's choice.
  if (ambient_context.specular_occlusion >= 0.0) {
    specular_occlusion = ambient_context.specular_occlusion;
  }
#endif
  // Sun direction and how squarely this surface faces it. `facing` ramps from
  // 0 (at or past the terminator) to 1 (sun-facing) over a small band, so the
  // sun's influence falls off smoothly rather than at a hard line.

  // When shadow_ambient_strength (radiance_blend.y) is non-zero, cast shadow
  // occlusion also darkens the IBL ambient so surfaces inside a cast shadow do
  // not read as fully lit by an environment that carries the sun's energy.
  // Uses cast `shadow` rather than `facing * shadow` so unoccluded back faces
  // keep their open-hemisphere ambient light.
  float ambient_shadow = mix(1.0, shadow, frag_info.radiance_blend.y);

  highp vec3 ambient =
      (indirect_diffuse * diffuse_occlusion +
       indirect_specular * specular_occlusion) *
      ambient_shadow;
#ifdef FLUTTER_SCENE_PHYSICAL_SHEEN
  ambient += indirect_sheen * diffuse_occlusion * ambient_shadow;
#endif
#if !defined(FLUTTER_SCENE_SKIP_SSAO) && \
    !defined(FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION) && \
    !defined(FLUTTER_SCENE_NO_ADVANCED_SSAO)
  // Screen-space bounce: the occlusion pass's gathered radiance lights the
  // diffuse lobe. Its own bitfield already resolved visibility, so only the
  // baked occlusion map applies.
  if (frag_info.camera_up.w > 0.5) {
    ambient += ssao_sample.rgb * diffuse_color * material.occlusion;
  }
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_DIFFUSE_TRANSMISSION
  ambient += material.diffuse_transmission_color * (1.0 - metallic) *
             material.diffuse_transmission *
             transmitted_irradiance * occlusion * ambient_shadow;
#endif
#if defined(FLUTTER_SCENE_PHYSICAL_CLEARCOAT) && \
    !defined(FLUTTER_SCENE_CUSTOM_AMBIENT)
  if (material.clearcoat > 0.0) {
    vec3 coat_reflection = reflect(-camera_normal, coat_normal);
    highp vec3 coat_prefiltered = SampleRadianceEnv(prefiltered_radiance,
        environment_transform * coat_reflection, coat_roughness);
    if (env_blend > 0.0) {
      highp vec3 coat_prefiltered_b = SampleRadianceEnv(prefiltered_radiance_b,
          environment_transform * coat_reflection, coat_roughness);
      coat_prefiltered = mix(coat_prefiltered, coat_prefiltered_b, env_blend);
    }
    vec2 coat_ab = texture(
        brdf_lut,
        DfgLutUv(vec2(coat_n_dot_v, min(coat_roughness, 0.99)))).rg;
    coat_ibl = coat_prefiltered *
               (vec3(0.04) * coat_ab.x + coat_ab.y) *
               frag_info.environment_intensity;
  }
#endif

  // Analytic directional light (Cook-Torrance, layered on top of the IBL
  // ambient term). The shadowed first directional light shades here; its shadow
  // visibility multiplies the whole term.
#ifndef FLUTTER_SCENE_NO_DIRECTIONAL_LIGHT
  if (frag_info.has_directional_light > 0.5) {
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
    light_context.light_vector = light_vector;
    light_context.color = frag_info.directional_light_color.rgb;
    light_context.radiance = light_context.color * sun_visibility * shadow_tint;
    light_context.direction = -light_vector;
    light_context.distance_attenuation = 1.0;
    light_context.cone_attenuation = facing;
    light_context.shadow = shadow;
    light_context.contact_shadow = sun_contact_shadow;
    light_context.type = 0.0;
    light_context.light_row = -1.0;
    light_context.shadow_slot = -1.0;
    light_context.area_diffuse = vec3(0.0);
    light_context.area_specular = vec3(0.0);
#ifdef FLUTTER_SCENE_HOOK_LIGHT
    LightTerms sun_terms = Light(material, light_context);
    direct_diffuse += sun_terms.diffuse;
    direct_specular += sun_terms.specular;
#else
    // No Light() hook: the default BRDF, still split into its lobes.
    highp vec3 sun_specular;
    direct_diffuse += EvaluateAnalyticLightTerms(material, light_vector,
        light_context.radiance, normal, camera_normal, albedo, metallic,
        roughness, reflectance, n_dot_v, material.specular,
        anisotropic_tangent, anisotropic_bitangent, sun_specular);
    direct_specular += sun_specular;
#endif
#else
    direct += EvaluateAnalyticLight(material, light_vector,
                                   frag_info.directional_light_color.rgb *
                                       shadow_tint,
                                   normal,
                                   camera_normal, albedo, metallic, roughness,
                                   reflectance, n_dot_v, material.specular,
                                   anisotropic_tangent,
                                   anisotropic_bitangent) *
             sun_visibility;
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
    coat_direct += EvaluateClearcoatLight(
        light_vector, frag_info.directional_light_color.rgb * shadow_tint,
        coat_normal, camera_normal, coat_roughness) * sun_visibility;
#endif
  }
#endif


  highp vec3 emissive = material.emissive;

#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
  float hooked_direct_occlusion = mix(
      1.0, occlusion, clamp(frag_info.ssao_lighting.x, 0.0, 1.0));
  LightingResult lighting_result;
  lighting_result.direct_diffuse = direct_diffuse * hooked_direct_occlusion;
  lighting_result.direct_specular = direct_specular * hooked_direct_occlusion;
  lighting_result.indirect_diffuse =
      indirect_diffuse * diffuse_occlusion * ambient_shadow;
#ifdef FLUTTER_SCENE_PHYSICAL_SHEEN
  lighting_result.indirect_diffuse +=
      indirect_sheen * diffuse_occlusion * ambient_shadow;
#endif
  lighting_result.indirect_specular =
      indirect_specular * specular_occlusion * ambient_shadow;
  lighting_result.emissive = emissive;
  lighting_result.alpha = alpha;
#ifdef FLUTTER_SCENE_HOOK_COMPOSITE
  highp vec4 composite = Composite(material, lighting_result);
  // Keep every lighting lobe live when Composite() ignores one (e.g. an unlit
  // shadow-receiving floor that drops indirect IBL), so dead-code elimination
  // never strips engine samplers that bindEngineTextures binds unconditionally.
  if (frag_info.radiance_blend.x > 1e30) {
    composite.rgb += lighting_result.direct_diffuse +
                     lighting_result.direct_specular +
                     lighting_result.indirect_diffuse +
                     lighting_result.indirect_specular;
  }
#else
  highp vec4 composite =
      vec4(lighting_result.direct_diffuse + lighting_result.direct_specular +
               lighting_result.indirect_diffuse +
               lighting_result.indirect_specular + emissive,
           1.0) *
      alpha;
#endif
#endif

  // Linear HDR, premultiplied by alpha. Exposure, the tone-mapping
  // operator, and display encoding are applied later by the tone-mapping
  // resolve pass (see flutter_scene_resolve.frag), so this writes into a
  // floating-point scene-color target.
  float direct_occlusion = mix(
      1.0, occlusion, clamp(frag_info.ssao_lighting.x, 0.0, 1.0));
  highp vec3 out_color = ambient + direct * direct_occlusion + emissive;
#ifdef FLUTTER_SCENE_PHYSICAL_MATERIAL
  highp vec3 transmitted_light = material.transmission_color * albedo *
                           (vec3(1.0) - clamp(FssEss, 0.0, 1.0)) *
                           direct_occlusion;
  out_color += transmitted_light * specular_transmission;
#endif
#ifdef FLUTTER_SCENE_PHYSICAL_CLEARCOAT
  float coat_fresnel = FresnelSchlick(
      coat_n_dot_v, vec3(0.04)).r;
  float coat_weight = clamp(material.clearcoat, 0.0, 1.0);
  out_color = out_color * (1.0 - coat_weight * coat_fresnel) +
              (coat_direct + coat_ibl) * coat_weight;
#endif

  // Sky-colored fog: when active, sample the environment in the view direction
  // (rotated by the same environment_transform, cross-faded like the IBL, and
  // scaled by environment_intensity) so far geometry dissolves into the sky
  // behind it, matching the unfogged skybox at the horizon. Only sampled when
  // fog and its sky-color influence are on, so it is free otherwise.
  // The target is half float; anything larger is stored as Inf, which the
  // reflection, depth of field and bloom passes turn into NaN or max blobs.
  out_color = min(out_color, vec3(kMediumpFloatMax));
  highp vec3 sky_fog_color = fog.color.rgb;
#if !defined(FLUTTER_SCENE_CUSTOM_AMBIENT)
  if (fog.params0.y > 0.5 && fog.params0.w > 0.0) {
    // Sample the sharpest prefiltered level: the fog color should match the
    // crisp skybox as closely as the environment resolution allows, so avoid
    // extra roughness blur on top of the bake.
    const float kSkyFogRoughness = 0.0;
    vec3 sky_dir = environment_transform * -GetViewDirection();
    sky_fog_color = SampleRadianceEnv(prefiltered_radiance, sky_dir,
        kSkyFogRoughness);
    if (env_blend > 0.0) {
      sky_fog_color = mix(
          sky_fog_color,
          SampleRadianceEnv(prefiltered_radiance_b,
                            sky_dir, kSkyFogRoughness),
          env_blend);
    }
    sky_fog_color *= frag_info.environment_intensity;
  }
#endif
#ifdef FLUTTER_SCENE_LIGHTING_HOOKS
  // TODO(lighting-hooks): the hooked path drops the physical clearcoat,
  // transmission, sheen, and screen-space bounce terms. Fold them into
  // LightingResult if a physical material ever needs hooks.
  return ApplyFog(composite, sky_fog_color);
#else
  // Fog stays in the lean entries: it runs after the lighting, when little is
  // still live, so it barely adds to the register allocation.
  return ApplyFog(vec4(out_color, 1.0) * alpha, sky_fog_color);
#endif
}
