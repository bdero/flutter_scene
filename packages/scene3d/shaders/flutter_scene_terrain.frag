// Terrain fragment shader, splatted over the region control map.
//
// Every fragment decodes the four control texels around it, resolves each
// texel's base/overlay layer pair (or the autoshader's slope-driven pair),
// samples the layer atlas for both, and hand-bilinears the four results.
// Layer count is bounded only by the palette (32), at constant cost.
//
// The lighting normal comes from the region's precomputed normal map, so
// shading is invariant across geometry LOD levels.

#include <material_varyings.glsl>
#include <normals.glsl>
#include <pbr.glsl>
#include <texture.glsl>
#include <material_engine_lighting.glsl>
#include <material_inputs.glsl>
#include <material_lighting.glsl>
#include <lod_fade.glsl>

// Region-resolution data maps. Control texels pack byte fields (base layer,
// overlay layer, blend, flags), so the sampler is fetched, never filtered.
uniform highp sampler2D control_texture;
uniform sampler2D terrain_normal_texture;

// The palette's albedo tiles packed into one atlas.
uniform sampler2D albedo_atlas;

uniform TerrainLayers {
  // Per-layer atlas rect: xy origin, zw size, in atlas UV.
  vec4 layer_uv[32];
  // Per-layer parameters: x tiling (repeats per world unit), y roughness,
  // z metallic, w reserved.
  vec4 layer_params[32];
  // Autoshader rule: x slope cosine where the steep layer starts blending
  // in, y slope cosine where it fully wins, z flat layer id, w steep layer
  // id.
  vec4 autoshader_params;
  // x: region resolution in samples. y: highest safe atlas mip (from the
  // tile padding). zw: reserved.
  vec4 terrain_dims;
}
terrain_layers;

// Control flag bits, matching the CPU-side GPU packing (terrain_gpu.dart).
const float kHoleBit = 1.0;
const float kAutoshaderBit = 2.0;

vec4 FetchControl(ivec2 coord) {
  int edge = int(terrain_layers.terrain_dims.x) - 1;
  ivec2 clamped = clamp(coord, ivec2(0), ivec2(edge));
  // Bytes: r base layer, g overlay layer, b blend, a flags.
  return floor(texelFetch(control_texture, clamped, 0) * 255.0 + 0.5);
}

// The atlas mip for a layer sample, computed from the continuous world-plane
// coordinate so the fract() wrap inside the tile cannot spike the
// derivative, then clamped to what the tile gutters can absorb.
float AtlasLod(vec2 world_xz, float tiling, vec2 tile_texels) {
  vec2 texel_coord = world_xz * tiling * tile_texels;
  vec2 dx = dFdx(texel_coord);
  vec2 dy = dFdy(texel_coord);
  float rho = max(dot(dx, dx), dot(dy, dy));
  float lod = 0.5 * log2(max(rho, 1e-8));
  return clamp(lod, 0.0, terrain_layers.terrain_dims.y);
}

vec3 SampleLayerAlbedo(int layer, vec2 world_xz, vec2 atlas_size) {
  vec4 rect = terrain_layers.layer_uv[layer];
  float tiling = terrain_layers.layer_params[layer].x;
  vec2 tile_uv = fract(world_xz * tiling);
  vec2 uv = rect.xy + tile_uv * rect.zw;
  float lod = AtlasLod(world_xz, tiling, rect.zw * atlas_size);
  return SRGBToLinear(textureLod(albedo_atlas, uv, lod).rgb);
}

