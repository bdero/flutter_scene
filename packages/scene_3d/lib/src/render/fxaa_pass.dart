import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/shader_chunks.dart' show ShaderChunk;
import 'package:scene_3d/src/render/render_pass_compat.dart';

import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/resolve_pass.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/render/uniform_slots.dart';

/// Anti-aliases the display-referred image as a single full-screen FXAA
/// pass. Reads the resolve output from the blackboard, writes [_output],
/// and republishes it so after-tone-mapping effects receive the
/// anti-aliased image.
class FxaaPass extends RenderGraphPass {
  @override
  List<String> get shaderChunks => const [ShaderChunk.fxaa];

  FxaaPass({required gpu.Texture output, required Size2D dimensions})
    : _output = output,
      _dimensions = dimensions;

  final gpu.Texture _output;
  final Size2D _dimensions;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragmentShader = baseShaderLibrary['FxaaFragment']!;

  // Two triangles of NDC positions covering the screen (6 vec2s).
  static final gpu.DeviceBuffer _quadBuffer = gpu.gpuContext
      .createDeviceBufferWithCopy(
        ByteData.sublistView(
          Float32List.fromList(<double>[
            -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
            -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
          ]),
        ),
      );
  static final gpu.BufferView _quadView = gpu.BufferView(
    _quadBuffer,
    offsetInBytes: 0,
    lengthInBytes: 6 * 2 * 4,
  );

  static final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'FxaaPass';

  @override
  void execute(RenderGraphContext context) {
    final input = context.blackboard.require<gpu.Texture>(
      kDisplayColorBlackboardKey,
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: _output)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, _fragmentShader));
    bindVertexBufferCompat(renderPass, _quadView, 6);

    renderPass.bindTexture(
      _fragmentShader.cachedUniformSlot('scene_color'),
      input,
      sampler: _linearClamp,
    );

    // FxaaInfo std140: { vec2 inv_target_size; vec2 pad; }, 16 bytes.
    final w = _dimensions.width;
    final h = _dimensions.height;
    final info = Float32List(4)
      ..[0] = w == 0 ? 0.0 : 1.0 / w
      ..[1] = h == 0 ? 0.0 : 1.0 / h;
    renderPass.bindUniform(
      _fragmentShader.cachedUniformSlot('FxaaInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(info)),
    );

    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);

    context.blackboard.set(kDisplayColorBlackboardKey, _output);
  }
}
