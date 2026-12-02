import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/render/render_pass_compat.dart';
import 'package:scene_world_3d/src/render/frame_transients.dart';
import 'package:scene_world_3d/src/render/render_graph.dart';
import 'package:scene_world_3d/src/render/scene_color_blit_pass.dart';
import 'package:scene_world_3d/src/render/scene_pass.dart';
import 'package:scene_world_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_world_3d/src/render/shadow_pass.dart';
import 'package:scene_world_3d/src/render/uniform_slots.dart';
import 'package:scene_world_3d/src/scene_encoder.dart' show resolvePipeline;
import 'package:scene_world_3d/src/shaders.dart';

final gpu.DeviceBuffer _planarMipQuad = gpu.gpuContext
    .createDeviceBufferWithCopy(
      ByteData.sublistView(
        Float32List.fromList(<double>[
          -1.0, -1.0, 1.0, -1.0, -1.0, 1.0, //
          -1.0, 1.0, 1.0, -1.0, 1.0, 1.0, //
        ]),
      ),
    );
final gpu.BufferView _planarMipQuadView = gpu.BufferView(
  _planarMipQuad,
  offsetInBytes: 0,
  lengthInBytes: 6 * 2 * 4,
);
final gpu.SamplerOptions _planarMipLinearClamp = gpu.SamplerOptions(
  minFilter: gpu.MinMagFilter.linear,
  magFilter: gpu.MinMagFilter.linear,
  widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
  heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
);

/// Computes the usable mip count for a planar reflection capture of [width] x
/// [height] capped by [requestedLevels] (clamped to `2..6`).
int planarReflectionMipCount(int width, int height, int requestedLevels) {
  final target = requestedLevels.clamp(2, 6);
  var w = width;
  var h = height;
  var count = 1;
  while (count < target && (w > 1 || h > 1)) {
    w = math.max(1, w >> 1);
    h = math.max(1, h >> 1);
    count++;
  }
  return count;
}

/// Renders one planar reflection group's mirrored scene capture.
///
/// Runs inside the primary view's render graph, after the shadow pass (whose
/// atlas the capture reuses) and before the view's own scene work, so the
/// mirror surface samples this frame's capture. The capture is a bare scene
/// submission: the mirrored [ScenePass] (with planar reflections suppressed,
/// so captures never nest) followed by a blit of its linear HDR color into
/// the group's capture texture. No screen-space post-processing runs inside
/// a capture.
// TODO(planar-capture-inputs): captures produce no scene-color snapshot or
// depth prepass, so materials sampling those engine inputs read their inert
// fallbacks inside a mirror (refraction shows black, depth fades vanish).
class PlanarReflectionCapturePass extends RenderGraphPass {
  PlanarReflectionCapturePass({
    required ScenePass scenePass,
    required gpu.Texture output,
    required TransientTexturePool pool,
    required Object groupKey,
    required int layerMask,
    required Size2D dimensions,
    int mipCount = 1,
  }) : _scenePass = scenePass,
       _output = output,
       _pool = pool,
       _groupKey = groupKey,
       _layerMask = layerMask,
       _dimensions = dimensions,
       _mipCount = mipCount;

  final ScenePass _scenePass;
  final gpu.Texture _output;
  final TransientTexturePool _pool;
  final Object _groupKey;
  final int _layerMask;
  final Size2D _dimensions;
  final int _mipCount;

  /// Number of mip levels populated on [output] (`1` for a sharp mirror).
  @visibleForTesting
  int get mipCount => _mipCount;

  /// The reflection group this capture serves (a shared group id, or the
  /// reflector component for an ungrouped one).
  @visibleForTesting
  Object get groupKey => _groupKey;

  /// The layer mask selecting what renders into the capture.
  @visibleForTesting
  int get layerMask => _layerMask;

  /// The capture resolution in pixels.
  @visibleForTesting
  Size2D get dimensions => _dimensions;

  /// The texture the capture renders into (the texture mirror materials
  /// sample this frame).
  @visibleForTesting
  gpu.Texture get output => _output;

  /// The capture's inner scene pass.
  @visibleForTesting
  ScenePass get scenePass => _scenePass;

  @override
  String get name => 'PlanarReflectionCapturePass';

