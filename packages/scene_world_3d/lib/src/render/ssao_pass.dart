import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';

import 'package:scene_world_3d/src/ambient_occlusion.dart';
import 'package:scene_world_3d/src/light.dart'
    show DirectionalLight, ShadowCascade;
import 'package:scene_world_3d/src/render/depth_prepass.dart';
import 'package:scene_world_3d/src/render/projection_params.dart';
import 'package:scene_world_3d/src/render/scene_pass.dart'
    show kSceneColorBlackboardKey;
import 'package:scene_world_3d/src/render/render_graph.dart';
import 'package:scene_world_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_world_3d/src/render/shadow_pass.dart'
    show kShadowAtlasLayoutBlackboardKey, kShadowMapBlackboardKey;
import 'package:scene_world_3d/src/render/svgf_pass.dart';
import 'package:scene_world_3d/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey;
import 'package:scene_world_3d/src/shaders.dart';
import 'package:scene_world_3d/src/material/material.dart';
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:vector_math/vector_math.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';

/// Render-graph blackboard key under which [SsaoBlurPass] publishes the
/// final ambient-occlusion texture (occlusion factor in `.r`, 1 =
/// unoccluded). The scene pass reads it to modulate indirect lighting.
const String kSsaoTextureBlackboardKey = 'ssao_texture';

// Intermediate key: the raw (unblurred) occlusion [SsaoPass] hands to
// [SsaoBlurPass].
const String _kSsaoRawBlackboardKey = 'ssao_raw';

// Intermediate key for the 1:1 base depth [SsaoPass] uses for occlusion and
// hands to [SsaoBlurPass] and reduced-resolution [SsrPass].
@internal
const String kSsaoDepthBlackboardKey = 'ssao_depth';

// The pass stores one scalar visibility value per pixel.
// Impeller's GLES backend only supports RGBA8 for this color attachment.
// TODO(ssao-format): use R8 once it is renderable on Impeller GLES.
const gpu.PixelFormat _aoFormat = gpu.PixelFormat.r8g8b8a8UNormInt;

// The raw occlusion and the blur's intermediate are half float, so
// visibility keeps its overshoot above 1 until the final blur clamps it.
const gpu.PixelFormat _aoIntermediateFormat = gpu.PixelFormat.r16g16b16a16Float;

// Frames before the temporal noise offsets repeat. Short enough that TAA's
// history sees most of the cycle, so the converged result stays steady.
const int _kTemporalNoiseCycle = 16;

// Whether the final occlusion texture packs each texel's view depth into
// its ba channels, which the lit material uses to upsample it against its
// own depth. The bent normal and indirect-light layouts use those channels.
bool _ambientOcclusionPacksDepth(AmbientOcclusionSettings settings) =>
    !ambientOcclusionCarriesBentNormals(settings) &&
    !ambientOcclusionCarriesIndirectLight(settings);

/// The render size of the ambient-occlusion chain for a full-resolution
/// target of [dimensions], halved (floored, minimum 1) when
/// [AmbientOcclusionSettings.halfResolution] is set.
///
/// The depth prepass, occlusion pass, and blur all run at this resolution so
/// the depth texture is sampled 1:1 (sampling a full-resolution depth from a
/// half-resolution pass would alias on detailed geometry).
/// Whether the occlusion chain computes bent normals and packs them into the
/// occlusion texture's gba channels. Requires the ground-truth method's
/// horizon mode; the bitmask and obscurance estimators have no bent normal.
bool ambientOcclusionCarriesBentNormals(AmbientOcclusionSettings settings) =>
    settings.enabled &&
    settings.method == AmbientOcclusionMethod.groundTruth &&
    !settings.visibilityBitmask &&
    settings.bentNormals;

/// Whether the occlusion chain gathers screen-space indirect light, which
/// switches its targets to half-float with radiance in rgb and visibility
/// in a. Requires the ground-truth method's visibility bitmask.
bool ambientOcclusionCarriesIndirectLight(AmbientOcclusionSettings settings) =>
    settings.enabled &&
    settings.method == AmbientOcclusionMethod.groundTruth &&
    settings.visibilityBitmask &&
    settings.indirectLight > 0.0;

