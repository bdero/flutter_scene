// Shadow-atlas and punctual-light sampling, shared by the full lighting
// framework (material_lighting.glsl) and materials that sample shadows
// without running the lighting (the shadow catcher).
//
// Requires, declared before this file is included: the FragInfo uniform block
// (as `frag_info`) and the `shadow_map` (unless FLUTTER_SCENE_SKIP_SHADOWS),
// `punctual_lights`, and `punctual_index` samplers from
// material_engine_lighting.glsl.

#ifndef FLUTTER_SCENE_SKIP_SHADOWS
// Places a tile UV (v up, as `ndc * 0.5 + 0.5`) in the atlas tile whose
// top-left corner is `origin` and extent `extent`, both in atlas UV. The atlas
// is a render-to-texture target stored top-down, so a top-down texture's top
// row is v=0 and V flips. This is intrinsic to the top-down storage (not a
// backend Y-flip workaround), so it is unconditional.
highp vec2 AtlasUv(highp vec2 tile_uv, highp vec2 origin, highp vec2 extent) {
  return origin + vec2(tile_uv.x, 1.0 - tile_uv.y) * extent;
}

// One rotated Poisson-disk PCF tap into a cascade's atlas tile.
// Samples the caster depth for the soft-shadow blocker search, with the
// same tile mapping as ShadowTap and no comparison.
highp float ShadowTapDepth(vec2 p, float ca, float sa, highp float radius,
                           highp vec2 uv, highp vec2 origin,
                           highp vec2 extent) {
  highp vec2 offset = vec2(p.x * ca - p.y * sa, p.x * sa + p.y * ca) * radius;
  highp vec2 cuv = clamp(uv + offset, vec2(frag_info.shadow_texel_size),
                   vec2(1.0 - frag_info.shadow_texel_size));
  return textureLod(shadow_map, AtlasUv(cuv, origin, extent), 0.0).r;
}

float ShadowTap(vec2 p, float ca, float sa, highp float radius, highp vec2 uv,
                highp vec2 origin, highp vec2 extent,
                highp float receiver_depth,
                highp vec2 receiver_plane_slope) {
  highp vec2 offset = vec2(p.x * ca - p.y * sa, p.x * sa + p.y * ca) * radius;
  // Keep samples a texel inside this cascade's tile. This also protects the
  // boundary if a custom backend applies filtering to the atlas.
  highp vec2 cuv = clamp(uv + offset, vec2(frag_info.shadow_texel_size),
                   vec2(1.0 - frag_info.shadow_texel_size));
  highp float caster_depth =
      textureLod(shadow_map, AtlasUv(cuv, origin, extent), 0.0).r;
  // Clamp tap_receiver to 1.0 so slope extrapolation near a cascade's far clip
  // plane cannot exceed cleared 1.0 texels and falsely self-shadow.
  highp float tap_receiver = min(
      receiver_depth +
          clamp(dot(cuv - uv, receiver_plane_slope), -0.02, 0.02),
      1.0);
  return tap_receiver <= caster_depth ? 1.0 : 0.0;
}

// 2x2 bilinear percentage-closer filtering for one tap. Evaluates four adjacent
// shadow texels and continuously interpolates the depth tests across fractional
// texels, producing smooth analog penumbras without noise rotation or stepping.
float ShadowTapBilinear(vec2 p, highp float radius, highp vec2 uv,
                        highp vec2 origin, highp vec2 extent,
                        highp float receiver_depth,
                        highp vec2 receiver_plane_slope) {
  highp vec2 offset = p * radius;
  highp vec2 cuv = clamp(uv + offset, vec2(frag_info.shadow_texel_size),
                   vec2(1.0 - frag_info.shadow_texel_size));
  highp float tap_receiver = min(
      receiver_depth +
          clamp(dot(cuv - uv, receiver_plane_slope), -0.02, 0.02),
      1.0);
  // Texel coordinates within the tile, top-down like the atlas.
  highp vec2 tile_tex =
      vec2(cuv.x, 1.0 - cuv.y) / frag_info.shadow_texel_size - vec2(0.5);
  highp vec2 base = floor(tile_tex);
  highp vec2 f = tile_tex - base;
  highp vec2 cuv00 = (base + vec2(0.5)) * frag_info.shadow_texel_size;
  highp vec2 atlas_uv00 = origin + cuv00 * extent;
  highp vec2 step_uv = frag_info.shadow_texel_size * extent;

  highp float d00 = textureLod(shadow_map, atlas_uv00, 0.0).r;
  highp float d10 = textureLod(shadow_map, atlas_uv00 + vec2(step_uv.x, 0.0), 0.0).r;
  highp float d01 = textureLod(shadow_map, atlas_uv00 + vec2(0.0, step_uv.y), 0.0).r;
  highp float d11 = textureLod(shadow_map, atlas_uv00 + step_uv, 0.0).r;

  float s00 = tap_receiver <= d00 ? 1.0 : 0.0;
  float s10 = tap_receiver <= d10 ? 1.0 : 0.0;
  float s01 = tap_receiver <= d01 ? 1.0 : 0.0;
  float s11 = tap_receiver <= d11 ? 1.0 : 0.0;

  return mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);
}

// Applies the directional shadow receiver's normal-offset bias along the
// geometric normal. Kept strictly proportional to shadow_normal_bias so soft
// penumbra radii never lift receivers off contact surfaces; wide PCF/PCSS
// kernels clear tilted surfaces via per-tap receiver-plane depth slopes.
highp vec3 BiasDirectionalShadowPosition(highp vec3 world_pos, vec3 n) {
  vec3 light_toward = -normalize(frag_info.directional_light_direction.xyz);
  float ndotl = clamp(dot(n, light_toward), 0.0, 1.0);
  float sin_theta = sqrt(max(1.0 - ndotl * ndotl, 0.0));
  highp float normal_offset =
      frag_info.shadow_normal_bias * (0.5 + 0.5 * sin_theta);
  return world_pos + n * normal_offset;
}

// Analytical receiver-plane depth gradient (dz/du, dz/dv) in cascade UV space
// derived from the smooth geometric normal and the orthographic cascade matrix.
// Avoids screen-derivative triangle seams on curved geometry and keeps wide
// PCF/PCSS kernels acne-free on tilted receivers without lifting contact points.
highp vec2 ReceiverPlaneDepthSlope(highp mat4 light_matrix, vec3 n) {
  highp vec3 rx = vec3(light_matrix[0][0], light_matrix[1][0], light_matrix[2][0]);
  highp vec3 ry = vec3(light_matrix[0][1], light_matrix[1][1], light_matrix[2][1]);
  highp vec3 rz = vec3(light_matrix[0][2], light_matrix[1][2], light_matrix[2][2]);
  highp float nx = dot(n, rx) / max(dot(rx, rx), 1e-12);
  highp float ny = dot(n, ry) / max(dot(ry, ry), 1e-12);
  highp float nz = dot(n, rz) / max(dot(rz, rz), 1e-12);
  highp float inv_nz = (nz < 0.0 ? -1.0 : 1.0) / max(abs(nz), 1e-3);
  return clamp(vec2(-2.0 * nx, -2.0 * ny) * inv_nz, vec2(-2.0), vec2(2.0));
}

