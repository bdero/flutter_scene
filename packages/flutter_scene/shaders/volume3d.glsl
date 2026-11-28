// Portable 3D volume trilinear sampling helpers for backends where native
// sampler3D is unavailable. Samples a volume packed into a sampler2DArray
// (one Z slice per layer) or a 2D tiled atlas (cols x rows of Z slices).

#ifndef FLUTTER_SCENE_VOLUME3D_GLSL
#define FLUTTER_SCENE_VOLUME3D_GLSL

/// Trilinearly samples a 3D volume stored in a sampler2DArray of [depth] slices.
/// [uvw] is normalized in [0, 1]^3.
vec4 SampleVolume2DArray(sampler2DArray volume, vec3 uvw, float depth) {
  float z = clamp(uvw.z, 0.0, 1.0) * max(depth - 1.0, 0.0);
  float z0 = floor(z);
  float z1 = min(z0 + 1.0, max(depth - 1.0, 0.0));
  float f = z - z0;
  vec4 s0 = texture(volume, vec3(uvw.xy, z0));
  vec4 s1 = texture(volume, vec3(uvw.xy, z1));
  return mix(s0, s1, f);
}

/// Trilinearly samples a 3D volume tiled in a 2D atlas of [tilesX] columns by
/// [tilesY] rows holding [depth] slices total. [uvw] is normalized in [0, 1]^3.
vec4 SampleVolumeAtlas(
    sampler2D atlas,
    vec3 uvw,
    float depth,
    float tilesX,
    float tilesY) {
  float maxSlice = max(depth - 1.0, 0.0);
  float z = clamp(uvw.z, 0.0, 1.0) * maxSlice;
  float z0 = floor(z);
  float z1 = min(z0 + 1.0, maxSlice);
  float f = z - z0;

  vec2 invGrid = vec2(1.0 / max(tilesX, 1.0), 1.0 / max(tilesY, 1.0));
  vec2 uv = clamp(uvw.xy, vec2(0.0), vec2(1.0));

  vec2 tile0 = vec2(mod(z0, tilesX), floor(z0 / tilesX));
  vec2 tile1 = vec2(mod(z1, tilesX), floor(z1 / tilesX));

  vec4 s0 = texture(atlas, (tile0 + uv) * invGrid);
  vec4 s1 = texture(atlas, (tile1 + uv) * invGrid);
  return mix(s0, s1, f);
}

#endif