Size2D ambientOcclusionTargetSize(
  Size2D dimensions,
  AmbientOcclusionSettings settings,
) {
  if (!settings.halfResolution) {
    return dimensions;
  }
  return halfResolutionSize(dimensions);
}

// Two triangles of NDC positions covering the screen (6 vec2s), shared by
// the occlusion passes.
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
// edges anyway, so it is always sampled with nearest filtering.
final gpu.SamplerOptions _nearestClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.nearest,
  magFilter: gpu.MinMagFilter.nearest,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Evaluates screen-space ambient occlusion over the camera linear-depth
/// target and publishes the raw (unblurred) occlusion for [SsaoBlurPass].
///
/// A single full-screen fragment pass, no compute. The fragment shader is
/// selected by [AmbientOcclusionSettings.method]; see
/// `flutter_scene_ssao.frag` and `flutter_scene_gtao.frag` for the
/// algorithms.
class SsaoPass extends RenderGraphPass {
  SsaoPass({
    required Size2D dimensions,
    required AmbientOcclusionSettings settings,
    required ProjectionParams projection,
    Vector3? contactDirectionView,
    double contactDistance = 0.0,
    gpu.Texture? sceneRadiance,
    Matrix4? ssgiReprojection,
    int temporalNoiseFrame = 0,
    Matrix4? viewToWorld,
    DirectionalLight? directionalLight,
    Vector3? directionalLightDirection,
    List<ShadowCascade> cascades = const [],
  }) : _dimensions = dimensions,
       _settings = settings,
       _projection = projection,
       _contactDirectionView = contactDirectionView,
       _contactDistance = contactDistance,
       _sceneRadiance = sceneRadiance,
       _ssgiReprojection = ssgiReprojection,
       _temporalNoiseFrame = temporalNoiseFrame,
       _viewToWorld = viewToWorld,
       _directionalLight = directionalLight,
       _directionalLightDirection = directionalLightDirection,
       _cascades = cascades;

  final Size2D _dimensions;
  final AmbientOcclusionSettings _settings;
  final ProjectionParams _projection;

  // View-space direction toward the sun and the march distance for the
  // contact-shadow term; distance 0 leaves it off.
  final Vector3? _contactDirectionView;
  final double _contactDistance;

  // Last frame's scene color for the indirect-light gather, or null on the
  // first frame (a black placeholder stands in).
  final gpu.Texture? _sceneRadiance;

  // Maps the gather's view-space positions to the radiance history's clip
  // space (last frame's view-projection times the current view-to-world).
  final Matrix4? _ssgiReprojection;

  // Shifts the sampling noise per frame so TAA accumulates more directions.
  // 0 keeps it fixed.
  final int _temporalNoiseFrame;

  // The light whose shadow this pass evaluates in screen space, its cascades,
  // and the camera-to-world transform, or null to evaluate none.
  final Matrix4? _viewToWorld;
  final DirectionalLight? _directionalLight;
  final Vector3? _directionalLightDirection;
  final List<ShadowCascade> _cascades;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _obscuranceShader =
      baseShaderLibrary['SsaoFragment']!;
  static final gpu.Shader _groundTruthShader =
      baseShaderLibrary['GtaoFragment']!;
  static final gpu.Shader _downsampleShader =
      baseShaderLibrary['DepthDownsampleFragment']!;

  // The depth mip chain stores single-channel fp32 linear depth, matching
  // DepthPrepass's depth-only target and DepthDownsampleFragment's red output.
  static const gpu.PixelFormat _depthFormat = gpu.PixelFormat.r32Float;

  @override
  String get name => 'SsaoPass';