// One control texel's surface: albedo, roughness, metallic.
void EvaluateControlTexel(
    vec4 control, vec2 world_xz, vec2 atlas_size, float slope_cos,
    out vec3 albedo, out float roughness, out float metallic) {
  int base = int(control.r);
  int overlay = int(control.g);
  float blend = control.b / 255.0;
  float flags = control.a;
  // The autoshader picks the layers from slope where the texel opts in.
  if (mod(floor(flags / kAutoshaderBit), 2.0) > 0.5) {
    base = int(terrain_layers.autoshader_params.z);
    overlay = int(terrain_layers.autoshader_params.w);
    blend = 1.0 - smoothstep(terrain_layers.autoshader_params.y,
                             terrain_layers.autoshader_params.x, slope_cos);
  }
  vec3 base_albedo = SampleLayerAlbedo(base, world_xz, atlas_size);
  vec3 overlay_albedo = SampleLayerAlbedo(overlay, world_xz, atlas_size);
  albedo = mix(base_albedo, overlay_albedo, blend);
  vec4 base_params = terrain_layers.layer_params[base];
  vec4 overlay_params = terrain_layers.layer_params[overlay];
  roughness = mix(base_params.y, overlay_params.y, blend);
  metallic = mix(base_params.z, overlay_params.z, blend);
}

float HoleWeight(vec4 control) {
  return mod(floor(control.a / kHoleBit), 2.0);
}

void Surface(inout MaterialInputs material) {
  vec2 region_uv = v_texture_coords;
  vec2 world_xz = v_texture_coords_1;
  float edge = terrain_layers.terrain_dims.x - 1.0;
  vec2 atlas_size = vec2(textureSize(albedo_atlas, 0));

  // The four control texels around this fragment and their bilinear weights.
  vec2 texel_pos = region_uv * edge;
  ivec2 base_coord = ivec2(floor(texel_pos));
  vec2 f = fract(texel_pos);
  vec4 c00 = FetchControl(base_coord);
  vec4 c10 = FetchControl(base_coord + ivec2(1, 0));
  vec4 c01 = FetchControl(base_coord + ivec2(0, 1));
  vec4 c11 = FetchControl(base_coord + ivec2(1, 1));

  // Holes discard where the interpolated hole weight crosses half.
  // TODO(terrain-hole-variant): split a no-hole shader variant so hole-free
  // terrain keeps early-Z.
  float hole =
      mix(mix(HoleWeight(c00), HoleWeight(c10), f.x),
          mix(HoleWeight(c01), HoleWeight(c11), f.x), f.y);
  if (hole > 0.5) {
    discard;
  }

  // The macro normal, LOD-invariant lighting for the whole terrain.
  vec3 normal = normalize(
      texture(terrain_normal_texture, region_uv).rgb * 2.0 - 1.0);
  float slope_cos = normal.y;

  vec3 albedo00, albedo10, albedo01, albedo11;
  float rough00, rough10, rough01, rough11;
  float metal00, metal10, metal01, metal11;
  EvaluateControlTexel(c00, world_xz, atlas_size, slope_cos, albedo00,
                       rough00, metal00);
  EvaluateControlTexel(c10, world_xz, atlas_size, slope_cos, albedo10,
                       rough10, metal10);
  EvaluateControlTexel(c01, world_xz, atlas_size, slope_cos, albedo01,
                       rough01, metal01);
  EvaluateControlTexel(c11, world_xz, atlas_size, slope_cos, albedo11,
                       rough11, metal11);

  vec3 albedo = mix(mix(albedo00, albedo10, f.x),
                    mix(albedo01, albedo11, f.x), f.y);
  float roughness = mix(mix(rough00, rough10, f.x),
                        mix(rough01, rough11, f.x), f.y);
  float metallic = mix(mix(metal00, metal10, f.x),
                       mix(metal01, metal11, f.x), f.y);

  material.base_color = vec4(albedo, 1.0);
  // The normal map stores terrain-local normals. A rotated or scaled
  // terrain node would need the normal transformed here.
  // TODO(terrain-node-rotation): pass the model rotation once non-upright
  // terrain nodes matter.
  material.normal = normal;
  material.roughness = clamp(roughness, kMinRoughness, 1.0);
  material.metallic = clamp(metallic, 0.0, 1.0);
  material.occlusion = 1.0;
  material.emissive = vec3(0.0);
  PrepareMaterial(material);
}

void main() {
  MaterialInputs material = InitMaterialInputs();
  Surface(material);
  frag_color = EvaluateLighting(material) * LodFadeOpacity(frag_info.fade);
}
