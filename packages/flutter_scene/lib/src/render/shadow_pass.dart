import 'dart:typed_data';

import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:flutter_scene/src/gpu/render_pass_compat.dart';
import 'package:flutter_scene/src/light.dart';
import 'package:flutter_scene/src/material/material.dart';
import 'package:flutter_scene/src/render/point_shadow.dart';
import 'package:flutter_scene/src/render/render_graph.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_scene/src/render/shadow_atlas_layout.dart';
import 'package:flutter_scene/src/render/shadow_cache.dart';
import 'package:flutter_scene/src/render/shadow_encoder.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/spot_shadow.dart';
import 'package:flutter_scene/src/shaders.dart';
import 'package:flutter_scene/src/scene_encoder.dart'
    show deferredPipelineBuilds, resolvePipeline;
import 'package:flutter_scene/src/render/uniform_slots.dart';

/// Render-graph blackboard key under which [ShadowPass] publishes the shadow
/// map atlas (a depth-in-`.r` fp32 texture). The downstream scene pass reads it
/// from here.
const String kShadowMapBlackboardKey = 'directional_shadow_map';

/// Blackboard key for the [ShadowAtlasLayout] of the atlas under
/// [kShadowMapBlackboardKey].
const String kShadowAtlasLayoutBlackboardKey = 'shadow_atlas_layout';

/// Blackboard key for the frame's [SpotShadowInfo], set when spots cast.
const String kSpotShadowInfoBlackboardKey = 'spot_shadow_info';

/// Where the frame's spot shadows live in the shared shadow atlas (the
/// texture under [kShadowMapBlackboardKey]): one square tile per casting spot,
/// at the spot's own resolution, holding window-space depth in red.
/// {@category Rendering}
class SpotShadowInfo {
  /// Creates the layout record for one frame's spot shadows.
  const SpotShadowInfo({required this.matrices, required this.rects});

  /// World to clip matrix of each casting spot, in shadow slot order.
  final List<Matrix4> matrices;

  /// Each spot's tile in atlas UV, in shadow slot order: xy its top-left
  /// corner and zw its extent. The atlas is stored top-down, so a spot's
  /// `uv = clip.xy / clip.w * 0.5 + 0.5` samples
  /// `rect.xy + vec2(uv.x, 1.0 - uv.y) * rect.zw`.
  final List<Vector4> rects;
}

/// Forces every view to render its own shadow atlas, so parity tests can
/// render the same frame with and without sharing.
bool debugDisableSharedShadowTiles = false;

/// One frame's shadow atlas, shared by the views that can sample the same
/// tiles: a frame's texture views and its screen view, or the views of one
/// render group.
///
/// The casters are drawn once, from [cameraPosition] (the screen view's
/// camera, or a group's first), so a mirror or render texture shows the
/// shadows the screen view sees. The first view to render its [ShadowPass]
/// fills this and later views publish the same atlas. Directional cascades
/// fit a view, so an atlas holding them is shared only among views fitted
/// together (a render group); spot and point tiles suit any view.
// TODO(shared-shadow-opt-out): let a texture view that needs shadows drawn
// from its own camera (a distant monitor view, say) render its own tiles.
class SharedShadowAtlas {
  /// Creates an empty atlas whose casters are drawn from [cameraPosition].
  SharedShadowAtlas(this.cameraPosition);

  /// The camera position every sharing view's casters are drawn from.
  final Vector3 cameraPosition;

  /// The atlas the first view rendered, or null before any view has.
  gpu.Texture? atlas;

  /// The tile layout of [atlas].
  ShadowAtlasLayout? layout;

  /// The spot layout published with [atlas].
  SpotShadowInfo? spotInfo;
}

/// The shadow map a pass shading lit materials binds: this frame's [atlas], or
/// with [holdShadowVariant] (the sun's shadow paused) a placeholder, so the
/// materials keep their shadowed variants rather than compiling the no-shadow
/// ones. A frame with no atlas has no cascades or tiles to sample it with.
gpu.Texture? shadowMapForShading(
  gpu.Texture? atlas, {
  required bool holdShadowVariant,
}) =>
    atlas ?? (holdShadowVariant ? Material.getWhitePlaceholderTexture() : null);

