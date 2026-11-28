import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/render_pass_compat.dart';

import 'package:flutter_scene/src/render/projection_params.dart';
import 'package:flutter_scene/src/render/depth_prepass.dart';
import 'package:flutter_scene/src/render/render_graph.dart';
import 'package:flutter_scene/src/render/scene_pass.dart';
import 'package:flutter_scene/src/render/svgf_pass.dart';
import 'package:flutter_scene/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey;
import 'package:flutter_scene/src/screen_space_reflections.dart';
import 'package:flutter_scene/src/shaders.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/scene_encoder.dart' show resolvePipeline;
import 'package:flutter_scene/src/render/uniform_slots.dart';
import 'package:vector_math/vector_math.dart';

// Two triangles of NDC positions covering the screen (6 vec2s).
gpu.BufferView _fullscreenQuad() {
  return _quadView ??= () {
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

gpu.BufferView? _quadView;

final gpu.SamplerOptions _linearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

// Linear depth is fp32. GLES / WebGL2 devices may not filter float textures
// (no OES_texture_float_linear), and depth must not be interpolated across
// edges anyway, so it is always sampled with nearest filtering. Mirrors the
// occlusion pass.
final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Adds screen-space reflections to the linear HDR scene color and
/// republishes the result under [kSceneColorBlackboardKey].
///
/// Two full-screen fragment draws, no compute: a trace at the (possibly
/// reduced) reflection resolution that writes a reflection buffer
/// (`flutter_scene_ssr.frag`), then a full-resolution composite that
/// bilinear-upscales and blends it over the scene color
/// (`flutter_scene_ssr_composite.frag`).
class SsrPass extends RenderGraphPass {
  SsrPass({
    required ui.Size dimensions,
    required ScreenSpaceReflectionsSettings settings,
    required ProjectionParams projection,
    int temporalNoiseFrame = 0,
    SvgfHistoryState? svgfState,
    Matrix4? currentToPreviousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
  }) : _dimensions = dimensions,
       _settings = settings,
       _projection = projection,
       _temporalNoiseFrame = temporalNoiseFrame,
       _svgfState = svgfState,
       _currentToPreviousViewProjection = currentToPreviousViewProjection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc;

  final ui.Size _dimensions;
  final ScreenSpaceReflectionsSettings _settings;
  final ProjectionParams _projection;
  final int _temporalNoiseFrame;
  final SvgfHistoryState? _svgfState;
  final Matrix4? _currentToPreviousViewProjection;
  final Vector2? _currentJitterNdc;
  final Vector2? _previousJitterNdc;

  // The shader's constant march-loop bound; user step counts clamp to this.
  static const int _maxStepCeiling = 256;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragmentShader = baseShaderLibrary['SsrFragment']!;
  static final gpu.Shader _compositeShader =
      baseShaderLibrary['SsrCompositeFragment']!;

  @override
  String get name => 'SsrPass';

  @override
  void execute(RenderGraphContext context) {
    final sceneColor = context.blackboard.require<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    final linearDepth = context.blackboard.require<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );

    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();

    // The reflection is traced at a (possibly reduced) resolution and
    // bilinear-upscaled by the composite, so the reflection layer scales
    // cheaply while the scene image stays full resolution.
    final scale = _settings.resolutionScale.clamp(0.1, 1.0);
    final traceWidth = scaledResolutionDimension(width, scale);
    final traceHeight = scaledResolutionDimension(height, scale);
    final reflection = context.texturePool.acquireScoped(
      TransientTextureDescriptor.color(
        width: traceWidth,
        height: traceHeight,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'ssr_reflection',
      ),
    );

    final maxSteps = _settings.maxSteps.clamp(1, _maxStepCeiling);
    final maxDistance = _settings.maxDistance;
    final thickness = _settings.thickness;
    // A small offset off the surface to avoid self-intersection at the first
    // sample. Kept independent of thickness (a scale-relative fraction of the
    // march distance) so thickness only controls hit acceptance and does not
    // shift the reflection geometry.
    final startBias = maxDistance * 0.003;
    final debugView = _settings.debugView.index.toDouble();

    // Trace: the viewport is the reduced trace resolution, so the pixel-space
    // march (stride, step budget) is measured in trace pixels.
    final projection = _projection;
    final info = Float32List(24)
      ..[0] = traceWidth.toDouble()
      ..[1] = traceHeight.toDouble()
      ..[2] = 1.0 / traceWidth
      ..[3] = 1.0 / traceHeight
      ..[4] = projection.scaleX
      ..[5] = projection.scaleY
      ..[6] = projection.near
      ..[7] = projection.far
      ..[8] = maxDistance
      ..[9] = thickness
      ..[10] = startBias
      ..[11] = maxSteps.toDouble()
      ..[12] = _settings.intensity
      ..[13] = debugView
      ..[14] = _settings.blur
      ..[15] = _settings.stride
      ..[16] = _settings.distanceFadeStart
      ..[17] = _settings.maxRoughness.clamp(0.05, 1.0)
      ..[18] = _settings.stochastic ? 1.0 : 0.0
      ..[19] = _settings.ggxBias.clamp(0.0, 0.95)
      ..[20] = projection.offsetX
      ..[21] = projection.offsetY
      ..[22] = projection.orthographicFlag
      ..[23] = (_temporalNoiseFrame % 64).toDouble();

    final traceCmd = gpu.gpuContext.createCommandBuffer();
    final tracePass = traceCmd.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: reflection)),
    );
    tracePass.bindPipeline(resolvePipeline(_vertexShader, _fragmentShader));
    tracePass.setColorBlendEnable(false);
    bindVertexBufferCompat(tracePass, _fullscreenQuad(), 6);
    tracePass.bindUniform(
      _fragmentShader.cachedUniformSlot('SsrInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(info)),
    );
    tracePass.bindTexture(
      _fragmentShader.cachedUniformSlot('input_color'),
      sceneColor,
      sampler: _linearClamp,
    );
    tracePass.bindTexture(
      _fragmentShader.cachedUniformSlot('linear_depth'),
      linearDepth,
      sampler: _nearestClamp,
    );
    drawCompat(tracePass, 6);
    rendererSubmissions.submit(traceCmd);

    var resolvedReflection = reflection;
    final svgfState = _svgfState;
    final currentToPrev = _currentToPreviousViewProjection;
    if (_settings.temporalDenoise &&
        _settings.debugView == SsrDebugView.composite &&
        svgfState != null &&
        currentToPrev != null) {
      final velocity = context.blackboard.get<gpu.Texture>(
        kVelocityBlackboardKey,
      );
      resolvedReflection = executeSvgfDenoise(
        context: context,
        rawSignal: reflection,
        linearDepth: linearDepth,
        velocityTexture: velocity,
        history: svgfState,
        config: SvgfDenoiseConfig(
          temporalBlend: 0.1,
          iterations: _settings.denoiseIterations,
          hasNormals: linearDepth.format == gpu.PixelFormat.r32g32b32a32Float,
          lumaMode: SvgfLumaMode.rgb,
          finalPackMode: SvgfOutputPackMode.raw,
        ),
        currentToPreviousViewProjection: currentToPrev,
        projection: projection,
        currentJitterNdc: _currentJitterNdc,
        previousJitterNdc: _previousJitterNdc,
        debugPrefix: 'ssr',
      );
    }

    // Composite: bilinear-upscale the reflection and blend it over the
    // full-resolution scene color.
    final output = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'ssr_scene_color',
      ),
    );
    final compositeInfo = Float32List(4)
      ..[0] = debugView
      ..[1] = _settings.replaceEnvironmentSpecular ? 1.0 : 0.0;
    final compositeCmd = gpu.gpuContext.createCommandBuffer();
    final compositePass = compositeCmd.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: output)),
    );
    compositePass.bindPipeline(
      resolvePipeline(_vertexShader, _compositeShader),
    );
    compositePass.setColorBlendEnable(false);
    bindVertexBufferCompat(compositePass, _fullscreenQuad(), 6);
    compositePass.bindUniform(
      _compositeShader.cachedUniformSlot('CompositeInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(compositeInfo)),
    );
    compositePass.bindTexture(
      _compositeShader.cachedUniformSlot('input_color'),
      sceneColor,
      sampler: _linearClamp,
    );
    compositePass.bindTexture(
      _compositeShader.cachedUniformSlot('ssr_reflection'),
      resolvedReflection,
      sampler: _linearClamp,
    );
    drawCompat(compositePass, 6);
    rendererSubmissions.submit(compositeCmd);

    context.texturePool.releaseScoped(reflection);
    context.blackboard.set(kSceneColorBlackboardKey, output);
  }
}
