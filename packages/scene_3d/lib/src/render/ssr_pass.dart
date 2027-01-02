import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_3d/src/shader_chunks.dart' show ShaderChunk;
import 'package:scene_3d/src/components/rect_area_light_component.dart';
import 'package:scene_3d/src/components/sphere_area_light_component.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/render_pass_compat.dart';

import 'package:scene_3d/src/material/engine_lighting.dart'
    show EngineLightingUniforms;
import 'package:scene_3d/src/material/environment.dart' show EnvironmentMap;
import 'package:scene_3d/src/material/material.dart' show Material;
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/depth_prepass.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/scene_pass.dart';
import 'package:scene_3d/src/render/ssao_pass.dart'
    show kSsaoDepthBlackboardKey;
import 'package:scene_3d/src/render/svgf_pass.dart';
import 'package:scene_3d/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey;
import 'package:scene_3d/src/screen_space_reflections.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipelineOrDefer;
import 'package:scene_3d/src/render/uniform_slots.dart';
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

/// Whether [traceWidth] x [traceHeight] is an exact 2x downsample of
/// [fullWidth] x [fullHeight] (matching `DepthDownsampleFragment`).
@internal
bool ssrUsesExactHalfResolutionDepth({
  required int fullWidth,
  required int fullHeight,
  required int traceWidth,
  required int traceHeight,
}) =>
    (traceWidth != fullWidth || traceHeight != fullHeight) &&
    traceWidth == halfResolutionDimension(fullWidth) &&
    traceHeight == halfResolutionDimension(fullHeight);

/// Maps trace-depth texture UV to full-res screen UV (`[sx, sy, ox, oy]`);
/// shifts exact 2x `(2x, 2y)` subsamples by `-0.5 px`, else identity.
@internal
List<double> ssrTraceDepthUvMap({
  required int fullWidth,
  required int fullHeight,
  required int traceWidth,
  required int traceHeight,
  required bool exactHalfRes,
}) {
  if (!exactHalfRes) {
    return const <double>[1.0, 1.0, 0.0, 0.0];
  }
  return <double>[
    2.0 * traceWidth / fullWidth,
    2.0 * traceHeight / fullHeight,
    -0.5 / fullWidth,
    -0.5 / fullHeight,
  ];
}

/// Adds screen-space reflections to the linear HDR scene color and
/// republishes the result under [kSceneColorBlackboardKey].
///
/// Two full-screen fragment draws, no compute: a trace at the (possibly
/// reduced) reflection resolution that writes a reflection buffer
/// (`flutter_scene_ssr.frag`), then a full-resolution composite that
/// edge-aware upscales and blends it over the scene color
/// (`flutter_scene_ssr_composite.frag`).
class SsrPass extends RenderGraphPass {
  @override
  List<String> get shaderChunks => const [ShaderChunk.reflections];

  SsrPass({
    required Size2D dimensions,
    required ScreenSpaceReflectionsSettings settings,
    required ProjectionParams projection,
    EnvironmentMap? environmentMap,
    double environmentIntensity = 1.0,
    Matrix3? environmentTransform,
    Vector3? cameraPosition,
    Vector3? cameraRight,
    Vector3? cameraUp,
    Vector3? cameraForward,
    List<RectAreaLightComponent> rectAreaLights = const [],
    List<SphereAreaLightComponent> sphereAreaLights = const [],
    int temporalNoiseFrame = 0,
    SvgfHistoryState? svgfState,
    Matrix4? currentToPreviousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
  }) : _dimensions = dimensions,
       _settings = settings,
       _projection = projection,
       _environmentMap = environmentMap,
       _environmentIntensity = environmentIntensity,
       _environmentTransform = environmentTransform,
       _cameraPosition = cameraPosition ?? Vector3.zero(),
       _cameraRight = cameraRight ?? Vector3(1.0, 0.0, 0.0),
       _cameraUp = cameraUp ?? Vector3(0.0, 1.0, 0.0),
       _cameraForward = cameraForward ?? Vector3(0.0, 0.0, -1.0),
       _rectAreaLights = rectAreaLights,
       _sphereAreaLights = sphereAreaLights,
       _temporalNoiseFrame = temporalNoiseFrame,
       _svgfState = svgfState,
       _currentToPreviousViewProjection = currentToPreviousViewProjection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc;

  final Size2D _dimensions;
  final ScreenSpaceReflectionsSettings _settings;
  final ProjectionParams _projection;
  final EnvironmentMap? _environmentMap;
  final double _environmentIntensity;
  final Matrix3? _environmentTransform;
  final Vector3 _cameraPosition;
  final Vector3 _cameraRight;
  final Vector3 _cameraUp;
  final Vector3 _cameraForward;
  final List<RectAreaLightComponent> _rectAreaLights;
  final List<SphereAreaLightComponent> _sphereAreaLights;
  final int _temporalNoiseFrame;
  final SvgfHistoryState? _svgfState;
  final Matrix4? _currentToPreviousViewProjection;
  final Vector2? _currentJitterNdc;
  final Vector2? _previousJitterNdc;

