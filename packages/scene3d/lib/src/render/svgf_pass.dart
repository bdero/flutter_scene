import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/render/render_pass_compat.dart';
import 'package:scene3d/src/render/projection_params.dart';
import 'package:scene3d/src/render/render_graph.dart';
import 'package:scene3d/src/render/uniform_slots.dart';
import 'package:scene3d/src/scene_encoder.dart'
    show resolvePipeline, resolvePipelineOrDefer;
import 'package:scene3d/src/shaders.dart';
import 'package:vector_math/vector_math.dart';

/// Luminance extraction mode for the shared SVGF denoiser.
@internal
enum SvgfLumaMode {
  /// Standard Rec. 709 RGB luminance (for SSR / SSGI radiance).
  rgb,

  /// Single-channel red scalar (for scalar ambient occlusion).
  red,
}

/// Final-iteration packing mode for SVGF output so AO consumers keep their
/// exact channel contracts with zero extra copy pass.
@internal
enum SvgfOutputPackMode {
  /// Raw RGBA output (SSR and intermediate passes).
  raw,

  /// Pack view depth into `.ba` and dither `.r` (scalar AO / contact shadow).
  aoDepthPack,

  /// Renormalize octahedral bent normal in `.ba` and dither `.r`.
  aoBentNormal,

  /// Dither visibility in `.a` while keeping RGB indirect radiance intact.
  ssgiAlphaDither,
}

/// Tuning parameters for one SVGF temporal + a-trous spatial denoise run.
@internal
class SvgfDenoiseConfig {
  const SvgfDenoiseConfig({
    this.temporalBlend = 0.08,
    this.momentBlend = 0.2,
    this.iterations = 3,
    this.depthThreshold = 0.08,
    this.normalThreshold = 0.8,
    this.phiColor = 4.0,
    this.phiNormal = 64.0,
    this.phiDepth = 1.0,
    this.maxHistoryLength = 32.0,
    this.hasNormals = false,
    this.lumaMode = SvgfLumaMode.rgb,
    this.finalPackMode = SvgfOutputPackMode.raw,
    this.finalFormat = gpu.PixelFormat.r16g16b16a16Float,
  });

  final double temporalBlend;
  final double momentBlend;
  final int iterations;
  final double depthThreshold;
  final double normalThreshold;
  final double phiColor;
  final double phiNormal;
  final double phiDepth;
  final double maxHistoryLength;
  final bool hasNormals;
  final SvgfLumaMode lumaMode;
  final SvgfOutputPackMode finalPackMode;
  final gpu.PixelFormat finalFormat;
}

/// Per-view persistent history for one SVGF consumer (ambient occlusion or
/// screen-space reflections).
@internal
class SvgfHistoryState {
  gpu.Texture? _signalA;
  gpu.Texture? _signalB;
  gpu.Texture? _momentsA;
  gpu.Texture? _momentsB;
  gpu.Texture? _previousDepth;
  bool _flip = false;
  bool _hasHistory = false;
  int _width = 0;
  int _height = 0;
  gpu.PixelFormat? _depthFormat;

  /// Incremented per frame to decorrelate stochastic sampling patterns even
  /// when TAA is disabled.
  int frameIndex = 0;

  // Render-frame counter from the most recent completed pass; when a view
  // skips a frame (feature toggled off, view hidden), the gap invalidates
  // stale history before temporal reprojection runs.
  int _lastRenderFrame = -2;
  int? _pendingRenderFrame;

  bool get hasHistory => _hasHistory;
  bool get isAllocated => _signalA != null;

  /// Marks that this history state is about to execute on [renderFrame],
  /// invalidating stale history when it did not execute on `renderFrame - 1`.
  void prepareForFrame(int renderFrame) {
    if (_hasHistory && _lastRenderFrame != renderFrame - 1) {
      invalidate();
    }
    _pendingRenderFrame = renderFrame;
  }