// Variance Shadow Map Chebyshev upper bound with linear light-bleed reduction.
// Single-return so the surrounding cascade loop emits no inner return wrapper.
float EvaluateVsmVisibility(highp vec2 moments, highp float receiver_depth,
                            float bleed_reduction) {
  float visibility = 1.0;
  if (receiver_depth > moments.x) {
    highp float variance = max(moments.y - moments.x * moments.x, 1e-6);
    highp float d = receiver_depth - moments.x;
    float p_max = variance / (variance + d * d);
    float cut = clamp(bleed_reduction, 0.0, 0.95);
    visibility = clamp((p_max - cut) / max(1.0 - cut, 1e-4), 0.0, 1.0);
  }
  return visibility;
}

// Manual bilinear fetch over an FP32 VSM moment tile using nearest-filtered
// taps, clamped strictly inside the cascade tile so float32 filtering stays
// portable across all backends without textureSize() cbuffer metadata.
highp vec2 SampleVsmMomentsBilinear(highp vec2 uv, highp vec2 origin,
                                    highp vec2 extent) {
  highp vec2 inv_atlas = frag_info.shadow_texel_size * extent;
  highp vec2 atlas_size = vec2(1.0) / max(inv_atlas, vec2(1e-6));
  highp vec2 min_uv = origin + inv_atlas * 0.5;
  highp vec2 max_uv = origin + extent - inv_atlas * 0.5;
  highp vec2 atlas_uv = clamp(AtlasUv(uv, origin, extent), min_uv, max_uv);
  highp vec2 texel = atlas_uv * atlas_size - 0.5;
  highp vec2 f = fract(texel);
  highp vec2 base = (floor(texel) + 0.5) * inv_atlas;
  highp vec2 p00 = clamp(base, min_uv, max_uv);
  highp vec2 p10 = clamp(base + vec2(inv_atlas.x, 0.0), min_uv, max_uv);
  highp vec2 p01 = clamp(base + vec2(0.0, inv_atlas.y), min_uv, max_uv);
  highp vec2 p11 = clamp(base + inv_atlas, min_uv, max_uv);
  highp vec2 m00 = textureLod(shadow_map, p00, 0.0).rg;
  highp vec2 m10 = textureLod(shadow_map, p10, 0.0).rg;
  highp vec2 m01 = textureLod(shadow_map, p01, 0.0).rg;
  highp vec2 m11 = textureLod(shadow_map, p11, 0.0).rg;
  return mix(mix(m00, m10, f.x), mix(m01, m11, f.x), f.y);
}

// The rotated Poisson kernel's tap positions. A constant array reads as one
// indexed load; an if-ladder keeps every compare live across the kernel loop,
// which some GLES compilers pay for in registers in every lit shader.
const vec2 kPoissonShadowTaps[16] = vec2[16](
    vec2(-0.94201624, -0.39906216),
    vec2(0.94558609, -0.76890725),
    vec2(-0.09418410, -0.92938870),
    vec2(0.34495938, 0.29387760),
    vec2(-0.91588581, 0.45771432),
    vec2(-0.81544232, -0.87912464),
    vec2(-0.38277543, 0.27676845),
    vec2(0.97484398, 0.75648379),
    vec2(0.44323325, -0.97511554),
    vec2(0.53742981, -0.47373420),
    vec2(-0.26496911, -0.41893023),
    vec2(0.79197514, 0.19090188),
    vec2(-0.24188840, 0.99706507),
    vec2(-0.81409955, 0.91437590),
    vec2(0.19984126, 0.78641367),
    vec2(0.14383161, -0.14100790));

vec2 PoissonShadowTap(int i) {
  return i < 16 ? kPoissonShadowTaps[i] : vec2(0.0);
}

vec2 FixedShadowTap(int i) {
  if (i < 3) return vec2(float(i) - 1.0, -1.0);
  if (i < 6) return vec2(float(i - 3) * 0.5 - 0.5, -0.5);
  if (i < 11) return vec2(float(i - 6) * 0.5 - 1.0, 0.0);
  if (i < 14) return vec2(float(i - 11) * 0.5 - 0.5, 0.5);
  return vec2(float(i - 14) - 1.0, 1.0);
}

