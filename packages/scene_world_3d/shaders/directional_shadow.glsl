// Directional shadow lookups that need no material, shared by the lit shaders
// (material_shadow_sampling.glsl) and the occlusion pass's screen-space sun
// shadow (flutter_scene_ssao.frag).
//
// Requires, declared before this file is included: the `shadow_map` sampler
// and SHADOW_TEXEL_SIZE, one shadow texel in a cascade tile's UV space.

#ifndef DIRECTIONAL_SHADOW_GLSL_
#define DIRECTIONAL_SHADOW_GLSL_

// Places a tile UV (v up, as `ndc * 0.5 + 0.5`) in the atlas tile whose
// top-left corner is `origin` and extent `extent`, both in atlas UV. The atlas
// is a render-to-texture target stored top-down, so a top-down texture's top
// row is v=0 and V flips. This is intrinsic to the top-down storage (not a
// backend Y-flip workaround), so it is unconditional.
highp vec2 AtlasUv(highp vec2 tile_uv, highp vec2 origin, highp vec2 extent) {
  return origin + vec2(tile_uv.x, 1.0 - tile_uv.y) * extent;
}

// One rotated PCF tap into a cascade's atlas tile. `p` is in filter radii, and
// `ca` and `sa` are the rotation's cosine and sine.
float ShadowTap(vec2 p, float ca, float sa, highp float radius, highp vec2 uv,
                highp vec2 origin, highp vec2 extent,
                highp float receiver_depth,
                highp vec2 receiver_plane_slope) {
  highp vec2 offset = vec2(p.x * ca - p.y * sa, p.x * sa + p.y * ca) * radius;
  // Keep samples a texel inside this cascade's tile. This also protects the
  // boundary if a custom backend applies filtering to the atlas.
  highp vec2 cuv = clamp(uv + offset, vec2(SHADOW_TEXEL_SIZE),
                   vec2(1.0 - SHADOW_TEXEL_SIZE));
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
  highp vec2 cuv = clamp(uv + offset, vec2(SHADOW_TEXEL_SIZE),
                   vec2(1.0 - SHADOW_TEXEL_SIZE));
  highp float tap_receiver = min(
      receiver_depth +
          clamp(dot(cuv - uv, receiver_plane_slope), -0.02, 0.02),
      1.0);
  // Texel coordinates within the tile, top-down like the atlas.
  highp vec2 tile_tex =
      vec2(cuv.x, 1.0 - cuv.y) / SHADOW_TEXEL_SIZE - vec2(0.5);
  highp vec2 base = floor(tile_tex);
  highp vec2 f = tile_tex - base;
  highp vec2 cuv00 = (base + vec2(0.5)) * SHADOW_TEXEL_SIZE;
  highp vec2 atlas_uv00 = origin + cuv00 * extent;
  highp vec2 step_uv = SHADOW_TEXEL_SIZE * extent;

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
// `to_light` is the unit direction toward the light.
highp vec3 OffsetShadowReceiver(highp vec3 world_pos, vec3 n, vec3 to_light,
                                highp float normal_bias) {
  float ndotl = clamp(dot(n, to_light), 0.0, 1.0);
  float sin_theta = sqrt(max(1.0 - ndotl * ndotl, 0.0));
  return world_pos + n * (normal_bias * (0.5 + 0.5 * sin_theta));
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

#endif  // DIRECTIONAL_SHADOW_GLSL_
