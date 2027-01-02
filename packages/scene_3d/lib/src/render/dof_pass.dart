import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/shader_chunks.dart' show ShaderChunk;
import 'package:scene_3d/src/render/render_pass_compat.dart';

import 'package:scene_3d/src/depth_of_field.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/depth_prepass.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/scene_pass.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/scene_encoder.dart' show resolvePipelineOrDefer;
import 'package:scene_3d/src/render/uniform_slots.dart';

const gpu.PixelFormat _hdrFormat = gpu.PixelFormat.r16g16b16a16Float;

/// Applies depth of field to the linear HDR scene color: a half-resolution
/// CoC/downsample, near-field CoC dilation, a bokeh gather over a
/// CPU-precomputed aperture kernel, an optional noise postfilter, and a
/// full-resolution composite. Reads the scene color and the camera linear
/// depth from the blackboard and republishes the composited scene color, so
/// bloom and the resolve see the defocused image (bokeh highlights still
/// bloom). Fragment passes only; see `notes/rendering/depth_of_field_design.md`
/// in the development root for the design and survey behind it.
class DofPass extends RenderGraphPass {
  @override
  List<String> get shaderChunks => const [ShaderChunk.depthOfField];

  DofPass({
    required DepthOfField settings,
    required Size2D dimensions,
    required ProjectionParams projection,
    double exposure = 1.0,
    gpu.Texture? autoExposureFactor,
  }) : _settings = settings,
       _dimensions = dimensions,
       _projection = projection,
       _exposure = exposure,
       _autoExposureFactor = autoExposureFactor;

  final DepthOfField _settings;
  final Size2D _dimensions;
  final ProjectionParams _projection;
  final double _exposure;
  final gpu.Texture? _autoExposureFactor;

  static final gpu.Shader _vertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _cocShader = baseShaderLibrary['DofCocFragment']!;
  static final gpu.Shader _dilateShader =
      baseShaderLibrary['DofDilateFragment']!;
  static final gpu.Shader _gatherShader =
      baseShaderLibrary['DofGatherFragment']!;
  static final gpu.Shader _postFilterShader =
      baseShaderLibrary['DofPostFilterFragment']!;
  static final gpu.Shader _compositeShader =
      baseShaderLibrary['DofCompositeFragment']!;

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

  // Linear depth is fp32: devices without float32 linear filtering cannot
  // filter it, and depth must not be interpolated across silhouette edges.
  static final gpu.SamplerOptions depthSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  @override
  String get name => 'DofPass';

  @override
  void execute(RenderGraphContext context) {
    final scene = context.blackboard.require<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    final depth = context.blackboard.require<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );

    final fullWidth = _dimensions.width.toInt();
    final fullHeight = _dimensions.height.toInt();
    final halfWidth = halfResolutionDimension(fullWidth);
    final halfHeight = halfResolutionDimension(fullHeight);

    final cocPipeline = resolvePipelineOrDefer(_vertexShader, _cocShader);
    final dilatePipeline = !_settings.backgroundOnly
        ? resolvePipelineOrDefer(_vertexShader, _dilateShader)
        : null;
    final gatherPipeline = resolvePipelineOrDefer(_vertexShader, _gatherShader);
    final postFilterPipeline = _settings.usePostFilter
        ? resolvePipelineOrDefer(_vertexShader, _postFilterShader)
        : null;
    final compositePipeline = resolvePipelineOrDefer(
      _vertexShader,
      _compositeShader,
    );
    if (cocPipeline == null ||
        (!_settings.backgroundOnly && dilatePipeline == null) ||
        gatherPipeline == null ||
        (_settings.usePostFilter && postFilterPipeline == null) ||
        compositePipeline == null) {
      return;
    }

    gpu.Texture acquire(String debugName, {bool half = true}) {
      return context.texturePool.acquireScoped(
        TransientTextureDescriptor.color(
          width: half ? halfWidth : fullWidth,
          height: half ? halfHeight : fullHeight,
          format: _hdrFormat,
          debugName: debugName,
        ),
      );
    }

