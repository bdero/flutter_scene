import 'dart:math' as math;

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/render/custom_render_pass.dart'
    show MipmapFilter, generateTextureMipmaps;
import 'package:scene_3d/src/render/depth_prepass.dart';
import 'package:scene_3d/src/render/planar_reflection.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/scene_color_blit_pass.dart';
import 'package:scene_3d/src/render/scene_pass.dart';
import 'package:scene_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_3d/src/render/shadow_pass.dart';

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
// TODO(planar-capture-inputs): Support scene inputs inside reflected materials.
class PlanarReflectionCapturePass extends RenderGraphPass {
  PlanarReflectionCapturePass({
    required ScenePass scenePass,
    required PlanarReflectionFrame frame,
    DepthPrepass? depthPrepass,
    required TransientTexturePool pool,
    required Object groupKey,
    required int layerMask,
    required Size2D dimensions,
    int mipCount = 1,
    MipmapFilter mipmapFilter = MipmapFilter.tent13,
  }) : _scenePass = scenePass,
       _frame = frame,
       _depthPrepass = depthPrepass,
       _pool = pool,
       _groupKey = groupKey,
       _layerMask = layerMask,
       _dimensions = dimensions,
       _mipCount = mipCount,
       _mipmapFilter = mipmapFilter;

  final ScenePass _scenePass;
  final PlanarReflectionFrame _frame;
  final DepthPrepass? _depthPrepass;
  final TransientTexturePool _pool;
  final Object _groupKey;
  final int _layerMask;
  final Size2D _dimensions;
  final int _mipCount;
  final MipmapFilter _mipmapFilter;

  /// Number of mip levels populated on [output] (`1` for a sharp mirror).
  @visibleForTesting
  int get mipCount => _mipCount;

  /// Downsample filter used when generating roughness blur mip levels.
  @visibleForTesting
  MipmapFilter get mipmapFilter => _mipmapFilter;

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
  gpu.Texture get output => _frame.texture;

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
    final depth = _depthPrepass;
    if (depth != null) {
      depth.execute(inner);
      _frame.linearDepth = blackboard.require<gpu.Texture>(
        kLinearDepthBlackboardKey,
      );
    }
    _scenePass.execute(inner);
    SceneColorBlitPass(output: _frame.texture).execute(inner);
    inner.flushCommandBuffer();
    if (_mipCount > 1) {
      generateTextureMipmaps(
        _frame.texture,
        _pool,
        inner.transientsBuffer,
        filter: _mipmapFilter,
        baseSource: inner.blackboard.require<gpu.Texture>(
          kSceneColorBlackboardKey,
        ),
        mipCount: _mipCount,
        debugPrefix: 'planar_mip',
      );
    }
  }
}