/// Render-graph blackboard key under which [ShadowPass] publishes the packed
/// shadow uniform (the `PostShadowInfo` std140 block: per-cascade world->light
/// matrices, split distances, the light direction + cascade count, and the
/// light color). A depth-aware custom pass reads it to sample the shadow map.
const String kShadowUniformBlackboardKey = 'shadow_uniform';

/// Renders the scene's depth into one shared shadow map atlas and publishes it
/// on the render-graph blackboard: the directional light's cascades, each
/// shadow-casting spot's cone, and each shadow-casting point light's six cube
/// faces (quarter-tile quadrants, two tiles per light).
///
/// The atlas is one fp32 color texture holding the tiles where [layout] packed
/// them; window-space depth goes in the red channel (a transient depth
/// attachment backs the depth test). It is cleared to 1.0 so texels no caster
/// covers read as "lit". Sharing one atlas keeps every shadow type on a single
/// sampler in the lit shader.
///
/// With a [cachePlan] (some casters are `shadowStatic`), static casters render
/// into the plan's persistent per-cascade tiles only when the plan asks, and
/// each frame's cascade tile is composed by replaying the cached tile (color
/// and fragment depth) and drawing just the dynamic casters on top. Without a
/// plan every caster renders every frame.
class ShadowPass extends RenderGraphPass {
  ShadowPass({
    required RenderScene renderScene,
    required ShadowAtlasLayout layout,
    required Vector3 cameraPosition,
    List<ShadowCascade> cascades = const [],
    List<List<Plane>> cascadeReceiverPlanes = const [],
    ShadowCasterFaces casterFaces = ShadowCasterFaces.front,
    int casterChannelMask = 0xFF,
    SpotShadowFrame? spotShadows,
    PointShadowFrame? pointShadows,
    ByteData? shadowUniform,
    ShadowCachePlan? cachePlan,
    SharedShadowAtlas? shared,
    DirectionalShadowFilter directionalFilter =
        DirectionalShadowFilter.rotatedPoisson,
    double directionalSoftness = 0.0,
    bool hasColoredShadowCasters = false,
    bool onDemandStaticOnly = false,
  }) : _renderScene = renderScene,
       _cascades = cascades,
       _cascadeReceiverPlanes = cascadeReceiverPlanes,
       _layout = layout,
       _casterFaces = casterFaces,
       _casterChannelMask = casterChannelMask,
       _cameraPosition = cameraPosition,
       _spotShadows = spotShadows,
       _pointShadows = pointShadows,
       _shadowUniform = shadowUniform,
       _cachePlan = cachePlan,
       _shared = shared,
       _directionalFilter = directionalFilter,
       _directionalSoftness = directionalSoftness,
       _hasColoredShadowCasters = hasColoredShadowCasters,
       _onDemandStaticOnly = onDemandStaticOnly;

  final RenderScene _renderScene;
  final List<ShadowCascade> _cascades;

  // Per-cascade receiver culling planes (see shadowReceiverCullingPlanes).
  // Empty, or shorter than the cascades, for no receiver culling. Cached
  // static tiles outlive the frame's view, so they never use these.
  final List<List<Plane>> _cascadeReceiverPlanes;

  List<Plane> _receiverPlanesFor(int cascade) =>
      cascade < _cascadeReceiverPlanes.length
      ? _cascadeReceiverPlanes[cascade]
      : const [];
  final ShadowAtlasLayout _layout;
  final ShadowCasterFaces _casterFaces;

  // The directional light's shadow-caster channels. Applies to the cascade
  // tiles only; spot and point tiles use their own light's mask.
  final int _casterChannelMask;
  final SpotShadowFrame? _spotShadows;
  final PointShadowFrame? _pointShadows;
  final ShadowCachePlan? _cachePlan;
  final SharedShadowAtlas? _shared;
  final DirectionalShadowFilter _directionalFilter;
  final double _directionalSoftness;
  final bool _hasColoredShadowCasters;
  final bool _onDemandStaticOnly;