  // Downsamples [source] into a half-size (rounded down) depth level, taking
  // source texel (2x, 2y) or, with [rotatedGrid], the rotated-grid subsample.
  gpu.Texture _downsampleDepth(
    RenderGraphContext context,
    gpu.CommandBuffer commandBuffer,
    gpu.Texture source,
    int width,
    int height, {
    required int level,
    bool rotatedGrid = true,
    bool scoped = false,
    gpu.PixelFormat format = _depthFormat,
  }) {
    final descriptor = TransientTextureDescriptor.color(
      width: width,
      height: height,
      format: format,
      debugName: 'depth_mip_$level',
    );
    final target = scoped
        ? context.texturePool.acquireScoped(descriptor)
        : context.texturePool.acquire(descriptor);
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, _downsampleShader));
    renderPass.setColorBlendEnable(false);
    bindVertexBufferCompat(renderPass, _fullscreenQuad(), 6);
    renderPass.bindTexture(
      _downsampleShader.cachedUniformSlot('source'),
      source,
      sampler: _nearestClamp,
    );
    final info = Float32List(4)..[0] = rotatedGrid ? 1.0 : 0.0;
    renderPass.bindUniform(
      _downsampleShader.cachedUniformSlot('DownsampleInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(info)),
    );
    drawCompat(renderPass, 6);
    return target;
  }

  @override
  void execute(RenderGraphContext context) {
    final linearDepth = context.blackboard.require<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );

    final aoSize = ambientOcclusionTargetSize(_dimensions, _settings);
    final aoWidth = aoSize.width.toInt();
    final aoHeight = aoSize.height.toInt();
    final aoActive = _settings.enabled;
    final groundTruth =
        aoActive && _settings.method == AmbientOcclusionMethod.groundTruth;
    final indirect = ambientOcclusionCarriesIndirectLight(_settings);
    final hasNormals =
        groundTruth && linearDepth.format == gpu.PixelFormat.r32g32b32a32Float;
    final baseDepthFormat = hasNormals
        ? gpu.PixelFormat.r32g32b32a32Float
        : _depthFormat;
    final mipDepthFormat = (hasNormals && indirect)
        ? gpu.PixelFormat.r32g32b32a32Float
        : _depthFormat;

    final commandBuffer = context.beginCommandBuffer();

    // The base depth for the occlusion pass must match the pass resolution
    // (aoWidth x aoHeight) 1:1. When the depth prepass runs at full resolution
    // (e.g. for TAA, SSR, or irradiance fields), downsample it to the pass size so
    // nearest-filtered lookups land on exact texel centers instead of texel
    // seams between adjacent fragments. A fixed texel keeps planes planar;
    // [depthUv] maps each base texel to the screen UV it was taken from.
    final subsampled =
        linearDepth.width != aoWidth || linearDepth.height != aoHeight;
    final baseDepth = subsampled
        ? _downsampleDepth(
            context,
            commandBuffer,
            linearDepth,
            aoWidth,
            aoHeight,
            level: 0,
            rotatedGrid: false,
            format: baseDepthFormat,
          )
        : linearDepth;
    final depthUv = subsampled
        ? <double>[
            2.0 * aoWidth / linearDepth.width,
            2.0 * aoHeight / linearDepth.height,
            -0.5 / linearDepth.width,
            -0.5 / linearDepth.height,
          ]
        : const <double>[1.0, 1.0, 0.0, 0.0];

    // Build the depth mip chain from baseDepth so the occlusion samples a
    // coarser level the further each tap reaches. When disabled the three slots
    // reuse baseDepth and the shader stays at level 0.
    var mip1 = baseDepth;
    var mip2 = baseDepth;
    var mip3 = baseDepth;
    var mipLevels = 1;
    if (_settings.depthMipChain) {
      mip1 = _downsampleDepth(
        context,
        commandBuffer,
        baseDepth,
        halfResolutionDimension(aoWidth),
        halfResolutionDimension(aoHeight),
        level: 1,
        scoped: true,
        format: mipDepthFormat,
      );
      mip2 = _downsampleDepth(
        context,
        commandBuffer,
        mip1,
        math.max(1, aoWidth ~/ 4),
        math.max(1, aoHeight ~/ 4),
        level: 2,
        scoped: true,
        format: mipDepthFormat,
      );
      mip3 = _downsampleDepth(
        context,
        commandBuffer,
        mip2,
        math.max(1, aoWidth ~/ 8),
        math.max(1, aoHeight ~/ 8),
        level: 3,
        scoped: true,
        format: mipDepthFormat,
      );
      mipLevels = 4;
    }
    final occlusion = context.texturePool.acquireScoped(
      TransientTextureDescriptor.color(
        width: aoWidth,
        height: aoHeight,
        format: _aoIntermediateFormat,
        debugName: 'ssao_raw',
      ),
    );

    final fragmentShader = groundTruth ? _groundTruthShader : _obscuranceShader;

    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: occlusion)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, fragmentShader));
    renderPass.setColorBlendEnable(false);
    bindVertexBufferCompat(renderPass, _fullscreenQuad(), 6);

    final projection = _projection;
    // Pixels per world unit at depth 1 (at any depth for an orthographic
    // camera), used to project the world radius to a screen-space disk. Based
    // on the occlusion target's own height.
    final projScale = aoHeight / (2.0 * projection.scaleY);

    // The ground-truth path appends the mat4 reprojection for the
    // indirect-light history sample and a trailing params4 vector for normal
    // availability; both end with the projection offset and depth UV map, and
    // the obscurance path then adds the sun's shadow block.
    final offsetIndex = groundTruth ? 40 : 24;
    final info = Float32List(offsetIndex + (groundTruth ? 12 : 108))
      ..[0] = aoWidth.toDouble()
      ..[1] = aoHeight.toDouble()
      ..[2] = 1.0 / aoWidth
      ..[3] = 1.0 / aoHeight
      ..[4] = projection.scaleX
      ..[5] = projection.scaleY
      ..[6] = projection.near
      ..[7] = projection.far
      ..[offsetIndex] = projection.offsetX
      ..[offsetIndex + 1] = projection.offsetY
      ..[offsetIndex + 2] = projection.orthographicFlag
      ..[offsetIndex + 3] = (_temporalNoiseFrame % _kTemporalNoiseCycle)
          .toDouble()
      ..setRange(offsetIndex + 4, offsetIndex + 8, depthUv);
    if (groundTruth) {
      info[offsetIndex + 8] = hasNormals ? 1.0 : 0.0;
    }
    if (groundTruth) {
      // Must match the GtaoInfo layout in flutter_scene_gtao.frag.
      info
        ..[8] = _settings.radius
        ..[9] = _settings.intensity
        ..[10] = _settings.power
        ..[11] = projScale
        ..[12] = _settings.sliceCount.clamp(1, 8).toDouble()
        ..[13] = _settings.stepsPerSlice.clamp(1, 8).toDouble()
        ..[14] = mipLevels.toDouble()
        ..[15] = _settings.thicknessHeuristic.clamp(0.0, 1.0)
        ..[16] = _settings.visibilityBitmask ? 1.0 : 0.0
        ..[17] = _settings.thickness
        ..[18] = ambientOcclusionCarriesBentNormals(_settings) ? 1.0 : 0.0
        ..[19] = indirect ? _settings.indirectLight : 0.0;
    } else {
      // Must match the SsaoInfo layout in flutter_scene_ssao.frag. With
      // occlusion disabled (a contact-shadow-only chain) the sampling zeroes
      // out and the shader returns full visibility.
      info
        ..[8] = _settings.radius
        ..[9] = _settings.bias
        ..[10] = aoActive ? _settings.intensity : 0.0
        ..[11] = projScale
        ..[12] = aoActive ? _settings.sampleCount.toDouble() : 0.0
        ..[13] = mipLevels.toDouble()
        ..[14] = _settings.horizonAngle
        ..[15] = _settings.power
        ..[16] = aoActive ? _settings.detail : 0.0;
    }
    final contactDirection = _contactDirectionView;
    if (contactDirection != null && _contactDistance > 0.0) {
      info
        ..[20] = contactDirection.x
        ..[21] = contactDirection.y
        ..[22] = contactDirection.z
        ..[23] = _contactDistance;
    }
    if (groundTruth) {
      // Identity reprojects nothing sensible, but the history is a black
      // placeholder whenever the matrix is absent, so the sample is moot.
      (_ssgiReprojection ?? Matrix4.identity()).copyIntoArray(info, 24);
    }
    gpu.Texture? shadowMap;
    final light = _directionalLight;
    final viewToWorld = _viewToWorld;
    if (!groundTruth &&
        light != null &&
        viewToWorld != null &&
        _cascades.isNotEmpty) {
      shadowMap = context.blackboard.get<gpu.Texture>(kShadowMapBlackboardKey);
      final atlas = context.blackboard.get<ShadowAtlasLayout>(
        kShadowAtlasLayoutBlackboardKey,
      );
      if (shadowMap != null) {
        final toSun = -(_directionalLightDirection ?? light.direction)
            .normalized();
        final count = math.min(_cascades.length, 4);
        final res = atlas != null && atlas.cascadeResolution > 0
            ? atlas.cascadeResolution
            : light.shadowMapResolution;
        final extent = atlas?.cascadeUvExtent ?? Vector2(1.0, 1.0);
        info
          ..[32] = toSun.x
          ..[33] = toSun.y
          ..[34] = toSun.z
          ..[35] = count.toDouble()
          ..[36] = light.shadowDepthBias
          ..[37] = light.shadowNormalBias
          ..[38] = light.shadowSoftness
          ..[39] = light.shadowFadeRange
          ..[40] = res > 0 ? 1.0 / res : 0.0
          ..[41] = extent.x
          ..[42] = extent.y
          ..[43] = (atlas?.cascadeColumns ?? 1).toDouble()
          ..[48] = _cascades[count - 1].splitDistance
          ..[49] = light.shadowStrength
          ..[50] = light.cascadeOverlap;
        viewToWorld.copyIntoArray(info, 52);
        for (var c = 0; c < count; c++) {
          info[44 + c] = _cascades[c].boxSize;
          _cascades[c].lightSpaceMatrix.copyIntoArray(info, 68 + c * 16);
        }
      }
    }
    renderPass.bindUniform(
      fragmentShader.cachedUniformSlot(groundTruth ? 'GtaoInfo' : 'SsaoInfo'),
      context.transientsBuffer.emplace(ByteData.sublistView(info)),
    );
    renderPass.bindTexture(
      fragmentShader.cachedUniformSlot('depth_mip1'),
      mip1,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragmentShader.cachedUniformSlot('depth_mip2'),
      mip2,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragmentShader.cachedUniformSlot('depth_mip3'),
      mip3,
      sampler: _nearestClamp,
    );
    renderPass.bindTexture(
      fragmentShader.cachedUniformSlot('linear_depth'),
      baseDepth,
      sampler: _nearestClamp,
    );
    if (!groundTruth) {
      renderPass.bindTexture(
        fragmentShader.cachedUniformSlot('shadow_map'),
        shadowMap ?? Material.getWhitePlaceholderTexture(),
        sampler: _nearestClamp,
      );
    }
    if (groundTruth) {
      renderPass.bindTexture(
        fragmentShader.cachedUniformSlot('scene_radiance'),
        _sceneRadiance ?? Material.getBlackPlaceholderTexture(),
        sampler: _linearClamp,
      );
    }
    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);
    if (_settings.depthMipChain) {
      context.texturePool.releaseScoped(mip1);
      context.texturePool.releaseScoped(mip2);
      context.texturePool.releaseScoped(mip3);
    }

    context.blackboard.set(kSsaoDepthBlackboardKey, baseDepth);
    context.blackboard.set(_kSsaoRawBlackboardKey, occlusion);
  }
}