// Samples one cascade's tile of the shadow atlas. `proj` is the normal-biased
// receiver projected into the cascade (NDC xy, depth z), and
// `receiver_plane_slope` is the analytical depth gradient (dz/du, dz/dv) in
// cascade UV space.
float SampleCascade(int cascade, int count, highp vec3 proj, highp float box,
                    highp vec2 receiver_plane_slope) {
  highp vec2 uv = proj.xy * 0.5 + 0.5;
  // The depth bias is world-space; convert it to this cascade's clip-z (its
  // orthographic depth range is 7 * box: the toward-sun reach + forward margin
  // in light.dart, _casterReachRadii + _forwardMarginRadii, over the half-width
  // that makes box) so a caster crosses the shadow threshold at the same world
  // height in every cascade, with no discontinuity where cascades meet.
  highp float receiver_depth = proj.z - frag_info.shadow_bias / (7.0 * box);

  // The cascades fill a grid at the atlas's top-left corner.
  highp vec2 extent = frag_info.shadow_atlas_params.yz;
  highp float columns = frag_info.shadow_atlas_params.w;
  highp float fc = float(cascade);
  highp vec2 origin =
      vec2(mod(fc, columns), floor((fc + 0.5) / columns)) * extent;

  // Select the tap positions without duplicating the texture samples in both
  // branches. Duplicating both kernels here expands to 33 samples per cascade
  // in the generated GLES source even though the choice is uniform.
  float filter_index = frag_info.directional_light_direction.w;
  float fixed_filter = step(0.5, filter_index) * (1.0 - step(1.5, filter_index));
  // The fixed grid does not rotate, so it skips the noise, cosine, and sine.
  float ca = 1.0;
  float sa = 0.0;
  if (fixed_filter < 0.5) {
    highp float noise = fract(
        52.9829189 *
        fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    float angle = noise * 6.28318530718;
    ca = cos(angle);
    sa = sin(angle);
  }

  // World-space penumbra -> this cascade's UV space, floored at a texel.
  highp float max_radius =
      max(frag_info.shadow_softness / box, frag_info.shadow_texel_size);
  highp float radius = max_radius;
#ifdef FLUTTER_SCENE_NO_PCSS_SHADOWS
  // Compiled out (LightingFeature.pcssShadows): the runtime never selects it,
  // and a constant lets the compiler drop the blocker search and its kernel.
  bool is_pcss = false;
#else
  bool is_pcss = filter_index > 1.5 && filter_index < 2.5;
#endif
  bool pcss_lit = false;
  if (is_pcss) {
    // Percentage-closer soft shadows: find the mean blocker depth inside the
    // light's angular cone, then widen the filter with the blocker distance
    // so shadows sharpen at contact. Clamp the search radius to max_radius so
    // distant ortho near planes cannot blow up the disk and miss thin casters,
    // and anchor tap 0 at the center so narrow occluders are always caught.
    highp float cone = tan(frag_info.camera_right.w);
    highp float search_radius =
        clamp(cone * 7.0 * receiver_depth, frag_info.shadow_texel_size,
              max_radius);
    highp float blocker_sum = 0.0;
    float blocker_count = 0.0;
    for (int i = 0; i < 16; i++) {
      vec2 tap = vec2(0.0);
      if (i > 0) {
        float r = sqrt((float(i) - 0.5) / 15.0);
        float theta = float(i - 1) * 2.39996323 + 0.37;
        tap = vec2(cos(theta), sin(theta)) * r;
      }
      highp vec2 rot_offset =
          vec2(tap.x * ca - tap.y * sa, tap.x * sa + tap.y * ca) * search_radius;
      highp vec2 cuv = clamp(uv + rot_offset, vec2(frag_info.shadow_texel_size),
                             vec2(1.0 - frag_info.shadow_texel_size));
      highp float plane_offset =
          clamp(dot(cuv - uv, receiver_plane_slope), -0.02, 0.02);
      highp float tap_receiver = min(receiver_depth + plane_offset - 3e-5, 1.0);
      highp float caster =
          textureLod(shadow_map, AtlasUv(cuv, origin, extent), 0.0).r;
      float hit = step(caster, tap_receiver) * step(caster, 0.999999);
      blocker_sum += (caster - plane_offset) * hit;
      blocker_count += hit;
    }
    if (blocker_count < 0.5) {
      pcss_lit = true;
    } else {
      highp float mean_blocker = blocker_sum / blocker_count;
      highp float penumbra =
          cone * 7.0 * max(receiver_depth - mean_blocker, 0.0);
      radius = clamp(penumbra, 0.75 * frag_info.shadow_texel_size, max_radius);
    }
  }

  // The Poisson positions are selected when fixed_filter is 0, the stable grid
  // positions when it is 1. The latter preserves the same 17-tap pattern.
  float shadow = 0.0;
  // Most fragments are fully lit or fully shadowed. Probe the kernel's center
  // and corners first and run the full kernel only where they disagree (the
  // penumbra), which cuts the shadow-map reads on texture-rate-bound GPUs.
  // PCSS and VSM take their own paths.
  bool settled = false;
  if (pcss_lit) {
    shadow = 1.0;
    settled = true;
#ifndef FLUTTER_SCENE_NO_VARIANCE_SHADOWS
  } else if (filter_index > 3.5) {
    // Variance Shadow Map: bilinear FP32 moment lookup + Chebyshev bound.
    highp vec2 moments = SampleVsmMomentsBilinear(uv, origin, extent);
    shadow = EvaluateVsmVisibility(
        moments, receiver_depth, frag_info.cloud_shadow_offset.z);
    settled = true;
#endif
  } else if (filter_index < 1.5 || (filter_index > 2.5 && filter_index < 3.5)) {
    float probe =
        ShadowTap(vec2(0.0), ca, sa, radius, uv, origin, extent,
                  receiver_depth, receiver_plane_slope) +
        ShadowTap(vec2(-1.0, -1.0), ca, sa, radius, uv, origin, extent,
                  receiver_depth, receiver_plane_slope) +
        ShadowTap(vec2(1.0, -1.0), ca, sa, radius, uv, origin, extent,
                  receiver_depth, receiver_plane_slope) +
        ShadowTap(vec2(-1.0, 1.0), ca, sa, radius, uv, origin, extent,
                  receiver_depth, receiver_plane_slope) +
        ShadowTap(vec2(1.0, 1.0), ca, sa, radius, uv, origin, extent,
                  receiver_depth, receiver_plane_slope);
    settled = probe < 0.5 || probe > 4.5;
    shadow = probe * 0.2;
  }
  if (settled) {
    // The probes agree, PCSS found no blockers, or VSM resolved directly.
#ifndef FLUTTER_SCENE_NO_BILINEAR_SHADOWS
  } else if (filter_index > 2.5) {
    // 4-tap bilinear PCF: 4 taps x 4 texels = 16 samples total (matching the
    // 16-sample budget), producing continuous analog filtering with zero
    // noise rotation or stepped banding.
    float lit = ShadowTapBilinear(vec2(-0.7071, -0.7071), radius, uv, origin,
                                  extent, receiver_depth, receiver_plane_slope) +
                ShadowTapBilinear(vec2(0.7071, -0.7071), radius, uv, origin,
                                  extent, receiver_depth, receiver_plane_slope) +
                ShadowTapBilinear(vec2(-0.7071, 0.7071), radius, uv, origin,
                                  extent, receiver_depth, receiver_plane_slope) +
                ShadowTapBilinear(vec2(0.7071, 0.7071), radius, uv, origin,
                                  extent, receiver_depth, receiver_plane_slope);
    shadow = lit * 0.25;
#endif
  } else if (is_pcss) {
    // 24-tap rotated bilinear Vogel disk for smooth contact edges and wide
    // variable-width PCSS penumbras.
    float lit = 0.0;
    for (int i = 0; i < 24; i++) {
      float r = sqrt((float(i) + 0.5) / 24.0);
      float theta = float(i) * 2.39996323 + 1.17;
      vec2 base_tap = vec2(cos(theta), sin(theta)) * r;
      vec2 tap = vec2(base_tap.x * ca - base_tap.y * sa,
                      base_tap.x * sa + base_tap.y * ca);
      lit += ShadowTapBilinear(tap, radius, uv, origin, extent, receiver_depth,
                               receiver_plane_slope);
    }
    shadow = lit * (1.0 / 24.0);
  } else {
    int sample_count = fixed_filter > 0.5 ? 17 : 16;
    float lit = 0.0;
    for (int i = 0; i < 17; i++) {
      if (i >= sample_count) break;
      vec2 tap = mix(PoissonShadowTap(i), FixedShadowTap(i), fixed_filter);
      lit += ShadowTap(tap, ca, sa, radius, uv, origin, extent,
                       receiver_depth, receiver_plane_slope);
    }
    shadow = lit / float(sample_count);
  }

  // Only the last cascade has a real outer edge (inner cascades hand
  // off to the next), so fade just it back to lit at the boundary.
  if (cascade == count - 1 && frag_info.shadow_fade > 0.0) {
    highp float fade = frag_info.shadow_fade / box;
    vec2 edge = smoothstep(vec2(0.0), vec2(fade), uv) *
                smoothstep(vec2(0.0), vec2(fade), vec2(1.0) - uv);
    shadow = mix(1.0, shadow, edge.x * edge.y);
  }
  return shadow;
}

// How much of a cascade this fragment takes, falling from 1 at `band` inside
// the tile to 0 at its usable edge, so the next cascade supplies the rest. A
// zero band selects exactly 1.0, the hard hand-off where the first containing
// cascade takes the whole weight. Written as a select rather than an early
// return so no loop is emitted here (see SampleShadow); the ramp's width is
// floored to keep smoothstep well defined when it is unused.
float CascadeBlendWeight(highp vec2 uv, highp float margin, highp float band) {
  highp vec2 low = vec2(margin);
  highp vec2 high = vec2(margin + max(band, 1e-4));
  vec2 ramp = smoothstep(low, high, uv) * smoothstep(low, high, vec2(1.0) - uv);
  return band > 0.0 ? ramp.x * ramp.y : 1.0;
}

// Soft cascaded-shadow lookup. Returns 1.0 (lit) .. 0.0 (fully
// shadowed). `world_pos` and `n` are world-space; `n` is the geometric
// normal. Walks the cascades highest-resolution first, taking from each the
// weight its tile still has room for.
// The cascade is picked by a loop bounded by the cascade count, so
// SampleCascade is compiled once rather than once per cascade. Its three
// filters and the soft-shadow blocker search make it by far the largest block
// of the lit shaders, and four inlined copies of it dominated their compile
// time on backends that compile at run time (several seconds per pipeline on
// ANGLE's Direct3D backend).
//
// On GLES the cascade's matrix and box size are selected with literal indices,
// so no uniform array is indexed with a dynamic index (misread for indices past
// the first by some GLES drivers).
float SampleShadow(highp vec3 world_pos, vec3 n) {
#ifdef FLUTTER_SCENE_NO_SHADOW_CASCADES
  // The runtime fits one tile to the whole shadow distance.
  const int count = 1;
#else
  int count = int(frag_info.shadow_cascade_count);
#endif
  // Select and sample with the same displaced position. Selecting with the
  // original point could choose a tile that normal bias moves outside, making
  // every PCF tap clamp to one edge texel and producing a visible band.
  highp vec3 biased_world_pos = BiasDirectionalShadowPosition(world_pos, n);
  // Cross-fade half-width in a cascade's UV space, from the light's
  // cascadeOverlap. At 0 a cascade takes the full weight, so the first
  // containing cascade wins outright and the later ones are skipped.
  float band = frag_info.directional_light_color.w * 0.5;
  // Fade to lit by view depth before the shadow distance, at least
  // shadow_fade wide and a tenth of the distance. The tiles reach past it,
  // and a cached tile re-centres in steps, so without this the shadows of
  // distant surfaces would switch off a strip at a time as the camera moves.
  highp float limit = frag_info.dielectric_f0.w;
  float fade = 0.0;
  if (limit > 0.0) {
    highp float width = max(frag_info.shadow_fade, limit * 0.1);
    fade = smoothstep(limit - width, limit, GetFragmentViewDepth());
  }
  // The light's shadowStrength (camera_position.w) fades toward lit too.
  fade = 1.0 - (1.0 - fade) * clamp(frag_info.camera_position.w, 0.0, 1.0);
  float shadow_sum = 0.0;
  float weight = 0.0;
  // A fully faded fragment would discard its taps, so it skips them.
  // A single `return` (no early return inside the loop) also avoids a
  // nested-loop pattern that crashes a Direct3D shader compiler.
  if (fade < 1.0) {
    for (int i = 0; i < count; i++) {
      // No break: the remaining cascades fall through this test instead, so
      // the loop has a single exit.
      if (weight < 1.0) {
        highp vec4 pos = vec4(biased_world_pos, 1.0);
#ifdef FLUTTER_SCENE_NO_SHADOW_CASCADES
        highp mat4 light_matrix = frag_info.light_space_matrix[0];
        highp vec4 light_clip = light_matrix * pos;
        highp float box = frag_info.cascade_box_sizes[0];
#elif defined(IMPELLER_TARGET_METAL) || defined(IMPELLER_TARGET_VULKAN)
        highp mat4 light_matrix = frag_info.light_space_matrix[i];
        highp vec4 light_clip = light_matrix * pos;
        highp float box = frag_info.cascade_box_sizes[i];
#else
        // Literal indices, since some GLES drivers misread a dynamically
        // indexed uniform array. Each branch transforms by its own matrix,
        // so a GPU that flattens the branches still reads only one.
        highp mat4 light_matrix;
        highp vec4 light_clip;
        highp float box;
        if (i == 0) {
          light_matrix = frag_info.light_space_matrix[0];
          light_clip = light_matrix * pos;
          box = frag_info.cascade_box_sizes[0];
        } else if (i == 1) {
          light_matrix = frag_info.light_space_matrix[1];
          light_clip = light_matrix * pos;
          box = frag_info.cascade_box_sizes[1];
        } else if (i == 2) {
          light_matrix = frag_info.light_space_matrix[2];
          light_clip = light_matrix * pos;
          box = frag_info.cascade_box_sizes[2];
        } else {
          light_matrix = frag_info.light_space_matrix[3];
          light_clip = light_matrix * pos;
          box = frag_info.cascade_box_sizes[3];
        }
#endif
        highp vec3 proj = light_clip.xyz / light_clip.w;
        highp vec2 uv = proj.xy * 0.5 + 0.5;
        highp float margin =
            max(frag_info.shadow_softness / box, frag_info.shadow_texel_size);
        if (!(uv.x < margin || uv.x > 1.0 - margin || uv.y < margin ||
              uv.y > 1.0 - margin || proj.z < 0.0 || proj.z > 1.0)) {
          float take = min(CascadeBlendWeight(uv, margin, band), 1.0 - weight);
          if (take > 0.0) {
            highp vec2 slope = ReceiverPlaneDepthSlope(light_matrix, n);
            shadow_sum += take * SampleCascade(i, count, proj, box, slope);
            weight += take;
          }
        }
      }
    }
  }
  // Weight no cascade covered reads as lit.
  float shadow = shadow_sum + (1.0 - weight);
  return mix(shadow, 1.0, fade);
}

// Samples RGB shadow transmittance from colored translucent casters stored in
// companion cascade tiles (indices count..2*count-1) when
// frag_info.cloud_shadow_offset.w > 0.5. Each companion tile stores the nearest
// translucent caster's RGB tint in .rgb and depth in .a, so receivers in front
// of or on the caster stay untinted.
//
// Cascades are unrolled with literal indices and a single return, so the
// lookup emits no do/break loop.
#ifndef FLUTTER_SCENE_NO_SHADOW_TRANSMISSION
vec3 SampleDirectionalShadowTransmission(highp vec3 world_pos, vec3 n) {
  vec3 result = vec3(1.0);
  if (frag_info.cloud_shadow_offset.w >= 0.5 &&
      frag_info.directional_light_direction.w <= 3.5) {
    int count = int(frag_info.shadow_cascade_count);
    highp vec3 biased_world_pos = BiasDirectionalShadowPosition(world_pos, n);
    highp vec4 pos = vec4(biased_world_pos, 1.0);
    highp vec2 extent = frag_info.shadow_atlas_params.yz;
    highp float columns = frag_info.shadow_atlas_params.w;
    bool found = false;
    highp vec2 found_uv = vec2(0.0);
    highp float found_z = 0.0;
    int found_idx = 0;

    if (count > 0) {
      highp vec4 lc = frag_info.light_space_matrix[0] * pos;
      highp vec3 proj = lc.xyz / lc.w;
      highp vec2 uv = proj.xy * 0.5 + 0.5;
      if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0 &&
          proj.z >= 0.0 && proj.z <= 1.0) {
        found = true;
        found_uv = uv;
        found_z = proj.z;
        found_idx = 0;
      }
    }
#ifndef FLUTTER_SCENE_NO_SHADOW_CASCADES
    if (!found && count > 1) {
      highp vec4 lc = frag_info.light_space_matrix[1] * pos;
      highp vec3 proj = lc.xyz / lc.w;
      highp vec2 uv = proj.xy * 0.5 + 0.5;
      if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0 &&
          proj.z >= 0.0 && proj.z <= 1.0) {
        found = true;
        found_uv = uv;
        found_z = proj.z;
        found_idx = 1;
      }
    }
    if (!found && count > 2) {
      highp vec4 lc = frag_info.light_space_matrix[2] * pos;
      highp vec3 proj = lc.xyz / lc.w;
      highp vec2 uv = proj.xy * 0.5 + 0.5;
      if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0 &&
          proj.z >= 0.0 && proj.z <= 1.0) {
        found = true;
        found_uv = uv;
        found_z = proj.z;
        found_idx = 2;
      }
    }
    if (!found && count > 3) {
      highp vec4 lc = frag_info.light_space_matrix[3] * pos;
      highp vec3 proj = lc.xyz / lc.w;
      highp vec2 uv = proj.xy * 0.5 + 0.5;
      if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0 &&
          proj.z >= 0.0 && proj.z <= 1.0) {
        found = true;
        found_uv = uv;
        found_z = proj.z;
        found_idx = 3;
      }
    }