  static const int _maxAreaLights = 4;

  // The shader's constant march-loop bound; user step counts clamp to this.
  static const int _maxStepCeiling = 256;

  // Fixed `(2x, 2y)` subsample (`params.x = 0.0`) for DepthDownsampleFragment.
  static final ByteData _fixedDownsampleInfo = ByteData.sublistView(
    Float32List(4),
  );

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyShader = baseShaderLibrary['CopyFragment']!;
  static final gpu.Shader _downsampleShader =
      baseShaderLibrary['DepthDownsampleFragment']!;
  static final gpu.Shader _fragmentShader = baseShaderLibrary['SsrFragment']!;
  static final gpu.Shader _compositeShader =
      baseShaderLibrary['SsrCompositeFragment']!;
  static final gpu.Shader _compositeCubeShader =
      baseShaderLibrary['SsrCompositeCubeFragment']!;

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
    // joint-bilateral upscaled by the composite, so the reflection layer
    // scales cheaply while preserving depth and material edges.
    final scale = _settings.resolutionScale.clamp(0.1, 1.0);
    final traceWidth = scaledResolutionDimension(width, scale);
    final traceHeight = scaledResolutionDimension(height, scale);

    // Resolve all active pipelines up front before allocating scoped targets
    // so an unready pipeline starts compiling in parallel and returns early.
    final reducedResolution =
        traceWidth != linearDepth.width || traceHeight != linearDepth.height;
    final exactHalfRes = ssrUsesExactHalfResolutionDepth(
      fullWidth: linearDepth.width,
      fullHeight: linearDepth.height,
      traceWidth: traceWidth,
      traceHeight: traceHeight,
    );
    var traceDepth = linearDepth;
    gpu.Texture? reusableAoDepth;
    if (reducedResolution) {
      final aoDepth = context.blackboard.get<gpu.Texture>(
        kSsaoDepthBlackboardKey,
      );
      if (aoDepth != null &&
          aoDepth.width == traceWidth &&
          aoDepth.height == traceHeight &&
          aoDepth.format == linearDepth.format) {
        reusableAoDepth = aoDepth;
      }
    }
    final needsDepthCopy = reducedResolution && reusableAoDepth == null;
    final svgfState = _svgfState;
    final currentToPrev = _currentToPreviousViewProjection;
    final useTemporal =
        _settings.temporalDenoise &&
        _settings.debugView == SsrDebugView.composite &&
        svgfState != null &&
        currentToPrev != null;
    final envMap = _environmentMap ?? Material.getDefaultEnvironmentMap();
    final useCubeComposite = envMap.usesCubeRadianceLayout;
    final activeCompositeShader = useCubeComposite
        ? _compositeCubeShader
        : _compositeShader;

    final depthPipeline = needsDepthCopy
        ? resolvePipelineOrDefer(
            _vertexShader,
            exactHalfRes ? _downsampleShader : _copyShader,
          )
        : null;
    final tracePipeline = resolvePipelineOrDefer(
      _vertexShader,
      _fragmentShader,
    );
    final svgfPipelines = useTemporal ? resolveSvgfPipelines() : null;
    final compositePipeline = resolvePipelineOrDefer(
      _vertexShader,
      activeCompositeShader,
    );
    if ((needsDepthCopy && depthPipeline == null) ||
        tracePipeline == null ||
        (useTemporal && svgfPipelines == null) ||
        compositePipeline == null) {
      return;
    }

    final commandBuffer = context.beginCommandBuffer();

