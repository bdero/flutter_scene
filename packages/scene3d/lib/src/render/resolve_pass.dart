import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';

import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/post_process/post_process.dart';
import 'package:scene3d/src/render/auto_exposure_pass.dart';
import 'package:scene3d/src/render/bloom_pass.dart';
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/resolve_info.dart';
import 'package:scene3d/src/render/scene_pass.dart';
import 'package:scene3d/src/shader_chunks.dart' show ShaderChunk;
import 'package:scene3d/src/shaders.dart';
import 'package:scene3d/src/tone_mapping.dart';
import 'package:scene3d/src/scene_encoder.dart'
    show resolvePipeline, resolvePipelineOrDefer;
import 'package:scene3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key for the display-referred color the resolve
/// pass produces. After-tone-mapping custom effects read it and republish
/// their own output.
const String kDisplayColorBlackboardKey = 'display_color';

/// Resolves the linear HDR scene color (a floating-point render target
/// produced by [ScenePass], read from the blackboard) into the
/// display-referred image: applies exposure, optional color grading, the
/// tone mapping operator, and display encoding as a single full-screen
/// pass. Writes into [outputColor] and publishes it on the blackboard.
class ResolvePass extends RenderGraphPass {
  ResolvePass({
    required gpu.Texture outputColor,
    required double exposure,
    required ToneMappingMode toneMappingMode,
    required double agxWhite,
    required double agxContrast,
    required PostProcessSettings postProcess,
    required double time,
    bool debugViewActive = false,
    double debugViewSplit = -1.0,
    bool debugSkipsPost = false,
  }) : _outputColor = outputColor,
       _exposure = exposure,
       _toneMappingMode = toneMappingMode,
       _agxWhite = agxWhite,
       _agxContrast = agxContrast,
       _postProcess = postProcess,
       _time = time,
       _debugViewActive = debugViewActive,
       _debugViewSplit = debugViewSplit,
       _debugSkipsPost = debugSkipsPost;

  final gpu.Texture _outputColor;
  final double _exposure;
  final ToneMappingMode _toneMappingMode;
  final double _agxWhite;
  final double _agxContrast;
  final PostProcessSettings _postProcess;

  // Scene seconds, wrapped, driving the animated film grain.
  final double _time;
  // A surface debug view is active: its pixels copy through the resolve
  // untouched, right of the split (a width fraction, negative for all).
  final bool _debugViewActive;
  final double _debugViewSplit;
  // The frame skipped bloom for a debug view, so the resolve must not add
  // it back whatever the settings say.
  final bool _debugSkipsPost;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  // Two builds of one shader. The plain one leaves out the effects, whose code
  // slows every pixel on some GPUs even while they are off.
  static final gpu.Shader _plainShader =
      baseShaderLibrary['ResolvePlainFragment']!;
  // Null until its chunk arrives, where the engine's shaders are fetched.
  static gpu.Shader? get _effectsShader => baseShaderLibrary['ResolveFragment'];

  // Pipelines that have drawn, which is when some drivers compile them.
  static final Expando<bool> _drawn = Expando();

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

  static final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'ResolvePass';

  // Counts bloom as on before its pass has run, so the shader is there for a
  // frame that gets a bloom texture.
  @override
  List<String> get shaderChunks =>
      resolveInfoHasEffects(_packInfo(bloom: _wantsBloom))
      ? const [ShaderChunk.resolveEffects]
      : const [];

  bool get _wantsBloom => _postProcess.bloom.enabled && !_debugSkipsPost;

  // Render-to-texture content is stored top-down on every backend, so the
  // resolve samples without a fragment-stage V-flip (flipY is always false).
  Float32List _packInfo({
    required bool bloom,
    bool separateAdditive = false,
  }) => packResolveInfo(
    exposure: _exposure,
    toneMappingMode: _toneMappingMode,
    agxWhite: _agxWhite,
    agxContrast: _agxContrast,
    flipY: false,
    time: _time,
    settings: _postProcess,
    debugViewActive: _debugViewActive,
    debugViewSplit: _debugViewSplit,
    bloomEnabled: bloom,
    separateAdditive: separateAdditive,
  );