#endif
    if (found) {
      highp float fc = float(found_idx + count);
      highp vec2 origin =
          vec2(mod(fc, columns), floor((fc + 0.5) / columns)) * extent;
      highp vec2 cuv = clamp(found_uv, vec2(frag_info.shadow_texel_size),
                       vec2(1.0 - frag_info.shadow_texel_size));
      highp vec4 trans =
          textureLod(shadow_map, AtlasUv(cuv, origin, extent), 0.0);
      if (found_z > trans.a + 1e-4) {
        result = trans.rgb;
      }
    }
  }
  return result;
}
#endif  // !FLUTTER_SCENE_NO_SHADOW_TRANSMISSION
#endif

// Fast procedural world-space cloud shadow mask (0 extra texture samplers).
// Projects world_pos along the directional light onto the XZ plane and blends
// a 3-octave value-noise cloud transmittance field using a highp integer hash.
highp float _CloudHash(highp vec2 p) {
  highp ivec2 ip = ivec2(floor(p));
  highp uvec2 u = uvec2(ip) * uvec2(1664525u, 1013904223u);
  u.x += u.y * 1664525u;
  u.y += u.x * 1664525u;
  u = u ^ (u >> 16u);
  u.x += u.y * 1664525u;
  highp uint h = u.x ^ (u.x >> 16u);
  return float(h & 0x00ffffffu) * (1.0 / 16777216.0);
}

