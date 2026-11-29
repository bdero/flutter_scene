import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/render_pass_compat.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/scene_encoder.dart' show resolvePipeline;
import 'package:flutter_scene/src/shaders.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';

final gpu.Shader _vertexShader = baseShaderLibrary['FullscreenVertex']!;
final gpu.Shader _fragmentShader = baseShaderLibrary['CopyFragment']!;
final gpu.Shader _outputFragmentShader =
    baseShaderLibrary['ExternalOutputFragment']!;

final gpu.DeviceBuffer _quadBuffer = gpu.gpuContext.createDeviceBufferWithCopy(
  ByteData.sublistView(
    Float32List.fromList(<double>[
      -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
      -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
    ]),
  ),
);
final gpu.BufferView _quadView = gpu.BufferView(
  _quadBuffer,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);

final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Draws all of [source] over the whole color target of [pass], texel for
/// texel when both are the same size, ignoring and leaving untouched the
/// depth attachment.
///
/// Leaves the pass with blending off, depth writes off and an always-passing
/// depth compare, so callers drawing afterwards set their own state.
void drawTextureCopy(gpu.RenderPass pass, gpu.Texture source) {
  pass.bindPipeline(resolvePipeline(_vertexShader, _fragmentShader));
  pass.setColorBlendEnable(false);
  pass.setDepthWriteEnable(false);
  pass.setDepthCompareOperation(gpu.CompareFunction.always);
  pass.setCullMode(gpu.CullMode.none);
  pass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(pass, _quadView, 6);
  pass.bindTexture(
    _fragmentShader.cachedUniformSlot('source_texture'),
    source,
    sampler: _nearestClamp,
  );
  drawCompat(pass, 6);
}

/// Copies all of [source] into the [region] of [destination] (pixels, origin
/// top-left), leaving the rest of [destination] as it was.
///
/// A viewport plus scissor confine the full-screen quad, so the other views
/// sharing [destination] keep their pixels. Sizes that differ resample
/// linearly.
///
/// [source] is display-encoded and premultiplied. [background] is composited
/// under it, and [decodeSrgb] writes linear color for a [destination] whose
/// format encodes sRGB on write.
void copyTextureToRegion(
  gpu.Texture source,
  gpu.Texture destination,
  ui.Rect region, {
  ui.Color? background,
  bool decodeSrgb = false,
}) {
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  final renderPass = commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(
        texture: destination,
        loadAction: gpu.LoadAction.load,
        storeAction: gpu.StoreAction.store,
      ),
    ),
  );
  final (:x, :y, :width, :height) = regionPixels(region);
  renderPass.setViewport(
    gpu.Viewport(x: x, y: y, width: width, height: height),
  );
  renderPass.setScissor(gpu.Scissor(x: x, y: y, width: width, height: height));
  final adapts = background != null || decodeSrgb;
  final fragmentShader = adapts ? _outputFragmentShader : _fragmentShader;
  renderPass.bindPipeline(resolvePipeline(_vertexShader, fragmentShader));
  renderPass.setColorBlendEnable(false);
  bindVertexBufferCompat(renderPass, _quadView, 6);
  if (adapts) {
    renderPass.bindUniform(
      fragmentShader.cachedUniformSlot('ExternalOutputInfo'),
      uniformTransients.emplace(
        ByteData.sublistView(
          packExternalOutputInfo(
            background: background,
            decodeSrgb: decodeSrgb,
          ),
        ),
      ),
    );
  }
  renderPass.bindTexture(
    fragmentShader.cachedUniformSlot('source_texture'),
    source,
    sampler: _linearClamp,
  );
  drawCompat(renderPass, 6);
  rendererSubmissions.submit(commandBuffer);
}

/// The pixel rect covering [region], rounding each edge rather than the size,
/// so a region inside a target stays inside it and neighbors tile exactly.
({int x, int y, int width, int height}) regionPixels(ui.Rect region) {
  final x = region.left.round();
  final y = region.top.round();
  return (
    x: x,
    y: y,
    width: region.right.round() - x,
    height: region.bottom.round() - y,
  );
}

/// Packs the `ExternalOutputInfo` block of `flutter_scene_external_output.frag`,
/// the background as premultiplied display sRGB, then the decode flag.
Float32List packExternalOutputInfo({
  required ui.Color? background,
  required bool decodeSrgb,
}) {
  final info = Float32List(8);
  if (background != null) {
    final color = background.withValues(colorSpace: ui.ColorSpace.sRGB);
    info[0] = color.r * color.a;
    info[1] = color.g * color.a;
    info[2] = color.b * color.a;
    info[3] = color.a;
  }
  info[4] = decodeSrgb ? 1.0 : 0.0;
  return info;
}
