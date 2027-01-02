#ifndef TERRAIN_SURFACE_GLSL_
#define TERRAIN_SURFACE_GLSL_

// The terrain surface, layers splatted over a region's control map.
//
// The four control texels around a fragment each name a base and an overlay
// layer (or defer to the slope rule). Their weights gather into the fragment's
// strongest four layers, and only those are sampled, so ground of one layer
// costs one layer. The lighting normal starts from the region's normal map,
// so shading holds still as the geometry changes level of detail.
//
// Define TERRAIN_HOLES before including to cut painted holes.

#include <surface_gradient.glsl>
#include <triplanar.glsl>

const int kTerrainMaxLayers = 32;

uniform TerrainInfo {
  // xy: the layer's cell in the atlas. z: repeats per unit. w: 1 when the
  // layer has textures.
  highp vec4 layer_tile[kTerrainMaxLayers];
  // rgb: linear color. a: 1 when the layer projects onto walls.
  vec4 layer_color[kTerrainMaxLayers];
  // x: roughness. y: metallic. z: normal scale.
  vec4 layer_surface[kTerrainMaxLayers];
  // xy: reciprocal atlas size. z: texels across a tile. w: gutter texels.
  highp vec4 atlas;
  // xy: size of the atlas's level 0. z: last level. w: height blend strength.
  highp vec4 atlas_levels;
  // x: slope cosine where the steep layer starts. y: where it has taken over.
  // z: flat layer id. w: steep layer id.
  vec4 autoshader;
  // xy: region origin, terrain-local. z: region size. w: samples per side.
  highp vec4 region;
}
terrain_info;

// Bytes: r base layer, g overlay layer, b overlay weight, a flags.
vec4 FetchTerrainControl(ivec2 coord) {
  int edge = int(terrain_info.region.w) - 1;
  ivec2 clamped = clamp(coord, ivec2(0), ivec2(edge));
  return floor(texelFetch(terrain_control, clamped, 0) * 255.0 + 0.5);
}

float TerrainFlag(vec4 control, float bit) {
  return mod(floor(control.a / bit), 2.0);
}

void AddTerrainLayer(inout vec4 ids, inout vec4 weights, float id,
                     float weight) {
  if (weight > 0.0) {
    vec4 same = vec4(equal(ids, vec4(id)));
    if (dot(same, vec4(1.0)) < 0.5) {
      // The first free slot. A fifth layer in one neighborhood is dropped.
      vec4 open = vec4(lessThan(ids, vec4(-0.5)));
      same = open.x > 0.5   ? vec4(1.0, 0.0, 0.0, 0.0)
             : open.y > 0.5 ? vec4(0.0, 1.0, 0.0, 0.0)
             : open.z > 0.5 ? vec4(0.0, 0.0, 1.0, 0.0)
             : open.w > 0.5 ? vec4(0.0, 0.0, 0.0, 1.0)
                            : vec4(0.0);
      ids = mix(ids, vec4(id), same);
    }
    weights += same * weight;
  }
}

void AddTerrainControl(inout vec4 ids, inout vec4 weights, vec4 control,
                       float steep, float weight) {
  float base = control.r;
  float overlay = control.g;
  float blend = control.b / 255.0;
  if (TerrainFlag(control, 2.0) > 0.5) {
    base = terrain_info.autoshader.z;
    overlay = terrain_info.autoshader.w;
    blend = steep;
  }
  AddTerrainLayer(ids, weights, base, weight * (1.0 - blend));
  AddTerrainLayer(ids, weights, overlay, weight * blend);
}

// Where `tile_uv` (0..1) of a cell lands in the atlas at `level`. Level 0
// fills the left of the texture and the rest stack down its right side, so a
// single-level texture carries the chain on every backend.
highp vec2 TerrainAtlasUv(highp vec2 cell, highp vec2 tile_uv,
                          highp float level) {
  highp float scale = exp2(-level);
  highp float tile = terrain_info.atlas.z * scale;
  highp float gutter = terrain_info.atlas.w * scale;
  highp vec2 origin =
      level < 0.5
          ? vec2(0.0)
          : vec2(terrain_info.atlas_levels.x,
                 terrain_info.atlas_levels.y * (1.0 - 2.0 * scale));
  highp vec2 texel =
      origin + cell * (tile + 2.0 * gutter) + gutter + tile_uv * tile;
  return texel * terrain_info.atlas.xy;
}

