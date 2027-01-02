/// The terrain surface material, one per region, sharing a palette.
library;

import 'dart:typed_data';

import 'package:vector_math/vector_math.dart' show Matrix4, Vector3;

import 'package:scene_core/src/fmat/fmat_definition.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/generated_assets/material_features.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/fmat_material.dart';
import 'package:scene_3d/src/material/parallax_shaders.dart'
    show materialFeatureCompiledOut;
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/shader_variants/engine_sources.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/terrain/terrain_data.dart';
import 'package:scene_3d/src/terrain/terrain_gpu.dart';
import 'package:scene_3d/src/terrain/terrain_palette.dart';

/// Shades one terrain region with the palette's layers.
class TerrainMaterial extends FmatMaterial {
  /// The material for ground without holes, which keeps early depth
  /// rejection, or with them when [holes] is set.
  TerrainMaterial({
    required this.palette,
    required this.maps,
    required this.region,
    required this.regionSize,
    required this.holes,
  }) : super(holes ? _cutout : _solid) {
    parameters
      ..setTexture('terrain_control', maps.controlTexture, sampler: _nearest)
      ..setTexture('terrain_normal', maps.normalTexture, sampler: _linear);
    syncTextures();
  }

  // One definition per source, written out so the build can plan each.
  static final FmatDefinition<FmatFeature> _solid = FmatMaterial.define(
    const FmatSource<FmatFeature>(terrainSourcePath),
  );
  static final FmatDefinition<FmatFeature> _cutout = FmatMaterial.define(
    const FmatSource<FmatFeature>(terrainCutoutSourcePath),
  );

  /// Loads the terrain shaders, or does nothing in a build without them.
  static Future<void> preload() async {
    await loadBaseShaderLibrary();
    if (materialFeatureCompiledOut(MaterialFeature.terrain)) return;
    await Future.wait([FmatMaterial.load(_solid), FmatMaterial.load(_cutout)]);
  }

  /// The layers, shared across the terrain.
  final TerrainPalette palette;

  /// The region's textures.
  final TerrainRegionGpu maps;

  /// The region this shades.
  final TerrainRegion region;

  /// The region's extent.
  final double regionSize;

  /// Whether this cuts painted holes.
  final bool holes;

  TerrainTexturePair? _bound;

  /// Points the layer samplers at the palette's current textures.
  void syncTextures() {
    final textures = palette.textures;
    final bound = _bound;
    if (bound != null &&
        identical(bound.$1, textures.albedo) &&
        identical(bound.$2, textures.detail)) {
      return;
    }
    _bound = (textures.albedo, textures.detail);
    parameters
      ..setTexture('terrain_albedo', textures.albedo, sampler: _linear)
      ..setTexture('terrain_detail', textures.detail, sampler: _linear);
  }

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    _bindInfo(pass, fragmentShaderForLighting(lighting), transientsBuffer);
  }

  @override
  void bindDepthSurface(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer, {
    required Vector3 cameraPosition,
    required Vector3 cameraForward,
    bool orthographic = false,
    Matrix4? viewProjection,
  }) {
    super.bindDepthSurface(
      pass,
      shader,
      transientsBuffer,
      cameraPosition: cameraPosition,
      cameraForward: cameraForward,
      orthographic: orthographic,
      viewProjection: viewProjection,
    );
    _bindInfo(pass, shader, transientsBuffer);
  }

  void _bindInfo(
    gpu.RenderPass pass,
    gpu.Shader shader,
    TransientWriter transientsBuffer,
  ) {
    final info = palette.info;
    const o = TerrainPalette.regionInfoOffset;
    info[o] = region.coord.x * regionSize;
    info[o + 1] = region.coord.z * regionSize;
    info[o + 2] = regionSize;
    info[o + 3] = region.resolution.toDouble();
    pass.bindUniform(
      shader.cachedUniformSlot('TerrainInfo'),
      transientsBuffer.emplace(ByteData.sublistView(info)),
    );
  }

  static final gpu.SamplerOptions _nearest = gpu.SamplerOptions(
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );
  static final gpu.SamplerOptions _linear = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );
}

/// The layer textures a material last bound.
typedef TerrainTexturePair = (gpu.Texture albedo, gpu.Texture detail);
