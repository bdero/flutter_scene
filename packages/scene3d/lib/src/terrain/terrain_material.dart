/// The terrain surface material, one per region, sharing a palette.
///
/// A sibling of the engine's lit material family rather than a `.fmat`; the
/// lit framework's engine samplers leave no room for a material's own set,
/// so terrain replaces the standard material's texture slots with its
/// control map, normal map, and layer atlas and stays inside the same
/// fragment budget.
library;

import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/material/engine_lighting.dart';
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/terrain/terrain_gpu.dart';
import 'package:scene3d/src/terrain/terrain_palette.dart';

/// Shades one terrain region with the palette's splatted layers.
/// {@category Terrain}
class TerrainMaterial extends Material {
  /// Creates the material for a region whose maps live in [regionGpu].
  TerrainMaterial(this.palette, this.regionGpu, this.regionResolution) {
    setFragmentShaderName('TerrainFragment', cubeName: 'TerrainCubeFragment');
  }

  /// The layer palette, shared across the terrain.
  final TerrainPalette palette;

  /// The region's control and normal textures.
  final TerrainRegionGpu regionGpu;

  /// Samples per region side, for the shader's texel math.
  final int regionResolution;

  static final Float32List _fragInfoScratch = Float32List(
    EngineLightingUniforms.fragInfoFloatCount,
  );
  static final ByteData _fragInfoBytes = ByteData.sublistView(_fragInfoScratch);

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );
  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );
  static final gpu.SamplerOptions _atlasSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    mipFilter: gpu.MipFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    super.bind(pass, transientsBuffer, lighting);
    final shader = fragmentShaderForLighting(lighting);
    final env = lighting.environmentMap;

    final fragInfo = _fragInfoScratch;
    EngineLightingUniforms.packInto(
      fragInfo,
      lighting,
      env,
      nodeChannelMask: lightChannelMask,
      modelScaleX: modelScaleX,
      modelScaleY: modelScaleY,
      modelScaleZ: modelScaleZ,
      receivesShadows: drawReceivesShadows,
    );
    fragInfo[EngineLightingUniforms.fadeIndex] = lodFade;
    // This item's punctual-light slice (see the lit material binder).
    fragInfo[162] = lightListCount.toDouble();
    fragInfo[163] = lightListOffset.toDouble();
    pass.bindUniform(
      shader.cachedUniformSlot('FragInfo'),
      transientsBuffer.emplace(_fragInfoBytes),
    );

    final layerBlock = palette.uniformData(regionResolution);
    pass.bindUniform(
      shader.cachedUniformSlot('TerrainLayers'),
      transientsBuffer.emplace(ByteData.sublistView(layerBlock)),
    );

    pass.bindTexture(
      shader.cachedUniformSlot('control_texture'),
      regionGpu.controlTexture,
      sampler: _nearestClamp,
    );
    pass.bindTexture(
      shader.cachedUniformSlot('terrain_normal_texture'),
      regionGpu.normalTexture,
      sampler: _linearClamp,
    );
    pass.bindTexture(
      shader.cachedUniformSlot('albedo_atlas'),
      palette.atlasTexture(),
      sampler: _atlasSampler,
    );

    EngineLightingUniforms.bindEngineTextures(
      pass,
      shader,
      lighting,
      env,
      cubeShader: usesRadianceCubeVariant(lighting),
    );
    EngineLightingUniforms.bindFog(pass, shader, transientsBuffer, lighting);
    EngineLightingUniforms.bindViewInfo(
      pass,
      shader,
      transientsBuffer,
      lighting,
    );
  }
}