    // When tracing at reduced resolution, march and denoise against a
    // trace-resolution depth-normal texture so ray-march taps stay cache-warm
    // instead of thrashing the full-resolution RGBA32F prepass buffer. Reuse
    // SSAO's downsampled depth when its shape matches, or downsample exact
    // half-res with DepthDownsampleFragment so the (2x, 2y) grid aligns.
    gpu.Texture? ownedTraceDepth;
    if (reducedResolution) {
      if (reusableAoDepth != null) {
        traceDepth = reusableAoDepth;
      } else {
        ownedTraceDepth = context.texturePool.acquireScoped(
          TransientTextureDescriptor.color(
            width: traceWidth,
            height: traceHeight,
            format: linearDepth.format,
            debugName: 'ssr_trace_depth',
          ),
        );
        final downPass = commandBuffer.createRenderPass(
          gpu.RenderTarget.singleColor(
            gpu.ColorAttachment(texture: ownedTraceDepth),
          ),
        );
        downPass.setColorBlendEnable(false);
        downPass.setCullMode(gpu.CullMode.none);
        bindVertexBufferCompat(downPass, _fullscreenQuad(), 6);
        downPass.bindPipeline(depthPipeline!);
        if (exactHalfRes) {
          downPass.bindTexture(
            _downsampleShader.cachedUniformSlot('source'),
            linearDepth,
            sampler: _nearestClamp,
          );
          downPass.bindUniform(
            _downsampleShader.cachedUniformSlot('DownsampleInfo'),
            context.transientsBuffer.emplace(_fixedDownsampleInfo),
          );
        } else {
          downPass.bindTexture(
            _copyShader.cachedUniformSlot('source_texture'),
            linearDepth,
            sampler: _nearestClamp,
          );
        }
        drawCompat(downPass, 6);
        traceDepth = ownedTraceDepth;
      }
    }
    final depthUv = ssrTraceDepthUvMap(
      fullWidth: linearDepth.width,
      fullHeight: linearDepth.height,
      traceWidth: traceWidth,
      traceHeight: traceHeight,
      exactHalfRes: exactHalfRes,
    );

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
    final thickness = math.max(0.0, _settings.thickness);
    // A small offset off the surface to avoid self-intersection at the first
    // sample. Kept independent of thickness (a scale-relative fraction of the
    // march distance) so thickness only controls hit acceptance and does not
    // shift the reflection geometry.
    final startBias = maxDistance * 0.003;
    final debugView = _settings.debugView.index.toDouble();

    final maxRoughness = _settings.maxRoughness.clamp(0.05, 1.0);
    // Trace: the viewport is the reduced trace resolution, so the pixel-space
    // march (stride, step budget) is measured in trace pixels.
    final projection = _projection;
    final info = Float32List(32)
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
      ..[17] = maxRoughness
      ..[18] = _settings.stochastic ? 1.0 : 0.0
      ..[19] = _settings.ggxBias.clamp(0.0, 0.95)
      ..[20] = projection.offsetX
      ..[21] = projection.offsetY
      ..[22] = projection.orthographicFlag
      ..[23] = (_temporalNoiseFrame % 64).toDouble()
      ..[24] = _settings.replaceEnvironmentSpecular ? 1.0 : 0.0
      ..[25] = _settings.relativeThickness.clamp(0.0, 1.0)
      ..[28] = depthUv[0]
      ..[29] = depthUv[1]
      ..[30] = depthUv[2]
      ..[31] = depthUv[3];