/// Denoises the raw occlusion with a 2D depth-aware (bilateral) blur and
/// publishes the result under [kSsaoTextureBlackboardKey].
///
/// See `flutter_scene_ssao_blur.frag`.
class SsaoBlurPass extends RenderGraphPass {
  SsaoBlurPass({
    required Size2D dimensions,
    required AmbientOcclusionSettings settings,
    bool orthographic = false,
    SvgfHistoryState? svgfState,
    Matrix4? currentToPreviousViewProjection,
    ProjectionParams? projection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
    bool carriesSunShadow = false,
  }) : _dimensions = dimensions,
       _settings = settings,
       _orthographic = orthographic,
       _svgfState = svgfState,
       _currentToPreviousViewProjection = currentToPreviousViewProjection,
       _projection = projection,
       _currentJitterNdc = currentJitterNdc,
       _previousJitterNdc = previousJitterNdc,
       _carriesSunShadow = carriesSunShadow;

  final Size2D _dimensions;
  final AmbientOcclusionSettings _settings;

  // Whether b carries the sun's shadow-map shadow, for the final pass to merge
  // into g.
  final bool _carriesSunShadow;

  // Whether the depth is from an orthographic camera, where planes are
  // linear in depth rather than in its reciprocal.
  final bool _orthographic;
  final SvgfHistoryState? _svgfState;
  final Matrix4? _currentToPreviousViewProjection;
  final ProjectionParams? _projection;
  final Vector2? _currentJitterNdc;
  final Vector2? _previousJitterNdc;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _fragmentShader =
      baseShaderLibrary['SsaoBlurFragment']!;