  @override
  void execute(RenderGraphContext context) {
    final hdrColor = context.blackboard.require<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    final additiveColor = context.blackboard.get<gpu.Texture>(
      kAdditiveColorBlackboardKey,
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: _outputColor)),
    );

    // Bloom is present only when BloomPass ran this frame; otherwise a
    // placeholder fills the slot and the resolve skips it (flag off).
    final bloomTexture = context.blackboard.get<gpu.Texture>(
      kBloomTextureBlackboardKey,
    );

    final info = _packInfo(
      bloom: bloomTexture != null && _wantsBloom,
      separateAdditive: additiveColor != null,
    );
    final infoView = context.transientsBuffer.emplace(
      ByteData.sublistView(info),
    );
    // The adapted auto exposure factor is present only when
    // AutoExposurePass ran this frame; otherwise the white placeholder
    // supplies a neutral 1.0.
    final exposureFactor =
        context.blackboard.get<gpu.Texture>(kAutoExposureFactorBlackboardKey) ??
        Material.getWhitePlaceholderTexture();
    final effectsShader = _effectsShader;
    void draw(gpu.Shader shader, gpu.RenderPipeline pipeline) {
      renderPass.clearBindings();
      renderPass.bindPipeline(pipeline);
      bindVertexBufferCompat(renderPass, _quadView, 6);
      renderPass.bindUniform(shader.cachedUniformSlot('ResolveInfo'), infoView);
      renderPass.bindTexture(
        shader.cachedUniformSlot('scene_color'),
        hdrColor,
        sampler: _linearClamp,
      );
      // The separate additive layer, or a transparent placeholder when
      // additive draws stayed in the main scene color pass.
      renderPass.bindTexture(
        shader.cachedUniformSlot('additive_color'),
        additiveColor ?? Material.getTransparentPlaceholderTexture(),
        sampler: _linearClamp,
      );
      renderPass.bindTexture(
        shader.cachedUniformSlot('exposure_factor'),
        exposureFactor,
        sampler: _nearestClamp,
      );
      if (identical(shader, effectsShader)) {
        renderPass.bindTexture(
          shader.cachedUniformSlot('bloom_color'),
          Material.whitePlaceholder(bloomTexture),
          sampler: samplerOrPlaceholder(bloomTexture, _linearClamp),
        );
        // The film-look grading LUT, or a neutral placeholder when no look is
        // set (lut_params.x stays 0 and the sample is skipped).
        final gradingLut = _postProcess.colorGrading.lut?.texture;
        renderPass.bindTexture(
          shader.cachedUniformSlot('grading_lut'),
          Material.whitePlaceholder(gradingLut),
          sampler: samplerOrPlaceholder(gradingLut, _linearClamp),
        );
      }
      drawCompat(renderPass, 6);
      _drawn[pipeline] = true;
    }

    final hasEffects = resolveInfoHasEffects(info);
    // The entry this frame does not need draws once, under the one it does, so
    // switching an effect on or off later compiles nothing. One still building
    // draws in a later frame, and one not fetched yet is not fetched for this.
    final spareShader = hasEffects ? _plainShader : effectsShader;
    if (spareShader != null) {
      final spare = resolvePipelineOrDefer(_vertexShader, spareShader);
      if (spare != null &&
          _drawn[spare] == null &&
          gpu.isPipelineReady(spare)) {
        draw(spareShader, spare);
      }
    }
    final shader = hasEffects ? effectsShader! : _plainShader;
    draw(shader, resolvePipeline(_vertexShader, shader));
    context.finishCommandBuffer(commandBuffer);

    context.blackboard.set(kDisplayColorBlackboardKey, _outputColor);
  }
}