  gpu.Texture get readSignal => _flip ? _signalB! : _signalA!;
  gpu.Texture get writeSignal => _flip ? _signalA! : _signalB!;
  gpu.Texture get readMoments => _flip ? _momentsB! : _momentsA!;
  gpu.Texture get writeMoments => _flip ? _momentsA! : _momentsB!;
  gpu.Texture get previousDepth => _previousDepth!;

  void ensureSize(int width, int height, gpu.PixelFormat depthFormat) {
    // Store previous depth+normal in fp16 when input is RGBA32F: SVGF's
    // disocclusion check uses an 8% relative threshold (fp16 has ~0.05%
    // relative precision) and never reads the bit-packed .a channel.
    final historyDepthFormat = depthFormat == gpu.PixelFormat.r32g32b32a32Float
        ? gpu.PixelFormat.r16g16b16a16Float
        : depthFormat;
    if (_width == width &&
        _height == height &&
        _depthFormat == historyDepthFormat &&
        _signalA != null) {
      return;
    }
    dispose();
    _width = width;
    _height = height;
    _depthFormat = historyDepthFormat;
    gpu.Texture alloc(gpu.PixelFormat format) => gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      width,
      height,
      format: format,
      enableRenderTargetUsage: true,
      enableShaderReadUsage: true,
    );
    _signalA = alloc(gpu.PixelFormat.r16g16b16a16Float);
    _signalB = alloc(gpu.PixelFormat.r16g16b16a16Float);
    _momentsA = alloc(gpu.PixelFormat.r16g16b16a16Float);
    _momentsB = alloc(gpu.PixelFormat.r16g16b16a16Float);
    _previousDepth = alloc(historyDepthFormat);
    _flip = false;
    _hasHistory = false;
  }

  void finishFrame() {
    _flip = !_flip;
    _hasHistory = true;
    frameIndex++;
    _lastRenderFrame = _pendingRenderFrame ?? (_lastRenderFrame + 1);
    _pendingRenderFrame = null;
  }

  void invalidate() {
    _hasHistory = false;
    _lastRenderFrame = -2;
  }

  void dispose() {
    for (final tex in [
      _signalA,
      _signalB,
      _momentsA,
      _momentsB,
      _previousDepth,
    ]) {
      if (tex != null) gpu.gpuHost.releaseTexture(tex);
    }
    _signalA = null;
    _signalB = null;
    _momentsA = null;
    _momentsB = null;
    _previousDepth = null;
    _hasHistory = false;
    _width = 0;
    _height = 0;
    _depthFormat = null;
  }
}

final gpu.SamplerOptions _svgfNearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

gpu.BufferView? _svgfQuadView;
gpu.BufferView _svgfFullscreenQuad() {
  return _svgfQuadView ??= () {
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
    return gpu.BufferView(buffer, offsetInBytes: 0, lengthInBytes: 6 * 2 * 4);
  }();
}

/// Resolved render pipelines for one [executeSvgfDenoise] invocation.
@internal
typedef SvgfPipelines = ({
  gpu.RenderPipeline temporal,
  gpu.RenderPipeline atrous,
  gpu.RenderPipeline copy,
});

/// Resolves all pipelines [executeSvgfDenoise] binds, returning `null` if any
/// compile is held or deferred so the caller can skip without partial state.
@internal
SvgfPipelines? resolveSvgfPipelines() {
  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final temporal = resolvePipelineOrDefer(
    vertexShader,
    baseShaderLibrary['SvgfTemporalFragment']!,
  );
  final atrous = resolvePipelineOrDefer(
    vertexShader,
    baseShaderLibrary['SvgfAtrousFragment']!,
  );
  final copy = resolvePipelineOrDefer(
    vertexShader,
    baseShaderLibrary['CopyFragment']!,
  );
  if (temporal == null || atrous == null || copy == null) {
    return null;
  }
  return (temporal: temporal, atrous: atrous, copy: copy);
}

