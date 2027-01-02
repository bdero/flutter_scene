import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/shader_chunks.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/surface.dart';

/// Packs the upscale shader's `UpscaleInfo` block for a source of
/// [sourceSize] pixels.
@visibleForTesting
Float32List packUpscaleInfo(Size2D sourceSize, double sharpness) {
  final info = Float32List(8);
  info[0] = sourceSize.width;
  info[1] = sourceSize.height;
  info[2] = sourceSize.width == 0 ? 0.0 : 1.0 / sourceSize.width;
  info[3] = sourceSize.height == 0 ? 0.0 : 1.0 / sourceSize.height;
  // The unsharp term doubles at full sharpness; the shader's clamp to the
  // local range holds whatever it overshoots.
  info[4] = sharpness.clamp(0.0, 1.0) * 2.0;
  return info;
}

/// Draws a view rendered below the display's resolution into a texture at
/// that resolution, with an edge-preserving filter and sharpening.
///
/// Holds the targets the view renders into at its own size, so the view's
/// swapchain stays at the display's resolution while the render scale moves.
@internal
class SpatialUpscaler {
  /// The rings and pools of the views' own render sizes.
  final Surface source = Surface();

  // Frames since a view last upscaled, after which [source] is released.
  int _idleFrames = 0;
  static const int _releaseAfterIdleFrames = 240;

  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  static gpu.BufferView? _quad;
  static gpu.BufferView get _quadView => _quad ??= gpu.BufferView(
    gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    ),
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );

  /// Whether the upscale shader has arrived. Starts it loading when not.
  bool get ready => baseShaderChunkReady(ShaderChunk.upscale);

  /// Notes a frame that upscaled a view.
  void noteUsed() => _idleFrames = 0;

  /// Notes a frame that upscaled nothing, and releases [source]'s targets
  /// once enough of them pass.
  void noteIdle() {
    if (_idleFrames < 0) return;
    if (++_idleFrames < _releaseAfterIdleFrames) return;
    source.dispose();
    _idleFrames = -1;
  }

  /// Draws [input] into [output], which is larger.
  void upscale(
    gpu.Texture input,
    gpu.Texture output,
    TransientWriter transientsBuffer,
    double sharpness,
  ) {
    final vertex = baseShaderLibrary['FullscreenVertex']!;
    final fragment = baseShaderLibrary['UpscaleFragment']!;
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final pass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: output)),
    );
    pass.bindPipeline(resolvePipeline(vertex, fragment));
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      fragment.cachedUniformSlot('input_color'),
      input,
      sampler: _linearClamp,
    );
    pass.bindUniform(
      fragment.cachedUniformSlot('UpscaleInfo'),
      transientsBuffer.emplace(
        ByteData.sublistView(
          packUpscaleInfo(
            Size2D(input.width.toDouble(), input.height.toDouble()),
            sharpness,
          ),
        ),
      ),
    );
    drawCompat(pass, 6);
    rendererSubmissions.submit(commandBuffer);
  }
}