    final commandBuffer = context.beginCommandBuffer();

    // 1. Half-res downsample + signed CoC (in half-res pixel radii).
    final cocColor = acquire('dof_coc_color');
    // An orthographic camera stands in the perspective lens that frames the
    // same height at the focus distance.
    final projection = _projection;
    final fovRadiansY =
        2.0 *
        math.atan(
          projection.orthographic
              ? projection.scaleY / math.max(_settings.focusDistance, 1e-4)
              : projection.scaleY,
        );
    final (focusNear, focusFar) = _settings.resolveFocusRange();
    final highlightBoost = math.max(_settings.highlightBoost, 0.0);
    final highlightThreshold = math.max(_settings.highlightThreshold, 0.0);
    final cocInfo = Float32List(16)
      ..[0] = _settings.cocScale(fovRadiansY, halfHeight.toDouble())
      ..[1] = _settings.focusDistance
      ..[2] = _settings.maxForegroundBlur
      ..[3] = _settings.maxBackgroundBlur
      ..[4] = 1.0 / fullWidth
      ..[5] = 1.0 / fullHeight
      ..[6] = projection.orthographicFlag
      ..[8] = focusNear
      ..[9] = focusFar
      ..[10] = _settings.backgroundOnly ? 1.0 : 0.0
      ..[12] = highlightBoost
      ..[13] = highlightThreshold
      ..[14] = _exposure > 0.0 ? _exposure : 1.0;
    final exposureFactor =
        _autoExposureFactor ?? Material.getWhitePlaceholderTexture();
    _draw(
      context,
      commandBuffer,
      _cocShader,
      pipeline: cocPipeline,
      target: cocColor,
      uniforms: {'CocInfo': cocInfo},
      textures: {
        'scene_color': scene,
        'linear_depth': depth,
        'exposure_factor': exposureFactor,
      },
      samplers: {'linear_depth': depthSampler, 'exposure_factor': depthSampler},
    );

    // 1b. Quarter-res energy-conserving mip (linear 2x2 RGB + min CoC) so wide
    // bokeh gathers do not undersample small bright highlights into sparse tap
    // stars.
    final quarterWidth = halfResolutionDimension(halfWidth);
    final quarterHeight = halfResolutionDimension(halfHeight);
    final cocQuarter = context.texturePool.acquireScoped(
      TransientTextureDescriptor.color(
        width: quarterWidth,
        height: quarterHeight,
        format: _hdrFormat,
        debugName: 'dof_coc_quarter',
      ),
    );
    final quarterInfo = Float32List(16)
      ..[4] = 1.0 / halfWidth
      ..[5] = 1.0 / halfHeight
      ..[11] =
          1.0 // downsampleMip = true
      ..[12] = highlightBoost
      ..[13] = highlightThreshold
      ..[14] = _exposure > 0.0 ? _exposure : 1.0;
    _draw(
      context,
      commandBuffer,
      _cocShader,
      pipeline: cocPipeline,
      target: cocQuarter,
      uniforms: {'CocInfo': quarterInfo},
      textures: {
        'scene_color': cocColor,
        'linear_depth': depth,
        'exposure_factor': exposureFactor,
      },
      samplers: {'linear_depth': depthSampler, 'exposure_factor': depthSampler},
    );