/// Runs the shared SVGF temporal reprojection + iterative a-trous spatial
/// wavelet filter on [rawSignal] and returns the denoised texture.
///
/// Feeds iteration-0 (step size 1) spatial output back into [history] as next
/// frame's temporal input (per Schied et al. 2017 section 4.3) so temporal
/// accumulation stays sharp without feedback over-blurring.
@internal
gpu.Texture executeSvgfDenoise({
  required RenderGraphContext context,
  required gpu.Texture rawSignal,
  required gpu.Texture linearDepth,
  gpu.Texture? velocityTexture,
  required SvgfHistoryState history,
  required SvgfDenoiseConfig config,
  required Matrix4 currentToPreviousViewProjection,
  required ProjectionParams projection,
  Vector2? currentJitterNdc,
  Vector2? previousJitterNdc,
  required String debugPrefix,
  gpu.CommandBuffer? commandBuffer,
  SvgfPipelines? pipelines,
}) {
  final width = rawSignal.width;
  final height = rawSignal.height;
  history.ensureSize(width, height, linearDepth.format);

  final vertexShader = baseShaderLibrary['FullscreenVertex']!;
  final temporalShader = baseShaderLibrary['SvgfTemporalFragment']!;
  final atrousShader = baseShaderLibrary['SvgfAtrousFragment']!;
  final copyShader = baseShaderLibrary['CopyFragment']!;

  final ownsCommandBuffer = commandBuffer == null;
  final cmd = commandBuffer ?? context.beginCommandBuffer();

  final tempSignal = context.texturePool.acquireScoped(
    TransientTextureDescriptor.color(
      width: width,
      height: height,
      format: gpu.PixelFormat.r16g16b16a16Float,
      debugName: '${debugPrefix}_svgf_temporal_signal',
    ),
  );
  final tempMoments = context.texturePool.acquireScoped(
    TransientTextureDescriptor.color(
      width: width,
      height: height,
      format: gpu.PixelFormat.r16g16b16a16Float,
      debugName: '${debugPrefix}_svgf_temporal_moments',
    ),
  );

  // 1. Temporal reprojection + variance moment accumulation (MRT: 2 targets).
  final temporalInfo = Float32List(40);
  temporalInfo.setRange(0, 16, currentToPreviousViewProjection.storage);
  temporalInfo[16] = projection.scaleX;
  temporalInfo[17] = projection.scaleY;
  temporalInfo[18] = projection.far;
  temporalInfo[19] = projection.near;
  if (currentJitterNdc != null) {
    temporalInfo[20] = currentJitterNdc.x;
    temporalInfo[21] = currentJitterNdc.y;
  }
  if (previousJitterNdc != null) {
    temporalInfo[22] = previousJitterNdc.x;
    temporalInfo[23] = previousJitterNdc.y;
  }
  temporalInfo[24] = projection.offsetX;
  temporalInfo[25] = projection.offsetY;
  temporalInfo[26] = projection.orthographicFlag;
  temporalInfo[27] = velocityTexture != null ? 1.0 : 0.0;
  temporalInfo[28] = width.toDouble();
  temporalInfo[29] = height.toDouble();
  temporalInfo[30] = 1.0 / width;
  temporalInfo[31] = 1.0 / height;
  temporalInfo[32] = config.temporalBlend.clamp(0.01, 1.0);
  temporalInfo[33] = config.momentBlend.clamp(0.01, 1.0);
  temporalInfo[34] = config.depthThreshold;
  temporalInfo[35] = config.normalThreshold;
  temporalInfo[36] = history.hasHistory ? 1.0 : 0.0;
  temporalInfo[37] = config.hasNormals ? 1.0 : 0.0;
  temporalInfo[38] = config.lumaMode == SvgfLumaMode.red ? 1.0 : 0.0;
  temporalInfo[39] = config.maxHistoryLength;

  final tempPass = cmd.createRenderPass(
    gpu.RenderTarget(
      colorAttachments: [
        gpu.ColorAttachment(texture: tempSignal),
        gpu.ColorAttachment(texture: tempMoments),
      ],
    ),
  );
  tempPass.bindPipeline(
    pipelines?.temporal ?? resolvePipeline(vertexShader, temporalShader),
  );
  tempPass.setColorBlendEnable(false, colorAttachmentIndex: 0);
  tempPass.setColorBlendEnable(false, colorAttachmentIndex: 1);
  tempPass.setCullMode(gpu.CullMode.none);
  tempPass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(tempPass, _svgfFullscreenQuad(), 6);
  tempPass.bindUniform(
    temporalShader.cachedUniformSlot('SvgfTemporalInfo'),
    context.transientsBuffer.emplace(ByteData.sublistView(temporalInfo)),
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('current_signal'),
    rawSignal,
    sampler: _svgfNearestClamp,
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('history_signal'),
    history.readSignal,
    sampler: _svgfNearestClamp,
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('history_moments'),
    history.readMoments,
    sampler: _svgfNearestClamp,
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('current_depth'),
    linearDepth,
    sampler: _svgfNearestClamp,
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('previous_depth'),
    history.previousDepth,
    sampler: _svgfNearestClamp,
  );
  tempPass.bindTexture(
    temporalShader.cachedUniformSlot('velocity_texture'),
    velocityTexture ?? linearDepth,
    sampler: _svgfNearestClamp,
  );
  drawCompat(tempPass, 6);

  // 2. Iterative edge-stopping a-trous spatial wavelet filter.
  // Iteration 0 writes directly to the persistent history write targets when
  // its format matches (raw RGBA16F), otherwise writes to a transient and
  // keeps history clean.
  final iterations = config.iterations.clamp(1, 5);
  var srcSignal = tempSignal;
  var srcMoments = tempMoments;
  gpu.Texture finalOutput = tempSignal;

  final atrousPipeline =
      pipelines?.atrous ?? resolvePipeline(vertexShader, atrousShader);
  for (var iter = 0; iter < iterations; iter++) {
    final isFirst = iter == 0;
    final isLast = iter == iterations - 1;
    final stepSize = 1 << iter;
    final needsFinalPack =
        isLast && config.finalPackMode != SvgfOutputPackMode.raw;

    final gpu.Texture dstSignal;
    final gpu.Texture dstMoments;
    var discardMoments = false;
    if (isFirst && !needsFinalPack) {
      dstSignal = history.writeSignal;
      dstMoments = history.writeMoments;
    } else if (isLast) {
      dstSignal = context.texturePool.acquireScoped(
        TransientTextureDescriptor.color(
          width: width,
          height: height,
          format: config.finalFormat,
          debugName: '${debugPrefix}_svgf_final',
        ),
      );
      if (isFirst) {
        dstMoments = history.writeMoments;
      } else {
        // Final iteration moments are never read downstream; reuse a scratch
        // slot and discard its store on tiled GPUs.
        dstMoments = context.texturePool.acquireScoped(
          TransientTextureDescriptor.color(
            width: width,
            height: height,
            format: gpu.PixelFormat.r16g16b16a16Float,
            debugName: '${debugPrefix}_svgf_moments_discard',
          ),
        );
        discardMoments = true;
      }
    } else {
      dstSignal = context.texturePool.acquireScoped(
        TransientTextureDescriptor.color(
          width: width,
          height: height,
          format: gpu.PixelFormat.r16g16b16a16Float,
          debugName: '${debugPrefix}_svgf_signal_$iter',
        ),
      );
      dstMoments = context.texturePool.acquireScoped(
        TransientTextureDescriptor.color(
          width: width,
          height: height,
          format: gpu.PixelFormat.r16g16b16a16Float,
          debugName: '${debugPrefix}_svgf_moments_$iter',
        ),
      );
    }

    final atrousInfo = Float32List(12)
      ..[0] = 1.0 / width
      ..[1] = 1.0 / height
      ..[2] = stepSize.toDouble()
      ..[3] = config.hasNormals ? 1.0 : 0.0
      ..[4] = config.phiColor
      ..[5] = config.phiNormal
      ..[6] = config.phiDepth
      ..[7] = config.lumaMode == SvgfLumaMode.red ? 1.0 : 0.0
      ..[8] = isLast ? config.finalPackMode.index.toDouble() : 0.0
      ..[9] = projection.orthographicFlag;

    final pass = cmd.createRenderPass(
      gpu.RenderTarget(
        colorAttachments: [
          gpu.ColorAttachment(texture: dstSignal),
          gpu.ColorAttachment(
            texture: dstMoments,
            storeAction: discardMoments
                ? gpu.StoreAction.dontCare
                : gpu.StoreAction.store,
          ),
        ],
      ),
    );
    pass.bindPipeline(atrousPipeline);
    pass.setColorBlendEnable(false, colorAttachmentIndex: 0);
    pass.setColorBlendEnable(false, colorAttachmentIndex: 1);
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    bindVertexBufferCompat(pass, _svgfFullscreenQuad(), 6);
    pass.bindUniform(
      atrousShader.cachedUniformSlot('SvgfAtrousInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(atrousInfo)),
    );
    pass.bindTexture(
      atrousShader.cachedUniformSlot('signal_tex'),
      srcSignal,
      sampler: _svgfNearestClamp,
    );
    pass.bindTexture(
      atrousShader.cachedUniformSlot('moments_tex'),
      srcMoments,
      sampler: _svgfNearestClamp,
    );
    pass.bindTexture(
      atrousShader.cachedUniformSlot('linear_depth'),
      linearDepth,
      sampler: _svgfNearestClamp,
    );
    drawCompat(pass, 6);

    // When iteration 0 had to pack into a final format, copy the unpacked
    // temporal result into history.writeSignal so next frame reads raw values.
    if (isFirst && needsFinalPack) {
      final histPass = cmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(texture: history.writeSignal),
        ),
      );
      histPass.bindPipeline(
        pipelines?.copy ?? resolvePipeline(vertexShader, copyShader),
      );
      histPass.setColorBlendEnable(false);
      bindVertexBufferCompat(histPass, _svgfFullscreenQuad(), 6);
      histPass.bindTexture(
        copyShader.cachedUniformSlot('source_texture'),
        tempSignal,
        sampler: _svgfNearestClamp,
      );
      drawCompat(histPass, 6);
    }

    // Release scoped inputs once consumed; persistent history textures are
    // ignored by releaseScoped.
    context.texturePool.releaseScoped(srcSignal);
    context.texturePool.releaseScoped(srcMoments);
    if (discardMoments) {
      context.texturePool.releaseScoped(dstMoments);
    }

    srcSignal = dstSignal;
    srcMoments = dstMoments;
    finalOutput = dstSignal;
  }

  // 3. Copy current linear depth into history.previousDepth for next frame's
  // disocclusion check.
  final depthPass = cmd.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: history.previousDepth),
    ),
  );
  depthPass.bindPipeline(
    pipelines?.copy ?? resolvePipeline(vertexShader, copyShader),
  );
  depthPass.setColorBlendEnable(false);
  depthPass.setCullMode(gpu.CullMode.none);
  depthPass.setPrimitiveType(gpu.PrimitiveType.triangle);
  bindVertexBufferCompat(depthPass, _svgfFullscreenQuad(), 6);
  depthPass.bindTexture(
    copyShader.cachedUniformSlot('source_texture'),
    linearDepth,
    sampler: _svgfNearestClamp,
  );
  drawCompat(depthPass, 6);

  if (ownsCommandBuffer) {
    context.finishCommandBuffer(cmd);
  }

  history.finishFrame();
  return finalOutput;
}