  @override
  String get name => 'SsaoBlurPass';

  @override
  void execute(RenderGraphContext context) {
    final raw = context.blackboard.require<gpu.Texture>(_kSsaoRawBlackboardKey);
    final linearDepth =
        context.blackboard.get<gpu.Texture>(kSsaoDepthBlackboardKey) ??
        context.blackboard.require<gpu.Texture>(kLinearDepthBlackboardKey);

    final aoSize = ambientOcclusionTargetSize(_dimensions, _settings);
    final aoWidth = aoSize.width.toInt();
    final aoHeight = aoSize.height.toInt();
    final blurFormat = ambientOcclusionCarriesIndirectLight(_settings)
        ? gpu.PixelFormat.r16g16b16a16Float
        : _aoFormat;

    final svgfState = _svgfState;
    final currentToPrev = _currentToPreviousViewProjection;
    final projection = _projection;
    if (_settings.temporalDenoise &&
        svgfState != null &&
        currentToPrev != null &&
        projection != null) {
      final indirect = ambientOcclusionCarriesIndirectLight(_settings);
      final bent = ambientOcclusionCarriesBentNormals(_settings);
      final packMode = indirect
          ? SvgfOutputPackMode.ssgiAlphaDither
          : bent
          ? SvgfOutputPackMode.aoBentNormal
          : SvgfOutputPackMode.aoDepthPack;
      final velocity = context.blackboard.get<gpu.Texture>(
        kVelocityBlackboardKey,
      );
      final denoised = executeSvgfDenoise(
        context: context,
        rawSignal: raw,
        linearDepth: linearDepth,
        velocityTexture: velocity,
        history: svgfState,
        config: SvgfDenoiseConfig(
          temporalBlend: _settings.temporalBlend,
          iterations: _settings.denoiseIterations,
          hasNormals: linearDepth.format == gpu.PixelFormat.r32g32b32a32Float,
          lumaMode: indirect ? SvgfLumaMode.rgb : SvgfLumaMode.red,
          finalPackMode: packMode,
          finalFormat: blurFormat,
        ),
        currentToPreviousViewProjection: currentToPrev,
        projection: projection,
        currentJitterNdc: _currentJitterNdc,
        previousJitterNdc: _previousJitterNdc,
        debugPrefix: 'ao',
      );
      context.texturePool.releaseScoped(raw);
      context.blackboard.set(kSsaoTextureBlackboardKey, denoised);
      return;
    }

    // The floor of the blur's depth tolerance, which is otherwise relative to
    // depth. Keeps close-up and orthographic surfaces filtering.
    final depthScale = math.max(_settings.radius * 0.05, 1e-3);

    gpu.Texture blur(
      gpu.Texture source,
      double axisX,
      double axisY, {
      required bool finalPass,
      required String debugName,
    }) {
      final target = context.texturePool.acquireScoped(
        TransientTextureDescriptor.color(
          width: aoWidth,
          height: aoHeight,
          format: finalPass ? blurFormat : _aoIntermediateFormat,
          debugName: debugName,
        ),
      );
      final commandBuffer = context.beginCommandBuffer();
      final renderPass = commandBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
      );
      renderPass.bindPipeline(resolvePipeline(_vertexShader, _fragmentShader));
      renderPass.setColorBlendEnable(false);
      bindVertexBufferCompat(renderPass, _fullscreenQuad(), 6);

      // Must match the BlurInfo layout in flutter_scene_ssao_blur.frag.
      final info = Float32List(12)
        ..[0] = 1.0 / aoWidth
        ..[1] = 1.0 / aoHeight
        ..[2] = depthScale
        ..[3] = finalPass ? 1.0 : 0.0
        ..[4] = axisX
        ..[5] = axisY
        ..[6] = ambientOcclusionCarriesBentNormals(_settings) ? 1.0 : 0.0
        ..[7] = _ambientOcclusionPacksDepth(_settings) ? 1.0 : 0.0
        ..[8] = _orthographic ? 1.0 : 0.0
        ..[9] = ambientOcclusionCarriesIndirectLight(_settings) ? 1.0 : 0.0
        ..[10] = _carriesSunShadow ? 1.0 : 0.0;
      renderPass.bindUniform(
        _fragmentShader.cachedUniformSlot('BlurInfo'),
        context.transientsBuffer.emplace(ByteData.sublistView(info)),
      );
      renderPass.bindTexture(
        _fragmentShader.cachedUniformSlot('ao_texture'),
        source,
        sampler: _linearClamp,
      );
      renderPass.bindTexture(
        _fragmentShader.cachedUniformSlot('linear_depth'),
        linearDepth,
        sampler: _nearestClamp,
      );
      drawCompat(renderPass, 6);
      context.finishCommandBuffer(commandBuffer);
      return target;
    }

