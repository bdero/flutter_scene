import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/frame_transients.dart';
import 'package:scene3d/src/render/region_copy.dart'
    show packExternalOutputInfo;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/texture/texture2d.dart';

// Two triangles of NDC positions covering the whole render target (6 vec2s).
final gpu.DeviceBuffer _fullscreenQuad = gpu.gpuContext
    .createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
final gpu.BufferView _fullscreenQuadView = gpu.BufferView(
  _fullscreenQuad,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

/// Draws [source] as a full-screen background into [renderPass].
///
/// The quad covers the screen with `v_uv` matching the target's top-left
/// origin, writes no depth, and blends premultiplied source-over into the
/// cleared HDR scene color so transparent pixels reveal the clear color. With
/// [isLinear] false the source is treated as sRGB-encoded color and decoded to
/// linear HDR before blending; true copies linear radiance directly.
///
/// The render pass is left in the background draw's fixed-function state; the
/// scene encoder re-asserts the opaque phase when constructed afterward.
void encodeBackgroundImage(
  gpu.RenderPass renderPass,
  TransientWriter transientsBuffer,
  TextureSource source, {
  required bool isLinear,
}) {
  final texture = source.sampledTexture;
  if (texture == null) return;
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final fragmentShader =
      baseShaderLibrary[isLinear ? 'CopyFragment' : 'ExternalOutputFragment']!;

  renderPass.clearBindings();
  renderPass.bindPipeline(resolvePipeline(vertexShader, fragmentShader));
  renderPass.setDepthWriteEnable(false);
  renderPass.setColorBlendEnable(true);
  renderPass.setColorBlendEquation(gpu.ColorBlendEquation());
  renderPass.setDepthCompareOperation(gpu.CompareFunction.always);
  renderPass.setCullMode(gpu.CullMode.none);
  renderPass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(renderPass, _fullscreenQuadView, 6);

  if (!isLinear) {
    renderPass.bindUniform(
      fragmentShader.cachedUniformSlot('ExternalOutputInfo'),
      transientsBuffer.emplace(
        ByteData.sublistView(
          packExternalOutputInfo(background: null, decodeSrgb: true),
        ),
      ),
    );
  }

  final sampler = source.sampledSampler;
  renderPass.bindTexture(
    fragmentShader.cachedUniformSlot('source_texture'),
    texture,
    sampler: gpu.SamplerOptions(
      minFilter: sampler.minFilter,
      magFilter: sampler.magFilter,
      mipFilter: sampler.mipFilter,
      widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
      heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
      maxAnisotropy: sampler.maxAnisotropy,
    ),
  );
  drawCompat(renderPass, 6);
}