// One planar sample of a layer's tile. albedo: sRGB color, height in a.
// detail: tangent normal xy, roughness, occlusion.
void SampleTerrainTile(highp vec2 cell, highp vec2 uv, float lod,
                       out vec4 albedo, out vec4 detail) {
  highp vec2 tile_uv = fract(uv);
  float level = floor(lod);
  float between = lod - level;
  highp vec2 fine = TerrainAtlasUv(cell, tile_uv, level);
  albedo = textureLod(terrain_albedo, fine, 0.0);
  detail = textureLod(terrain_detail, fine, 0.0);
  if (between > 0.01) {
    highp vec2 coarse = TerrainAtlasUv(cell, tile_uv, level + 1.0);
    albedo = mix(albedo, textureLod(terrain_albedo, coarse, 0.0), between);
    detail = mix(detail, textureLod(terrain_detail, coarse, 0.0), between);
  }
}

// The atlas level a projection moving `du` and `dv` a pixel needs at one tile
// per unit, between the sharp and the blurry axis at a grazing view.
highp float TerrainPlaneLod(highp vec2 du, highp vec2 dv) {
  highp float texels = terrain_info.atlas.z;
  highp float rho = 0.5 * (dot(du, du) + dot(dv, dv)) * texels * texels;
  return 0.5 * log2(max(rho, 1e-12));
}

vec3 DecodeTerrainNormal(vec4 detail) {
  vec2 xy = detail.rg * 2.0 - 1.0;
  return vec3(xy, sqrt(max(1.0 - dot(xy, xy), 0.04)));
}