  static final gpu.Shader _vsmConvertShader =
      baseShaderLibrary['VsmConvertFragment']!;
  static final gpu.Shader _vsmBlurShader =
      baseShaderLibrary['VsmBlurFragment']!;
  static final gpu.SamplerOptions _vsmLinearClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );
  static final gpu.SamplerOptions _vsmNearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  Vector3 get _casterCameraPosition =>
      _shared?.cameraPosition ?? _cameraPosition;

  // The packed PostShadowInfo block, published for depth-aware custom passes.
  final ByteData? _shadowUniform;

  // Bound as FrameInfo.camera_position so a `vertex { }` material's
  // camera-relative displacement bends shadow casters the same way as the
  // color pass (see ShadowEncoder).
  final Vector3 _cameraPosition;

  static final gpu.Shader _copyVertexShader =
      baseShaderLibrary['FullscreenVertex']!;
  static final gpu.Shader _copyFragmentShader =
      baseShaderLibrary['ShadowCopyFragment']!;

  // Two triangles of NDC positions covering the viewport (6 vec2s).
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

  @override
  String get name => 'ShadowPass';

  @override
  void execute(RenderGraphContext context) {
    final shared = _shared;
    final sharedAtlas = shared?.atlas;
    if (sharedAtlas != null) {
      context.blackboard.set(kShadowMapBlackboardKey, sharedAtlas);
      context.blackboard.set(kShadowAtlasLayoutBlackboardKey, shared!.layout);
      final info = shared.spotInfo;
      if (info != null) {
        context.blackboard.set(kSpotShadowInfoBlackboardKey, info);
      }
      final uniform = _shadowUniform;
      if (uniform != null) {
        context.blackboard.set(kShadowUniformBlackboardKey, uniform);
      }
      return;
    }
    final deferredBefore = deferredPipelineBuilds;
    final plan = _cachePlan;
    if (plan != null) {
      _renderStaticTiles(context, plan);
    }

    final layout = _layout;
    // fp32 (not fp16): the far cascade's orthographic depth range spans
    // hundreds of world units, and fp16's ~11-bit mantissa quantizes
    // window-space depth into steps coarser than the shadow depth bias.
    // That made the flat distant ground self-shadow in moire bands.
    final useColoredAtlas =
        _hasColoredShadowCasters &&
        _directionalFilter != DirectionalShadowFilter.vsm;
    final color = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: layout.width,
        height: layout.height,
        format: useColoredAtlas
            ? gpu.PixelFormat.r16g16b16a16Float
            : gpu.PixelFormat.r32Float,
        debugName: useColoredAtlas
            ? 'directional_shadow_map_colored'
            : 'directional_shadow_map',
      ),
    );
    final depth = context.texturePool.acquire(
      TransientTextureDescriptor.depth(
        width: layout.width,
        height: layout.height,
        format: gpu.gpuContext.defaultDepthStencilFormat,
        debugName: 'directional_shadow_map_depth',
      ),
    );
    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(
        texture: color,
        // White = depth 1.0 in .r => fragments no caster covers are lit.
        clearValue: Vector4(1.0, 1.0, 1.0, 1.0),
      ),
      depthStencilAttachment: gpu.DepthStencilAttachment(
        texture: depth,
        depthClearValue: 1.0,
      ),
    );
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);

    // Each tile renders into its own square of the atlas. The viewport
    // restricts rasterization to the tile; the shared depth attachment is
    // cleared once for the whole atlas. Renders a tile from a light-space
    // matrix.
    void renderTile(
      ShadowAtlasTile tile,
      Matrix4 matrix,
      ShadowCasterFaces faces, {
      ShadowCasterFilter filter = ShadowCasterFilter.all,
      int casterChannelMask = 0xFF,
      List<Plane> receiverPlanes = const [],
    }) {
      renderPass.setViewport(_viewport(tile));
      final encoder = ShadowEncoder(
        renderPass,
        context.transientsBuffer,
        matrix,
        _casterCameraPosition,
        faces,
        filter: filter,
        casterChannelMask: casterChannelMask,
        receiverPlanes: receiverPlanes,
      );
      _renderScene.cull(
        encoder.frustum,
        encoder.submitCulled,
        additionalPlanes: receiverPlanes,
      );
      encoder.flush();
    }

    // Cascade tiles first, then the spot cones. With a cache plan, each
    // cascade tile replays its cached static content and draws only the
    // dynamic casters; otherwise everything renders. The dynamic composite
    // iterates the flat item list instead of culling the spatial structure:
    // dynamic casters are typically a handful, and four per-cascade BVH
    // traversals of a large static world cost far more than one flag check
    // per item (the encoder still frustum-culls each caster).
    for (var c = 0; c < _cascades.length; c++) {
      final tile = layout.cascadeTiles[c];
      if (plan != null) {
        _encodeTileCopy(renderPass, tile, plan.entries[c].tile!);
        if (!_onDemandStaticOnly) {
          renderPass.setViewport(_viewport(tile));
          final encoder = ShadowEncoder(
            renderPass,
            context.transientsBuffer,
            _cascades[c].lightSpaceMatrix,
            _casterCameraPosition,
            _casterFaces,
            filter: ShadowCasterFilter.dynamicOnly,
            casterChannelMask: _casterChannelMask,
            receiverPlanes: _receiverPlanesFor(c),
          );
          for (final item in _renderScene.items) {
            encoder.submit(item);
          }
          encoder.flush();
        }
      } else {
        renderTile(
          tile,
          _cascades[c].lightSpaceMatrix,
          _casterFaces,
          casterChannelMask: _casterChannelMask,
          receiverPlanes: _receiverPlanesFor(c),
        );
      }
      if (useColoredAtlas) {
        renderPass.setViewport(_viewport(tile));
        final tintEncoder = ShadowEncoder(
          renderPass,
          context.transientsBuffer,
          _cascades[c].lightSpaceMatrix,
          _casterCameraPosition,
          _casterFaces,
          casterChannelMask: _casterChannelMask,
          receiverPlanes: _receiverPlanesFor(c),
          coloredTransmissionOnly: true,
        );
        _renderScene.cull(
          tintEncoder.frustum,
          tintEncoder.submitCulled,
          additionalPlanes: _receiverPlanesFor(c),
        );
        tintEncoder.flush();
      }
    }
    final spots = _spotShadows;
    if (spots != null) {
      for (var s = 0; s < spots.matrices.length; s++) {
        renderTile(
          layout.spotTiles[s],
          spots.matrices[s],
          spots.casters[s].light.shadowCasterFaces,
          casterChannelMask: spots.casterChannelMasks[s],
        );
      }
    }
    final pointFrame = _pointShadows;
    if (pointFrame != null) {
      // Each caster's six 90-degree faces pack as 2x2 quadrants across two
      // tiles at half the tile edge, so a point light costs two atlas tiles
      // rather than six. The quadrant placement must stay in lockstep with the
      // shader's face -> atlas mapping (SamplePointShadow).
      for (var s = 0; s < pointFrame.casters.length; s++) {
        for (var f = 0; f < kPointShadowFaces; f++) {
          final tile =
              layout.pointTiles[s * kPointShadowTilesPerLight + f ~/ 4];
          final half = tile.size ~/ 2;
          final q = f % 4;
          renderPass.setViewport(
            gpu.Viewport(
              x: tile.x + (q & 1) * half,
              y: tile.y + (q >> 1) * half,
              width: half,
              height: half,
            ),
          );
          final encoder = ShadowEncoder(
            renderPass,
            context.transientsBuffer,
            pointFrame.faceMatrix(s, f),
            _casterCameraPosition,
            pointFrame.casters[s].light.shadowCasterFaces,
            casterChannelMask: pointFrame.casterChannelMasks[s],
          );
          _renderScene.cull(encoder.frustum, encoder.submitCulled);
          encoder.flush();
        }
      }
    }

    rendererSubmissions.submit(commandBuffer);
    final publishedAtlas =
        _directionalFilter == DirectionalShadowFilter.vsm &&
            _cascades.isNotEmpty
        ? _buildVsmMomentsAtlas(context, color, layout)
        : color;
    context.blackboard.set(kShadowMapBlackboardKey, publishedAtlas);
    context.blackboard.set(kShadowAtlasLayoutBlackboardKey, layout);
    final spotFrame = _spotShadows;
    SpotShadowInfo? spotInfo;
    if (spotFrame != null) {
      spotInfo = SpotShadowInfo(
        matrices: spotFrame.matrices,
        rects: [
          for (var i = 0; i < spotFrame.matrices.length; i++)
            layout.spotTiles[i].uvRect(layout.width, layout.height),
        ],
      );
      context.blackboard.set(kSpotShadowInfoBlackboardKey, spotInfo);
    }
    // The pooled texture stays intact for the rest of the frame: its pool is
    // this view's, which renders nothing else until its next frame, and the
    // GPU runs the frame's command buffers in submission order.
    // An atlas missing deferred draws is not shared, so every later view
    // renders its own and counts its own deferred draws.
    if (shared != null && deferredPipelineBuilds == deferredBefore) {
      shared
        ..atlas = publishedAtlas
        ..layout = layout
        ..spotInfo = spotInfo;
    }
    final shadowUniform = _shadowUniform;
    if (shadowUniform != null) {
      context.blackboard.set(kShadowUniformBlackboardKey, shadowUniform);
    }
  }

  /// Renders the plan's refresh jobs: static casters into the persistent
  /// per-cascade tiles. One command buffer per tile (a command buffer holds
  /// a single render pass encoder), submitted before the atlas buffer so the
  /// composite below reads the fresh content.
  void _renderStaticTiles(RenderGraphContext context, ShadowCachePlan plan) {
    for (final refresh in plan.refreshes) {
      final commandBuffer = gpu.gpuContext.createCommandBuffer();
      final entry = refresh.entry;
      entry.tile ??= gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        _layout.cascadeResolution,
        _layout.cascadeResolution,
        format: gpu.PixelFormat.r32Float,
      );
      // Every refresh clears it, so one texture serves all the tiles.
      final depth = plan.cache.tileDepth ??= gpu.gpuContext.createTexture(
        gpu.StorageMode.deviceTransient,
        _layout.cascadeResolution,
        _layout.cascadeResolution,
        format: gpu.gpuContext.defaultDepthStencilFormat,
        enableRenderTargetUsage: true,
        enableShaderReadUsage: false,
      );
      final target = gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(
          texture: entry.tile!,
          clearValue: Vector4(1.0, 1.0, 1.0, 1.0),
        ),
        depthStencilAttachment: gpu.DepthStencilAttachment(
          texture: depth,
          depthClearValue: 1.0,
        ),
      );
      final renderPass = commandBuffer.createRenderPass(target);
      final encoder = ShadowEncoder(
        renderPass,
        context.transientsBuffer,
        entry.matrix,
        _casterCameraPosition,
        _casterFaces,
        filter: _onDemandStaticOnly
            ? ShadowCasterFilter.all
            : ShadowCasterFilter.staticOnly,
        casterChannelMask: _casterChannelMask,
      );
      final deferred = deferredPipelineBuilds;
      _renderScene.cull(encoder.frustum, encoder.submitCulled);
      encoder.flush();
      rendererSubmissions.submit(commandBuffer);
      // A sliced warm-up skipped some of its casters, so render it again on
      // the next frame rather than reuse it.
      if (deferredPipelineBuilds > deferred) entry.hasContent = false;
    }
  }

  static gpu.Viewport _viewport(ShadowAtlasTile tile) =>
      gpu.Viewport(x: tile.x, y: tile.y, width: tile.size, height: tile.size);

  /// Replays a cascade's cached static content into its atlas [tile],
  /// writing the stored depth to both the color channel and the fragment
  /// depth so the dynamic casters drawn after depth-test against it.
  void _encodeTileCopy(
    gpu.RenderPass pass,
    ShadowAtlasTile tile,
    gpu.Texture source,
  ) {
    pass.setViewport(_viewport(tile));
    pass.clearBindings();
    final pipeline = resolvePipeline(_copyVertexShader, _copyFragmentShader);
    pass.bindPipeline(pipeline);
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    pass.setDepthWriteEnable(true);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      _copyFragmentShader.cachedUniformSlot('source_texture'),
      source,
    );
    drawCompat(pass, 6);
  }

  // Converts depth atlas to RGBA16F VSM moments (d, d^2 + slope bias) and runs
  // a separable 5-tap Gaussian blur per cascade tile clamped to tile bounds.
  gpu.Texture _buildVsmMomentsAtlas(
    RenderGraphContext context,
    gpu.Texture depthAtlas,
    ShadowAtlasLayout layout,
  ) {
    final momentsA = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: layout.width,
        height: layout.height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'vsm_moments_a',
      ),
    );
    final momentsB = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: layout.width,
        height: layout.height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'vsm_moments_b',
      ),
    );

    // 1. Depth -> moments conversion across full atlas.
    final convertCmd = gpu.gpuContext.createCommandBuffer();
    final convertPass = convertCmd.createRenderPass(
      gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(texture: momentsA, clearValue: Vector4(1, 1, 1, 1)),
      ),
    );
    convertPass.bindPipeline(
      resolvePipeline(_copyVertexShader, _vsmConvertShader),
    );
    convertPass.setColorBlendEnable(false);
    convertPass.setCullMode(gpu.CullMode.none);
    convertPass.setPrimitiveType(gpu.PrimitiveType.triangle);
    bindVertexBufferCompat(convertPass, _quadView, 6);
    convertPass.bindTexture(
      _vsmConvertShader.cachedUniformSlot('source_depth'),
      depthAtlas,
      sampler: _vsmNearestClamp,
    );
    drawCompat(convertPass, 6);
    rendererSubmissions.submit(convertCmd);

    final blurRadius = (_directionalSoftness * 12.0).clamp(0.5, 4.0);
    final blurPipeline = resolvePipeline(_copyVertexShader, _vsmBlurShader);
    final invW = 1.0 / layout.width;
    final invH = 1.0 / layout.height;

    void blurAxis(gpu.Texture source, gpu.Texture dest, double ax, double ay) {
      final cmd = gpu.gpuContext.createCommandBuffer();
      final pass = cmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(texture: dest, clearValue: Vector4(1, 1, 1, 1)),
        ),
      );
      pass.bindPipeline(blurPipeline);
      pass.setColorBlendEnable(false);
      pass.setCullMode(gpu.CullMode.none);
      pass.setPrimitiveType(gpu.PrimitiveType.triangle);
      bindVertexBufferCompat(pass, _quadView, 6);
      // Preserve non-cascade tiles (spot/point) untouched before blurring each
      // cascade tile clamped strictly inside its own UV bounds.
      if (_spotShadows != null || _pointShadows != null) {
        final copyInfo = Float32List(8)
          ..[0] = invW
          ..[1] = invH
          ..[2] = 0.0
          ..[3] = 0.0
          ..[4] = 0.0
          ..[5] = 0.0
          ..[6] = 1.0
          ..[7] = 1.0;
        pass.bindUniform(
          _vsmBlurShader.cachedUniformSlot('VsmBlurInfo'),
          context.transientsBuffer.emplace(ByteData.sublistView(copyInfo)),
        );
        pass.bindTexture(
          _vsmBlurShader.cachedUniformSlot('source_moments'),
          source,
          sampler: _vsmNearestClamp,
        );
        drawCompat(pass, 6);
      }
      for (var c = 0; c < _cascades.length; c++) {
        final tile = layout.cascadeTiles[c];
        pass.setViewport(_viewport(tile));
        final rect = tile.uvRect(layout.width, layout.height);
        final info = Float32List(8)
          ..[0] = invW
          ..[1] = invH
          ..[2] = ax * blurRadius
          ..[3] = ay * blurRadius
          ..[4] = rect.x + invW * 0.5
          ..[5] = rect.y + invH * 0.5
          ..[6] = rect.x + rect.z - invW * 0.5
          ..[7] = rect.y + rect.w - invH * 0.5;
        pass.bindUniform(
          _vsmBlurShader.cachedUniformSlot('VsmBlurInfo'),
          context.transientsBuffer.emplace(ByteData.sublistView(info)),
        );
        pass.bindTexture(
          _vsmBlurShader.cachedUniformSlot('source_moments'),
          source,
          sampler: _vsmLinearClamp,
        );
        drawCompat(pass, 6);
      }
      rendererSubmissions.submit(cmd);
    }

    blurAxis(momentsA, momentsB, 1.0, 0.0);
    blurAxis(momentsB, momentsA, 0.0, 1.0);
    return momentsA;
  }
}
