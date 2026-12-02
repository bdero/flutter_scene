import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_world_3d/src/shaders.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';
import 'package:vector_math/vector_math.dart';

// Fullscreen NDC quad (6 vec2s).
final gpu.DeviceBuffer _quad = gpu.gpuContext.createDeviceBufferWithCopy(
  ByteData.sublistView(
    Float32List.fromList(<double>[
      -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
      -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
    ]),
  ),
);
final gpu.BufferView _quadView = gpu.BufferView(
  _quad,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Copies the [primary] and [secondary] environments' 9-texel diffuse-SH
/// coefficient textures into the rows of [target] (9x2, row 0 primary),
/// optionally adding exact L0/L1 [hemisphereSh] coefficients (4 [Vector3]s) so
/// the lit shader reads cross-fade and hemisphere diffuse lighting through the
/// single `sh_coefficients` sampler.
void encodeShComposite(
  gpu.Texture target,
  gpu.Texture primary,
  gpu.Texture secondary, {
  TransientWriter? transientsBuffer,
  List<Vector3>? hemisphereSh,
  double environmentScale = 1.0,
}) {
  final writer = transientsBuffer ?? uniformTransients;
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final pass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
  );
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final fragmentShader = baseShaderLibrary['ShCompositeFragment']!;
  pass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  pass.setColorBlendEnable(false);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  final uniformData = Float32List(16);
  if (hemisphereSh != null && hemisphereSh.length >= 4) {
    uniformData[0] = hemisphereSh[0].x;
    uniformData[1] = hemisphereSh[0].y;
    uniformData[2] = hemisphereSh[0].z;
    uniformData[4] = hemisphereSh[1].x;
    uniformData[5] = hemisphereSh[1].y;
    uniformData[6] = hemisphereSh[1].z;
    uniformData[8] = hemisphereSh[2].x;
    uniformData[9] = hemisphereSh[2].y;
    uniformData[10] = hemisphereSh[2].z;
    uniformData[12] = hemisphereSh[3].x;
    uniformData[13] = hemisphereSh[3].y;
    uniformData[14] = hemisphereSh[3].z;
  }
  uniformData[3] = environmentScale;
  pass.bindUniform(
    fragmentShader.cachedUniformSlot('ShCompositeInfo'),
    writer.emplace(ByteData.sublistView(uniformData)),
  );
  pass.bindTexture(
    fragmentShader.cachedUniformSlot('sh_primary'),
    primary,
    sampler: _nearestClamp,
  );
  pass.bindTexture(
    fragmentShader.cachedUniformSlot('sh_secondary'),
    secondary,
    sampler: _nearestClamp,
  );
  drawCompat(pass, 6);
  rendererSubmissions.submit(commandBuffer);
}