  @override
  void execute(RenderGraphContext context) {
    _pool.beginFrame();
    // The capture runs against its own blackboard (its scene color must not
    // clobber the view's), seeded with the frame's shadow atlas so shadows
    // are reused rather than re-rendered.
    final blackboard = Blackboard();
    final shadowMap = context.blackboard.get<gpu.Texture>(
      kShadowMapBlackboardKey,
    );
    if (shadowMap != null) {
      blackboard.set(kShadowMapBlackboardKey, shadowMap);
      blackboard.set(
        kShadowAtlasLayoutBlackboardKey,
        context.blackboard.get<ShadowAtlasLayout>(
          kShadowAtlasLayoutBlackboardKey,
        ),
      );
    }
    // Submit any parent-batched work (such as shadow maps or beforeScene
    // compute passes) so the reflection pass reads current frame results.
    context.flushCommandBuffer();
    final inner = RenderGraphContext(
      transientsBuffer: context.transientsBuffer,
      texturePool: _pool,
      blackboard: blackboard,
    );
    _scenePass.execute(inner);
    SceneColorBlitPass(output: _output).execute(inner);
    if (_mipCount > 1) {
      _buildBlurMipChain(inner);
    }
  }

  // Runs a 13-tap filtered downsample chain through transient targets and
  // copies each level into the corresponding mip of [_output], keeping every
  // pass free of same-texture read/write hazards.
  void _buildBlurMipChain(RenderGraphContext inner) {
    final vertexShader = baseShaderLibrary['FullscreenVertex']!;
    final downsampleShader = baseShaderLibrary['BloomDownsampleFragment']!;
    final copyShader = baseShaderLibrary['CopyFragment']!;
    final downsamplePipeline = resolvePipeline(vertexShader, downsampleShader);
    final copyPipeline = resolvePipeline(vertexShader, copyShader);

    var srcTexture = inner.blackboard.require<gpu.Texture>(
      kSceneColorBlackboardKey,
    );
    var srcWidth = math.max(1, _dimensions.width.toInt());
    var srcHeight = math.max(1, _dimensions.height.toInt());

    for (var level = 1; level < _mipCount; level++) {
      final dstWidth = math.max(1, srcWidth >> 1);
      final dstHeight = math.max(1, srcHeight >> 1);
      final filtered = _pool.acquire(
        TransientTextureDescriptor.color(
          width: dstWidth,
          height: dstHeight,
          format: gpu.PixelFormat.r16g16b16a16Float,
          debugName: 'planar_mip_$level',
        ),
      );

      final downCmd = gpu.gpuContext.createCommandBuffer();
      final downPass = downCmd.createRenderPass(
        gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: filtered)),
      );
      downPass.bindPipeline(downsamplePipeline);
      downPass.setColorBlendEnable(false);
      downPass.setCullMode(gpu.CullMode.none);
      downPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      bindVertexBufferCompat(downPass, _planarMipQuadView, 6);
      final info = Float32List(4)
        ..[0] = 1.0 / srcWidth
        ..[1] = 1.0 / srcHeight
        ..[2] = 0.0
        ..[3] = 0.0;
      downPass.bindUniform(
        downsampleShader.cachedUniformSlot('BloomFilterInfo'),
        inner.transientsBuffer.emplace(ByteData.sublistView(info)),
      );
      downPass.bindTexture(
        downsampleShader.cachedUniformSlot('source'),
        srcTexture,
        sampler: _planarMipLinearClamp,
      );
      drawCompat(downPass, 6);
      rendererSubmissions.submit(downCmd);

      final copyCmd = gpu.gpuContext.createCommandBuffer();
      final copyPass = copyCmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(texture: _output, mipLevel: level),
        ),
      );
      copyPass.bindPipeline(copyPipeline);
      copyPass.setColorBlendEnable(false);
      copyPass.setCullMode(gpu.CullMode.none);
      copyPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      bindVertexBufferCompat(copyPass, _planarMipQuadView, 6);
      copyPass.bindTexture(
        copyShader.cachedUniformSlot('source_texture'),
        filtered,
        sampler: _planarMipLinearClamp,
      );
      drawCompat(copyPass, 6);
      rendererSubmissions.submit(copyCmd);

      srcTexture = filtered;
      srcWidth = dstWidth;
      srcHeight = dstHeight;
    }
  }
}