    final horizontal = blur(
      raw,
      1.0,
      0.0,
      finalPass: false,
      debugName: 'ssao_blurred_horizontal',
    );
    context.texturePool.releaseScoped(raw);
    final blurred = blur(
      horizontal,
      0.0,
      1.0,
      finalPass: true,
      debugName: 'ssao_blurred',
    );
    context.texturePool.releaseScoped(horizontal);

    context.blackboard.set(kSsaoTextureBlackboardKey, blurred);
  }
}

/// Copies the frame's scene color into a scene-owned history texture for
/// next frame's indirect-light gather. The target is owned by the caller
/// (not the transient pool), so holding it across frames is safe.
class SceneColorHistoryPass extends RenderGraphPass {
  SceneColorHistoryPass({
    required this.current,
    required this.store,
    this.targetSize,
  });

  /// The history texture from previous frames, reused when sizes match.
  final gpu.Texture? current;

  /// Receives the texture holding this frame's color.
  final void Function(gpu.Texture) store;

  /// Optional reduced resolution for the history texture (e.g. matching
  /// half-resolution SSGI). Defaults to the source scene color's size.
  final Size2D? targetSize;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyShader = baseShaderLibrary['CopyFragment']!;

  @override
  String get name => 'SceneColorHistoryPass';

  @override
  void execute(RenderGraphContext context) {
    final source = context.blackboard.get<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    if (source == null) {
      return;
    }
    final targetWidth = math.max(1, targetSize?.width.toInt() ?? source.width);
    final targetHeight = math.max(
      1,
      targetSize?.height.toInt() ?? source.height,
    );
    var target = current;
    if (target == null ||
        target.width != targetWidth ||
        target.height != targetHeight) {
      target = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        targetWidth,
        targetHeight,
        format: gpu.PixelFormat.r16g16b16a16Float,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: true,
      );
    }
    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    renderPass.bindPipeline(resolvePipeline(_vertexShader, _copyShader));
    renderPass.setColorBlendEnable(false);
    bindVertexBufferCompat(renderPass, _fullscreenQuad(), 6);
    renderPass.bindTexture(
      _copyShader.cachedUniformSlot('source_texture'),
      source,
      sampler: (targetWidth != source.width || targetHeight != source.height)
          ? _linearClamp
          : _nearestClamp,
    );
    drawCompat(renderPass, 6);
    context.finishCommandBuffer(commandBuffer);
    store(target);
  }
}