void TerrainSurface(inout MaterialInputs material) {
  highp vec3 local = vec3(v_texture_coords.x, v_texture_coords_1.x,
                          v_texture_coords.y);
  // Taken here, outside any branch.
  highp vec3 ddx = dFdx(local);
  highp vec3 ddy = dFdy(local);

  highp vec2 region_uv = clamp(
      (local.xz - terrain_info.region.xy) / terrain_info.region.z, 0.0, 1.0);
  highp vec2 texel = region_uv * (terrain_info.region.w - 1.0);
  ivec2 corner = ivec2(floor(texel));
  vec2 f = vec2(texel - vec2(corner));
  vec4 c00 = FetchTerrainControl(corner);
  vec4 c10 = FetchTerrainControl(corner + ivec2(1, 0));
  vec4 c01 = FetchTerrainControl(corner + ivec2(0, 1));
  vec4 c11 = FetchTerrainControl(corner + ivec2(1, 1));

#ifdef TERRAIN_HOLES
  float hole = mix(mix(TerrainFlag(c00, 1.0), TerrainFlag(c10, 1.0), f.x),
                   mix(TerrainFlag(c01, 1.0), TerrainFlag(c11, 1.0), f.x), f.y);
  // A pixel-wide edge where the interpolated hole crosses half.
  float alpha = clamp((0.5 - hole) / max(fwidth(hole), 1e-3) + 0.5, 0.0, 1.0);
#else
  float alpha = 1.0;
#endif

  // The normal map's texels sit on the samples, so its edge texels' centers
  // are the region's edges.
  highp vec2 normal_uv = (texel + 0.5) / terrain_info.region.w;
  vec3 normal =
      normalize(textureLod(terrain_normal, normal_uv, 0.0).rgb * 2.0 - 1.0);

  float steep = 1.0 - smoothstep(terrain_info.autoshader.y,
                                 terrain_info.autoshader.x, normal.y);
  vec4 ids = vec4(-1.0);
  vec4 weights = vec4(0.0);
  AddTerrainControl(ids, weights, c00, steep, (1.0 - f.x) * (1.0 - f.y));
  AddTerrainControl(ids, weights, c10, steep, f.x * (1.0 - f.y));
  AddTerrainControl(ids, weights, c01, steep, (1.0 - f.x) * f.y);
  AddTerrainControl(ids, weights, c11, steep, f.x * f.y);

  // Wall projection weights, sharpened and with slivers dropped so most
  // ground samples one plane.
  vec3 planes = normal * normal;
  planes *= planes;
  planes /= planes.x + planes.y + planes.z;
  planes = max(planes - 0.1, 0.0);
  planes /= planes.x + planes.y + planes.z;
  vec3 facing = vec3(normal.x >= 0.0 ? 1.0 : -1.0, 1.0,
                     normal.z >= 0.0 ? 1.0 : -1.0);
  highp vec3 plane_lods = vec3(TerrainPlaneLod(ddx.zy, ddy.zy),
                               TerrainPlaneLod(ddx.xz, ddy.xz),
                               TerrainPlaneLod(ddx.xy, ddy.xy));

  vec3 color = vec3(0.0);
  vec3 gradient = vec3(0.0);
  float roughness = 0.0;
  float metallic = 0.0;
  float occlusion = 0.0;
  float total = 0.0;
  for (int i = 0; i < 4; i++) {
    if (weights[i] > 0.002) {
      int layer = int(ids[i] + 0.5);
      highp vec4 tile = terrain_info.layer_tile[layer];
      vec4 tint = terrain_info.layer_color[layer];
      vec4 surface = terrain_info.layer_surface[layer];
      vec3 layer_color = tint.rgb;
      vec3 layer_gradient = vec3(0.0);
      float layer_roughness = surface.x;
      float layer_occlusion = 1.0;
      float height = 0.5;
      if (tile.w > 0.5) {
        vec3 use = tint.a > 0.5 ? planes : vec3(0.0, 1.0, 0.0);
        highp vec3 p = local * tile.z;
        vec4 albedo = vec4(0.0);
        vec4 detail = vec4(0.0);
        vec3 normal_x = vec3(0.0, 0.0, 1.0);
        vec3 normal_y = vec3(0.0, 0.0, 1.0);
        vec3 normal_z = vec3(0.0, 0.0, 1.0);
        highp float tiling_lod = log2(max(tile.z, 1e-6));
        // One call site, since every call inlines and some drivers take
        // minutes over the copies.
        for (int plane = 0; plane < 3; plane++) {
          if (use[plane] > 0.0) {
            highp vec2 uv = plane == 0   ? TriplanarPlaneX(p, facing)
                            : plane == 1 ? TriplanarPlaneY(p, facing)
                                         : TriplanarPlaneZ(p, facing);
            float lod = clamp(plane_lods[plane] + tiling_lod, 0.0,
                              terrain_info.atlas_levels.z);
            vec4 plane_albedo;
            vec4 plane_detail;
            SampleTerrainTile(tile.xy, uv, lod, plane_albedo, plane_detail);
            albedo += plane_albedo * use[plane];
            detail += plane_detail * use[plane];
            vec3 plane_normal = DecodeTerrainNormal(plane_detail);
            if (plane == 0) {
              normal_x = plane_normal;
            } else if (plane == 1) {
              normal_y = plane_normal;
            } else {
              normal_z = plane_normal;
            }
          }
        }
        layer_color *= SRGBToLinear(albedo.rgb);
        layer_gradient = SurfaceGradientFromTriplanar(normal, normal_x,
                                                      normal_y, normal_z, use) *
                         surface.z;
        layer_roughness *= detail.b;
        layer_occlusion = detail.a;
        height = albedo.a;
      }
      // Tall texels win the blend, so stones stand out of the dirt between
      // them in place of a cross-fade.
      float share =
          weights[i] * exp2(terrain_info.atlas_levels.w * (height - 0.5));
      color += layer_color * share;
      gradient += layer_gradient * share;
      roughness += layer_roughness * share;
      metallic += surface.y * share;
      occlusion += layer_occlusion * share;
      total += share;
    }
  }
  float norm = 1.0 / max(total, 1e-4);

  vec3 local_normal = ResolveSurfaceGradient(normal, gradient * norm, 1.0);
  vec3 axis_x = normalize(v_tangent.xyz);
  vec3 axis_y = normalize(v_color.xyz);
  vec3 axis_z = cross(axis_x, axis_y);
  material.base_color = vec4(color * norm, alpha);
  material.normal = normalize(axis_x * local_normal.x +
                              axis_y * local_normal.y +
                              axis_z * local_normal.z);
  material.roughness = clamp(roughness * norm, kMinRoughness, 1.0);
  material.metallic = clamp(metallic * norm, 0.0, 1.0);
  material.occlusion = clamp(occlusion * norm, 0.0, 1.0);
}

#endif  // TERRAIN_SURFACE_GLSL_