highp float _CloudNoise(highp vec2 p) {
  highp vec2 i = floor(p);
  highp vec2 f = fract(p);
  highp vec2 u = f * f * (3.0 - 2.0 * f);
  highp float a = _CloudHash(i);
  highp float b = _CloudHash(i + vec2(1.0, 0.0));
  highp float c = _CloudHash(i + vec2(0.0, 1.0));
  highp float d = _CloudHash(i + vec2(1.0, 1.0));
  return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
}

float EvaluateDirectionalCloudShadow(highp vec3 world_pos) {
  float result = 1.0;
  float strength = clamp(frag_info.cloud_shadow_params.x, 0.0, 1.0);
  if (strength > 0.0) {
    vec3 ldir = normalize(frag_info.directional_light_direction.xyz);
    highp float inv_y = 1.0 / max(abs(ldir.y), 0.15);
    highp vec2 projected_xz = world_pos.xz - ldir.xz * (world_pos.y * inv_y);
    highp vec2 uv =
        projected_xz * frag_info.cloud_shadow_params.y +
        frag_info.cloud_shadow_offset.xy;
    float n = _CloudNoise(uv) * 0.55 +
              _CloudNoise(uv * 2.07 + vec2(13.1, 7.7)) * 0.30 +
              _CloudNoise(uv * 4.13 + vec2(5.3, 19.4)) * 0.15;
    float coverage = clamp(frag_info.cloud_shadow_params.z, 0.0, 1.0);
    float sharpness = clamp(frag_info.cloud_shadow_params.w, 0.05, 0.95);
    float threshold = 1.0 - coverage;
    float cloud = smoothstep(threshold - sharpness * 0.5,
                             threshold + sharpness * 0.5, n);
    result = mix(1.0, 1.0 - cloud, strength);
  }
  return result;
}


// A shadow catcher's no-shadow variant declares no punctual textures (its
// only punctual consumer is the spot loop the guard above removed), so the
// fetch helpers compile out with them.
#if !defined(FLUTTER_SCENE_SHADOW_CATCHER) || !defined(FLUTTER_SCENE_SKIP_SHADOWS)
// Reads column `col` (0..11) of light `light_index`'s row from the
// punctual_lights parameters texture (12 texels wide, punctual_dims.x rows
// tall). Fetched by computed UV rather than a dynamically-indexed uniform
// array, which stays portable across every compiled dialect.
highp vec4 FetchPunctualTexel(int light_index, int col) {
  highp vec2 uv = vec2((float(col) + 0.5) / 12.0,
                 (float(light_index) + 0.5) / frag_info.punctual_dims.x);
  return textureLod(punctual_lights, uv, 0.0);
}