    // 2. Near-field CoC dilation, so foreground blur crosses silhouettes: the
    // largest near CoC within the foreground radius, horizontally then
    // vertically. Skipped entirely in backgroundOnly mode.
    gpu.Texture? nearCoc;
    if (!_settings.backgroundOnly) {
      final nearRow = acquire('dof_near_coc_row');
      final dilated = acquire('dof_near_coc');
      final radius = _settings.maxForegroundBlur;
      _draw(
        context,
        commandBuffer,
        _dilateShader,
        pipeline: dilatePipeline!,
        target: nearRow,
        uniforms: {
          'DilateInfo': Float32List(4)
            ..[0] = radius
            ..[1] = 1.0 / halfWidth,
        },
        textures: {'coc_color': cocColor},
      );
      _draw(
        context,
        commandBuffer,
        _dilateShader,
        pipeline: dilatePipeline,
        target: dilated,
        uniforms: {
          'DilateInfo': Float32List(4)
            ..[0] = radius
            ..[2] = 1.0 / halfHeight
            ..[3] = 1,
        },
        textures: {'coc_color': nearRow},
      );
      context.texturePool.releaseScoped(nearRow);
      nearCoc = dilated;
    }

    // 3. The bokeh gather. The kernel block is memoized on the settings
    // object against the shape parameters (this pass is rebuilt every frame),
    // so per frame this is one transient upload.
    final gathered = acquire('dof_gather');
    _draw(
      context,
      commandBuffer,
      _gatherShader,
      pipeline: gatherPipeline,
      target: gathered,
      uniforms: {
        'GatherInfo': _settings.gatherInfoBlock(halfWidth, halfHeight),
      },
      textures: {
        'coc_color': cocColor,
        'coc_quarter': cocQuarter,
        'near_coc': nearCoc ?? cocColor,
      },
    );
    context.texturePool.releaseScoped(cocColor);
    context.texturePool.releaseScoped(cocQuarter);
    if (nearCoc != null) {
      context.texturePool.releaseScoped(nearCoc);
    }

    // 4. Postfilter (skipped on the low tier).
    var dof = gathered;
    if (_settings.usePostFilter) {
      final filtered = acquire('dof_postfilter');
      final postInfo = Float32List(4)
        ..[0] = 1.0 / halfWidth
        ..[1] = 1.0 / halfHeight;
      _draw(
        context,
        commandBuffer,
        _postFilterShader,
        pipeline: postFilterPipeline!,
        target: filtered,
        uniforms: {'PostFilterInfo': postInfo},
        textures: {'dof_texture': dof},
      );
      context.texturePool.releaseScoped(dof);
      dof = filtered;
    }

    // 5. Full-res composite over the sharp scene, republished as the scene
    // color for bloom and the resolve.
    final output = acquire('dof_output', half: false);
    _draw(
      context,
      commandBuffer,
      _compositeShader,
      pipeline: compositePipeline,
      target: output,
      textures: {'scene_color': scene, 'dof_texture': dof},
    );
    context.finishCommandBuffer(commandBuffer);
    context.texturePool.releaseScoped(dof);
    context.texturePool.releaseScoped(scene);
    context.blackboard.set(kSceneColorBlackboardKey, output);
  }

  /// One fullscreen fragment pass into [target].
  void _draw(
    RenderGraphContext context,
    gpu.CommandBuffer commandBuffer,
    gpu.Shader fragment, {
    required gpu.RenderPipeline pipeline,
    required gpu.Texture target,
    Map<String, Float32List> uniforms = const {},
    Map<String, gpu.Texture> textures = const {},
    Map<String, gpu.SamplerOptions> samplers = const {},
  }) {
    final renderPass = commandBuffer.createRenderPass(
      gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
    );
    renderPass.bindPipeline(pipeline);
    renderPass.setColorBlendEnable(false);
    renderPass.setCullMode(gpu.CullMode.none);
    bindVertexBufferCompat(renderPass, _quadView, 6);
    for (final entry in uniforms.entries) {
      renderPass.bindUniform(
        fragment.cachedUniformSlot(entry.key),
        context.transientsBuffer.emplace(ByteData.sublistView(entry.value)),
      );
    }
    for (final entry in textures.entries) {
      renderPass.bindTexture(
        fragment.cachedUniformSlot(entry.key),
        entry.value,
        sampler: samplers[entry.key] ?? _linearClamp,
      );
    }
    drawCompat(renderPass, 6);
  }
}
