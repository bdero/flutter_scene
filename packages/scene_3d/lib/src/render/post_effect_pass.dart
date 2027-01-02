import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';

import 'package:scene_3d/src/material/material.dart'
    show Material, placeholderSampler;
import 'package:scene_3d/src/post_process/post_effect.dart';
import 'package:scene_3d/src/render/custom_render_pass.dart'
    show RenderHistoryTarget, RenderInput;
import 'package:scene_3d/src/render/depth_prepass.dart'
    show kLinearDepthBlackboardKey;
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_3d/src/render/uniform_slots.dart';

/// Runs one custom [PostEffect] as a full-screen pass.
///
/// Reads the current color from [inputKey] on the blackboard, renders the
/// effect's shader into [output], and republishes the result under
/// [outputKey] so the next pass picks it up. The engine binds the input as
/// `input_color`; when [PostEffect.useFrameInfo] is set it also binds a
/// `PostFrameInfo` block.
///
/// An effect that keeps history draws into [history]'s current side, reading
/// its previous side as `previous_color`. That texture is then the chain's
/// color, copied into [output] when the chain gave one.
class PostEffectPass extends RenderGraphPass {
  PostEffectPass({
    required PostEffect effect,
    required String inputKey,
    required String outputKey,
    gpu.Texture? output,
    required Size2D dimensions,
    required double time,
    double farDepth = 0.0,
    double nearDepth = 0.0,
    RenderHistoryTarget? history,
  }) : assert(output != null || history != null),
       _effect = effect,
       _farDepth = farDepth,
       _nearDepth = nearDepth,
       _inputKey = inputKey,
       _outputKey = outputKey,
       _output = output,
       _dimensions = dimensions,
       _time = time,
       _history = history;

  final PostEffect _effect;
  final String _inputKey;
  final String _outputKey;
  final gpu.Texture? _output;
  final Size2D _dimensions;
  final double _time;
  final double _farDepth;
  final double _nearDepth;
  final RenderHistoryTarget? _history;

  @override
  List<String> get shaderChunks => _effect.shaderChunks;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;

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

  // The depth target is unfiltered float data.
  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'PostEffectPass';

  @override
  void execute(RenderGraphContext context) {
    final input = context.blackboard.require<gpu.Texture>(_inputKey);
    _effect.prepareInput(
      input,
      (destination) => _copy(context, input, destination),
    );
    final shader = _effect.fragmentShader;
    final history = _history;
    final target = history?.current ?? _output!;

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, shader));
    bindVertexBufferCompat(renderPass, _quadView, 6);

    renderPass.bindTexture(
      shader.cachedUniformSlot('input_color'),
      input,
      sampler: _linearClamp,
    );
    if (history != null) {
      renderPass.bindTexture(
        shader.cachedUniformSlot('previous_color'),
        history.valid ? history.previous : input,
        sampler: _linearClamp,
      );
    }

    if (_effect.useFrameInfo) {
      // PostFrameInfo std140: { vec2 resolution; vec2 texel_size;
      // float time; float pad; }, padded to 32 bytes.
      final w = _dimensions.width;
      final h = _dimensions.height;
      final info = Float32List(8)
        ..[0] = w
        ..[1] = h
        ..[2] = w == 0 ? 0.0 : 1.0 / w
        ..[3] = h == 0 ? 0.0 : 1.0 / h
        ..[4] = _time;
      renderPass.bindUniform(
        shader.cachedUniformSlot('PostFrameInfo'),
        context.transientsBuffer.emplace(ByteData.sublistView(info)),
      );
    }

    if (_effect.inputs.contains(RenderInput.depth)) {
      // A white placeholder stands in when the view drew no prepass (an
      // invalid projection), which reads as depth 1 everywhere.
      final depth = context.blackboard.get<gpu.Texture>(
        kLinearDepthBlackboardKey,
      );
      renderPass.bindTexture(
        shader.cachedUniformSlot('scene_depth'),
        Material.whitePlaceholder(depth),
        sampler: depth == null ? placeholderSampler : _nearestClamp,
      );
      final slot = shader.cachedUniformSlot('PostDepthInfo');
      if (slot.sizeInBytes != null) {
        final info = Float32List(4)
          ..[0] = depth == null ? 0.0 : _farDepth
          ..[1] = _nearDepth;
        renderPass.bindUniform(
          slot,
          context.transientsBuffer.emplace(ByteData.sublistView(info)),
        );
      }
    }

    _effect.bindUniforms(renderPass, context.transientsBuffer);

    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);

    final output = _output;
    if (history != null && output != null) {
      _copy(context, target, output);
      context.blackboard.set(_outputKey, output);
      return;
    }
    context.blackboard.set(_outputKey, target);
  }

  // Copies [source] into [destination], both the size of the view.
  void _copy(
    RenderGraphContext context,
    gpu.Texture source,
    gpu.Texture destination,
  ) {
    final shader = baseShaderLibrary['CopyFragment']!;
    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: destination)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, shader));
    bindVertexBufferCompat(renderPass, _quadView, 6);
    renderPass.bindTexture(
      shader.cachedUniformSlot('source_texture'),
      source,
      sampler: _linearClamp,
    );
    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);
  }
}