// Reads the full texel of entry `j` in the light-index texture (`j` decomposed
// to a texel with the width/height in punctual_dims.yz). A froxel-table entry
// carries its records offset in .r and light count in .g; a record carries a
// light row in .r.
highp vec4 FetchPunctualEntry(int j) {
  highp float width = frag_info.punctual_dims.y;
  highp float fj = float(j);
  highp vec2 uv = vec2((mod(fj, width) + 0.5) / width,
                 (floor(fj / width) + 0.5) / frag_info.punctual_dims.z);
  return textureLod(punctual_index, uv, 0.0);
}

// Reads entry `j` of the per-object light-index buffer (or a froxel record),
// returning the light row it points at.
highp float FetchPunctualIndex(int j) { return FetchPunctualEntry(j).r; }

// The punctual-light slice this fragment shades, as (records offset, light
// count) into the punctual_index texture. In froxel mode (froxel_grid.z > 0)
// the slice comes from the fragment's froxel, derived from the camera basis
// (not gl_FragCoord, whose vertical origin differs across backends):
// view-space position via the camera axes, then tile mapping through the
// projection, then an exponential depth slice (offset by view_projection.w so
// an orthographic volume's near plane lands on the first slice). Otherwise it
// is the draw's per-object slice. Shared by the lighting framework and the
// shadow catcher so both walk the same lights.
highp vec2 PunctualLightSlice() {
  if (frag_info.punctual_dims.x < 0.5) {
    return vec2(0.0);
  }
  if (frag_info.froxel_grid.z > 0.5) {
    highp vec3 to_frag = v_position - frag_info.camera_position.xyz;
    highp vec3 view = vec3(dot(to_frag, frag_info.camera_right.xyz),
                           dot(to_frag, frag_info.camera_up.xyz),
                           dot(to_frag, frag_info.camera_forward.xyz));
    highp vec2 ndc = NdcFromViewPosition(
        vec3(view.xy, max(view.z, 1e-4)),
        max(vec2(frag_info.scene_inputs.w, frag_info.camera_forward.w), 1e-6),
        frag_info.view_projection.xyz);
    highp float ndc_x = ndc.x;
    highp float ndc_y = ndc.y;
    highp float view_z = max(view.z + frag_info.view_projection.w, 1e-4);
    highp float fnx = frag_info.froxel_grid.x;
    highp float fny = frag_info.froxel_grid.y;
    highp float fnz = frag_info.froxel_grid.z;
    highp float fx = clamp(floor((ndc_x * 0.5 + 0.5) * fnx), 0.0, fnx - 1.0);
    highp float fy = clamp(floor((0.5 - ndc_y * 0.5) * fny), 0.0, fny - 1.0);
    highp float fz = clamp(floor(log2(view_z) * frag_info.froxel_grid.w +
                           frag_info.punctual_dims.w),
                     0.0, fnz - 1.0);
    highp vec4 entry = FetchPunctualEntry(int((fz * fny + fy) * fnx + fx + 0.5));
    return vec2(entry.r, entry.g);
  }
  return vec2(frag_info.radiance_blend.w, frag_info.radiance_blend.z);
}

// Evaluates a spot light's projected procedural gobo/cookie mask using the
// spot projection matrix in cols 4..7 and cookie params in col 10
// (x = pattern, y = scale, z = rotation, w = strength). Zero extra samplers.
// Single-return so the surrounding punctual loop emits no inner return wrapper.
float EvaluateSpotCookie(int light_row, highp vec3 world_pos) {
  float result = 1.0;
  highp vec4 c = FetchPunctualTexel(light_row, 10);
  if (c.x >= 0.5 && c.w > 0.0) {
    highp mat4 m = mat4(
        FetchPunctualTexel(light_row, 4), FetchPunctualTexel(light_row, 5),
        FetchPunctualTexel(light_row, 6), FetchPunctualTexel(light_row, 7));
    highp vec4 clip = m * vec4(world_pos, 1.0);
    if (clip.w <= 0.0) {
      result = 0.0;
    } else {
      highp vec2 uv = (clip.xy / clip.w) * 0.5 + 0.5;
      if (uv.x < 0.0 || uv.x > 1.0 || uv.y < 0.0 || uv.y > 1.0) {
        result = 0.0;
      } else {
        vec2 centered = (uv - vec2(0.5)) * max(c.y, 0.01);
        float ca = cos(c.z);
        float sa = sin(c.z);
        vec2 p = vec2(centered.x * ca - centered.y * sa,
                      centered.x * sa + centered.y * ca) + vec2(0.5);
        float mask = 1.0;
        int pattern = int(c.x + 0.5);
        if (pattern == 1) {
          // Grid: square light panes separated by dark mullions.
          vec2 f = abs(fract(p * 4.0) - vec2(0.5));
          float bar =
              max(smoothstep(0.38, 0.42, f.x), smoothstep(0.38, 0.42, f.y));
          mask = 1.0 - bar;
        } else if (pattern == 2) {
          // Venetian blinds: parallel horizontal slats.
          float f = abs(fract(p.y * 8.0) - 0.5);
          mask = 1.0 - smoothstep(0.28, 0.34, f);
        } else if (pattern == 3) {
          // Concentric radial rings.
          float r = length(p - vec2(0.5)) * 10.0;
          mask = smoothstep(-0.1, 0.1, sin(r * 6.2831853));
        } else if (pattern == 4) {
          // Four-pane architectural window frame with outer border.
          vec2 edge = abs(p - vec2(0.5));
          float border = max(smoothstep(0.42, 0.45, edge.x),
                             smoothstep(0.42, 0.45, edge.y));
          float cross_bar = 1.0 - min(smoothstep(0.03, 0.05, edge.x),
                                      smoothstep(0.03, 0.05, edge.y));
          mask = (1.0 - border) * (1.0 - cross_bar);
        }
        result = mix(1.0, clamp(mask, 0.0, 1.0), clamp(c.w, 0.0, 1.0));
      }
    }
  }
  return result;
}
#endif  // punctual fetch helpers