    final tracePass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: reflection)),
    );
    tracePass.bindPipeline(tracePipeline);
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
      traceDepth,
      sampler: _nearestClamp,
    );
    drawCompat(tracePass, 6);

    var resolvedReflection = reflection;
    if (useTemporal) {
      final velocity = context.blackboard.get<gpu.Texture>(
        kVelocityBlackboardKey,
      );
      resolvedReflection = executeSvgfDenoise(
        context: context,
        rawSignal: reflection,
        linearDepth: traceDepth,
        velocityTexture: velocity,
        history: svgfState,
        config: SvgfDenoiseConfig(
          temporalBlend: 0.1,
          iterations: _settings.denoiseIterations,
          hasNormals: traceDepth.format == gpu.PixelFormat.r32g32b32a32Float,
          lumaMode: SvgfLumaMode.rgb,
          finalPackMode: SvgfOutputPackMode.raw,
        ),
        currentToPreviousViewProjection: currentToPrev,
        projection: projection,
        currentJitterNdc: _currentJitterNdc,
        previousJitterNdc: _previousJitterNdc,
        debugPrefix: 'ssr',
        commandBuffer: commandBuffer,
        pipelines: svgfPipelines!,
      );
      context.texturePool.releaseScoped(reflection);
    }
    if (ownedTraceDepth != null) {
      context.texturePool.releaseScoped(ownedTraceDepth);
    }

    // Composite: joint-bilateral upscale the reflection (or single-tap at full
    // resolution) and blend it over the full-resolution scene color.
    final output = context.texturePool.acquireScoped(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'ssr_scene_color',
      ),
    );
    final envXform = _environmentTransform;
    final envRight = envXform != null
        ? envXform.transformed(_cameraRight)
        : _cameraRight;
    final envUp = envXform != null
        ? envXform.transformed(_cameraUp)
        : _cameraUp;
    final envForward = envXform != null
        ? envXform.transformed(_cameraForward)
        : _cameraForward;
    final compositeInfo = Float32List(44 + _maxAreaLights * 16)
      ..[0] = debugView
      ..[1] = _settings.replaceEnvironmentSpecular ? 1.0 : 0.0
      ..[2] = _environmentMap != null ? _environmentIntensity : 0.0
      ..[4] = projection.scaleX
      ..[5] = projection.scaleY
      ..[6] = projection.near
      ..[7] = projection.far
      ..[8] = projection.offsetX
      ..[9] = projection.offsetY
      ..[10] = projection.orthographicFlag
      ..[12] = envRight.x
      ..[13] = envRight.y
      ..[14] = envRight.z
      ..[16] = envUp.x
      ..[17] = envUp.y
      ..[18] = envUp.z
      ..[20] = envForward.x
      ..[21] = envForward.y
      ..[22] = envForward.z
      ..[24] = _cameraPosition.x
      ..[25] = _cameraPosition.y
      ..[26] = _cameraPosition.z
      ..[28] = _cameraRight.x
      ..[29] = _cameraRight.y
      ..[30] = _cameraRight.z
      ..[32] = _cameraUp.x
      ..[33] = _cameraUp.y
      ..[34] = _cameraUp.z
      ..[36] = _cameraForward.x
      ..[37] = _cameraForward.y
      ..[38] = _cameraForward.z
      ..[40] = reducedResolution ? 1.0 : 0.0
      ..[41] = exactHalfRes ? 1.0 : 0.0
      ..[42] = maxRoughness;
    var areaCount = 0;
    if (_settings.replaceEnvironmentSpecular) {
      for (final component in _rectAreaLights) {
        if (areaCount >= _maxAreaLights) break;
        final light = component.light;
        if (light.intensity <= 0.0) continue;
        final base = 44 + areaCount * 16;
        final pos = component.worldPosition;
        final right = component.worldRight;
        final up = component.worldUp;
        compositeInfo[base + 0] = pos.x;
        compositeInfo[base + 1] = pos.y;
        compositeInfo[base + 2] = pos.z;
        compositeInfo[base + 3] = 1.0;
        compositeInfo[base + 4] = light.color.x * light.intensity;
        compositeInfo[base + 5] = light.color.y * light.intensity;
        compositeInfo[base + 6] = light.color.z * light.intensity;
        compositeInfo[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
        compositeInfo[base + 8] = right.x;
        compositeInfo[base + 9] = right.y;
        compositeInfo[base + 10] = right.z;
        compositeInfo[base + 11] = light.width;
        compositeInfo[base + 12] = up.x;
        compositeInfo[base + 13] = up.y;
        compositeInfo[base + 14] = up.z;
        compositeInfo[base + 15] = light.height;
        areaCount++;
      }
      for (final component in _sphereAreaLights) {
        if (areaCount >= _maxAreaLights) break;
        final light = component.light;
        if (light.intensity <= 0.0) continue;
        final base = 44 + areaCount * 16;
        final pos = component.worldPosition;
        compositeInfo[base + 0] = pos.x;
        compositeInfo[base + 1] = pos.y;
        compositeInfo[base + 2] = pos.z;
        compositeInfo[base + 3] = 2.0;
        compositeInfo[base + 4] = light.color.x * light.intensity;
        compositeInfo[base + 5] = light.color.y * light.intensity;
        compositeInfo[base + 6] = light.color.z * light.intensity;
        compositeInfo[base + 7] = light.range > 0.0 ? 1.0 / light.range : 0.0;
        compositeInfo[base + 8] = math.max(light.radius, 1e-4);
        areaCount++;
      }
    }
    compositeInfo[3] = areaCount.toDouble();
    final compositePass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: output)),
    );
    compositePass.bindPipeline(compositePipeline);
    compositePass.setColorBlendEnable(false);
    bindVertexBufferCompat(compositePass, _fullscreenQuad(), 6);
    compositePass.bindUniform(
      activeCompositeShader.cachedUniformSlot('CompositeInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(compositeInfo)),
    );
    compositePass.bindTexture(
      activeCompositeShader.cachedUniformSlot('input_color'),
      sceneColor,
      sampler: _linearClamp,
    );
    compositePass.bindTexture(
      activeCompositeShader.cachedUniformSlot('ssr_reflection'),
      resolvedReflection,
      sampler: _linearClamp,
    );
    compositePass.bindTexture(
      activeCompositeShader.cachedUniformSlot('linear_depth'),
      linearDepth,
      sampler: _nearestClamp,
    );
    compositePass.bindTexture(
      activeCompositeShader.cachedUniformSlot('brdf_lut'),
      Material.getBrdfLutTexture(),
      sampler: _linearClamp,
    );
    EngineLightingUniforms.bindPrefilteredRadiance(
      compositePass,
      activeCompositeShader,
      envMap,
      cubeShader: useCubeComposite,
    );
    drawCompat(compositePass, 6);
    context.finishCommandBuffer(commandBuffer);

    context.texturePool.releaseScoped(reflection);
    context.texturePool.releaseScoped(resolvedReflection);
    context.texturePool.releaseScoped(sceneColor);
    context.blackboard.set(kSceneColorBlackboardKey, output);
  }
}