#ifndef FLUTTER_SCENE_SKIP_SHADOWS
// Analytical receiver-plane depth gradient (dz/du, dz/dv) in spot-tile UV space
// for a perspective shadow matrix `m`, NDC point `proj`, and smooth geometric
// normal `n`. Keeps wide soft-shadow PCF kernels acne-free on tilted surfaces
// without screen-derivative triangle seams. Single-return so the surrounding
// punctual loop emits no nested do/break loop.
highp vec2 PerspectiveReceiverPlaneDepthSlope(highp mat4 m, highp vec3 proj,
                                              vec3 n) {
  highp vec2 slope = vec2(0.0);
  highp vec3 r0 = vec3(m[0][0], m[1][0], m[2][0]);
  highp vec3 r1 = vec3(m[0][1], m[1][1], m[2][1]);
  highp vec3 r2 = vec3(m[0][2], m[1][2], m[2][2]);
  highp vec3 r3 = vec3(m[0][3], m[1][3], m[2][3]);
  highp vec3 gu = 0.5 * (r0 - proj.x * r3);
  highp vec3 gv = 0.5 * (r1 - proj.y * r3);
  highp vec3 gz = r2 - proj.z * r3;
  highp float det = dot(cross(gu, gv), n);
  if (abs(det) > 1e-6) {
    slope = clamp(
        vec2(dot(cross(gz, gv), n), dot(cross(gu, gz), n)) / det,
        vec2(-2.0), vec2(2.0));
  }
  return slope;
}

// One shadow comparison tap for a spot: places the tile `uv` in the spot's
// atlas tile `rect` (top-left xy, extent zw, in atlas UV) and returns 1 lit / 0
// shadowed. `uv` is clamped to `bounds`, the tile's outermost texel centers,
// so the kernel never reads a neighbouring tile.
float SpotShadowTap(highp vec2 uv, highp vec2 offset, highp vec4 rect,
                    highp float receiver, highp vec2 slope, highp vec2 bounds) {
  highp vec2 cuv = clamp(uv + offset, bounds.x, bounds.y);
  highp float tap_receiver =
      min(receiver + clamp(dot(cuv - uv, slope), -0.002, 0.002), 1.0);
  highp vec2 atlas_uv = AtlasUv(cuv, rect.xy, rect.zw);
  return tap_receiver <= textureLod(shadow_map, atlas_uv, 0.0).r ? 1.0 : 0.0;
}

// 2x2 bilinear PCF tap inside a spot shadow atlas tile. Clamps both texel
// indices inside the tile so interpolation never bleeds across neighbours.
float SpotShadowTapBilinear(highp vec2 uv, highp vec2 offset, highp vec4 rect,
                            highp float texel_size, highp float receiver,
                            highp vec2 slope, highp vec2 bounds) {
  highp vec2 cuv = clamp(uv + offset, bounds.x, bounds.y);
  highp float tap_receiver =
      min(receiver + clamp(dot(cuv - uv, slope), -0.002, 0.002), 1.0);
  highp vec2 tile_tex = vec2(cuv.x, 1.0 - cuv.y) / texel_size - vec2(0.5);
  highp vec2 base = floor(tile_tex);
  highp vec2 f = tile_tex - base;
  highp vec2 max_idx = vec2(max(1.0 / texel_size - 1.0, 0.0));
  highp vec2 idx0 = clamp(base, vec2(0.0), max_idx);
  highp vec2 idx1 = clamp(base + vec2(1.0), vec2(0.0), max_idx);
  highp vec2 u0 = rect.xy + (idx0 + vec2(0.5)) * texel_size * rect.zw;
  highp vec2 u1 = rect.xy + (idx1 + vec2(0.5)) * texel_size * rect.zw;

  highp float d00 = textureLod(shadow_map, vec2(u0.x, u0.y), 0.0).r;
  highp float d10 = textureLod(shadow_map, vec2(u1.x, u0.y), 0.0).r;
  highp float d01 = textureLod(shadow_map, vec2(u0.x, u1.y), 0.0).r;
  highp float d11 = textureLod(shadow_map, vec2(u1.x, u1.y), 0.0).r;

  float s00 = tap_receiver <= d00 ? 1.0 : 0.0;
  float s10 = tap_receiver <= d10 ? 1.0 : 0.0;
  float s01 = tap_receiver <= d01 ? 1.0 : 0.0;
  float s11 = tap_receiver <= d11 ? 1.0 : 0.0;
  return mix(mix(s00, s10, f.x), mix(s01, s11, f.x), f.y);
}

// Spot-shadow visibility (1 lit .. 0 shadowed) for the shadow-casting spot in
// row `light_row`. Its world -> spot-clip matrix rides in the light's own
// params row (texels 4-7), its atlas tile in texel 8, and its depth bias,
// normal bias, softness, and inverse tile resolution in texel 9. A 5-tap probe
// settles interior pixels and estimates blocker distance for perspective
// contact-hardening PCSS; penumbra pixels run an 8-tap rotated bilinear Vogel
// disk with tightly clamped perspective receiver-plane depth slope bias.
//
// Single-return so the surrounding punctual loop emits no nested do/break
// loop.
float SampleSpotShadowScaled(int light_row, highp vec3 world_pos, vec3 normal,
                             float softness_scale) {
  float visibility = 1.0;
  highp mat4 m = mat4(
      FetchPunctualTexel(light_row, 4), FetchPunctualTexel(light_row, 5),
      FetchPunctualTexel(light_row, 6), FetchPunctualTexel(light_row, 7));
  highp vec4 rect = FetchPunctualTexel(light_row, 8);
  highp vec4 params = FetchPunctualTexel(light_row, 9);
  highp vec4 clip = m * vec4(world_pos + normal * params.y, 1.0);
  if (clip.w > 0.0) {
    highp vec3 proj = clip.xyz / clip.w;
    highp vec2 uv = proj.xy * 0.5 + 0.5;
    if (uv.x >= 0.0 && uv.x <= 1.0 && uv.y >= 0.0 && uv.y <= 1.0 &&
        proj.z >= 0.0 && proj.z <= 1.0) {
      highp float texel_size = params.w;
      highp float half_texel = 0.5 * texel_size;
      highp vec2 bounds = vec2(half_texel, 1.0 - half_texel);
      highp float receiver = proj.z - params.x;
      // Max penumbra radius in tile-UV (resolution-independent). softness 0 = hard.
      highp float max_radius = params.z * 0.004 * max(softness_scale, 0.0);
      if (max_radius <= 0.0) {
        visibility =
            SpotShadowTap(uv, vec2(0.0), rect, receiver, vec2(0.0), bounds);
      } else {
        highp vec2 slope = PerspectiveReceiverPlaneDepthSlope(m, proj, normal);
        // Per-fragment rotation breaks up kernel banding across wide penumbras.
        highp float noise = fract(
            52.9829189 *
            fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
        float base = noise * 6.28318530718;
        highp vec2 a = vec2(cos(base), sin(base)) * max_radius;
        // 5-tap blocker search + early-out probe at center and four perimeter points.
        highp float blocker_sum = 0.0;
        float blocker_count = 0.0;
        for (int i = 0; i < 5; i++) {
          highp vec2 ofs = vec2(0.0);
          if (i == 1) ofs = a;
          else if (i == 2) ofs = -a;
          else if (i == 3) ofs = vec2(-a.y, a.x);
          else if (i == 4) ofs = vec2(a.y, -a.x);
          highp vec2 cuv = clamp(uv + ofs, bounds.x, bounds.y);
          highp float plane_ofs = clamp(dot(cuv - uv, slope), -0.002, 0.002);
          highp float tap_receiver = min(receiver + plane_ofs, 1.0);
          highp float caster =
              textureLod(shadow_map, AtlasUv(cuv, rect.xy, rect.zw), 0.0).r;
          if (caster < tap_receiver && caster < 1.0) {
            blocker_sum += caster - plane_ofs;
            blocker_count += 1.0;
          }
        }
        if (blocker_count >= 0.5) {
          if (blocker_count > 4.5 && softness_scale <= 1.01) {
            visibility = 0.0;
          } else {
            // Exact perspective relative blocker separation (d_recv - d_block) / d_block
            // derived from the projection's z scale A = far / (far - near) = |m_row2|.
            highp float proj_a = length(vec3(m[0][2], m[1][2], m[2][2]));
            highp float mean_blocker = blocker_sum / blocker_count;
            highp float rel_sep =
                max(receiver - mean_blocker, 0.0) / max(proj_a - receiver, 1e-4);
            highp float radius =
                clamp(max_radius * rel_sep * 2.5, 0.75 * texel_size, max_radius);
            // 8-tap rotated bilinear Vogel disk for smooth, contact-hardened penumbras.
            float lit = 0.0;
            for (int i = 0; i < 8; i++) {
              float r = sqrt((float(i) + 0.5) / 8.0) * radius;
              float theta = float(i) * 2.39996323 + base;
              lit += SpotShadowTapBilinear(
                  uv, vec2(cos(theta), sin(theta)) * r, rect, texel_size,
                  receiver, slope, bounds);
            }
            visibility = lit * 0.125;
          }
        }
      }
    }
  }
  return visibility;
}

float SampleSpotShadow(int light_row, highp vec3 world_pos, vec3 normal) {
  return SampleSpotShadowScaled(light_row, world_pos, normal, 1.0);
}

// Number of ring taps around the center for the point-shadow PCF.
#define POINT_PCF_RING 8

// One shadow comparison tap for a point-light cube face: places the face-local
// `uv` in quadrant (`qx`, `qy`) of the atlas tile at `origin` with `extent`
// (faces render at half the tile edge, four to a tile; the placement mirrors
// ShadowPass) and returns 1 lit / 0 shadowed. `uv` is clamped a half
// face-texel inside the quadrant so the kernel never reads a neighbouring
// face.
float PointShadowTap(highp vec2 uv, highp vec2 origin, highp vec2 extent,
                     highp float qx, highp float qy, highp float half_texel,
                     highp float receiver) {
  highp vec2 cuv = clamp(uv, vec2(half_texel), vec2(1.0 - half_texel));
  highp vec2 tile_uv = vec2(qx, 1.0 - qy) * 0.5 + cuv * 0.5;
  highp vec2 atlas_uv = AtlasUv(tile_uv, origin, extent);
  return receiver <= textureLod(shadow_map, atlas_uv, 0.0).r ? 1.0 : 0.0;
}

// Point-shadow visibility (1 lit .. 0 shadowed) for the shadow-casting point
// light in row `light_row`. The six 90-degree cube faces pack as 2x2
// quadrants across two atlas tiles; the face is picked by the dominant axis of
// the light-to-fragment vector and its projection is reconstructed
// analytically, in lockstep with the per-face basis in
// PointLight.pointShadowFaceViewProjection. Texel 4 of the light's row
// carries the depth mapping (window depth = x - y / faceDepth), normal bias,
// and softness; texel 5 the depth bias and inverse face resolution; texel 8
// the two tiles' top-left corners and texel 9 their extent, in atlas UV.
// Single-return so the surrounding punctual loop emits no inner return wrapper.
float SamplePointShadow(int light_row, highp vec3 world_pos, vec3 normal) {
  float visibility = 1.0;
  highp vec4 p4 = FetchPunctualTexel(light_row, 4);
  highp vec4 p5 = FetchPunctualTexel(light_row, 5);
  highp vec3 v = world_pos + normal * p4.z - FetchPunctualTexel(light_row, 0).xyz;
  highp vec3 a = abs(v);
  // Faces 0..5 = +X, -X, +Y, -Y, +Z, -Z. local.xy is the face plane
  // (right/up), local.z the face depth.
  float face;
  highp vec3 local;
  if (a.x >= a.y && a.x >= a.z) {
    face = v.x >= 0.0 ? 0.0 : 1.0;
    local = v.x >= 0.0 ? vec3(v.z, v.y, v.x) : vec3(-v.z, v.y, -v.x);
  } else if (a.y >= a.z) {
    face = v.y >= 0.0 ? 2.0 : 3.0;
    local = v.y >= 0.0 ? vec3(v.x, v.z, v.y) : vec3(-v.x, v.z, -v.y);
  } else {
    face = v.z >= 0.0 ? 4.0 : 5.0;
    local = v.z >= 0.0 ? vec3(-v.x, v.y, v.z) : vec3(v.x, v.y, -v.z);
  }
  if (local.z > 0.0) {
    highp vec2 uv = (local.xy / local.z) * 0.5 + 0.5;
    highp float receiver = p4.x - p4.y / local.z - p5.x;
    // Outside the face's depth window (closer than near, past far) reads lit;
    // the range window already attenuates the far side.
    if (receiver >= 0.0 && receiver <= 1.0) {
      highp vec4 origins = FetchPunctualTexel(light_row, 8);
      highp vec2 extent = FetchPunctualTexel(light_row, 9).xy;
      highp vec2 origin = face >= 4.0 ? origins.zw : origins.xy;
      highp float q = face >= 4.0 ? face - 4.0 : face;
      highp float qx = mod(q, 2.0);
      highp float qy = floor(q * 0.5);
      highp float half_texel = p5.y * 0.5;
      // Penumbra radius in face-UV (resolution-independent). softness 0 = hard.
      highp float radius = p4.w * 0.004;

      float lit =
          PointShadowTap(uv, origin, extent, qx, qy, half_texel, receiver);
      // A per-fragment rotation hides the ring pattern as a smooth edge.
      highp float noise = fract(
          52.9829189 *
          fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
      float base = noise * 6.28318530718;
      for (int i = 0; i < POINT_PCF_RING; i++) {
        float angle = base + float(i) * (6.28318530718 / float(POINT_PCF_RING));
        lit += PointShadowTap(uv + vec2(cos(angle), sin(angle)) * radius,
                              origin, extent, qx, qy, half_texel, receiver);
      }
      visibility = lit / float(POINT_PCF_RING + 1);
    }
  }
  return visibility;
}
#endif
