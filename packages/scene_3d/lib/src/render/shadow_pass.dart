import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/render/render_pass_compat.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/material/material.dart';
import 'package:scene_3d/src/render/point_shadow.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_3d/src/render/shadow_cache.dart';
import 'package:scene_3d/src/render/shadow_encoder.dart';
import 'package:scene_3d/src/render/spot_shadow.dart';
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/camera.dart' show Camera;
import 'package:scene_3d/src/render/canvas_world_encoding.dart'
    show encodeCanvasWorldShadow;
import 'package:scene_3d/src/scene_encoder.dart'
    show deferredPipelineBuilds, resolvePipeline;
import 'package:scene_3d/src/render/uniform_slots.dart';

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
  SharedShadowAtlas(this.cameraPosition, {this.lodProjection});

  /// The camera position every sharing view's casters are drawn from.
  final Vector3 cameraPosition;

  /// The projection of the camera at [cameraPosition], for the casters' levels
  /// of detail.
  final ProjectionParams? lodProjection;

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
/// plan every caster renders every frame. A single cached tile with no other
/// casters or post-processing serves as the atlas directly. A [spotCachePlan]
/// and a [pointCachePlan] do the same for spot tiles and point light faces.
class ShadowPass extends RenderGraphPass {
  ShadowPass({
    required RenderScene renderScene,
    required ShadowAtlasLayout layout,
    required Vector3 cameraPosition,
    ProjectionParams? lodProjection,
    List<ShadowCascade> cascades = const [],
    List<List<Plane>> cascadeReceiverPlanes = const [],
    ShadowCasterFaces casterFaces = ShadowCasterFaces.front,
    int casterChannelMask = 0xFF,
    SpotShadowFrame? spotShadows,
    PointShadowFrame? pointShadows,
    ByteData? shadowUniform,
    ShadowCachePlan? cachePlan,
    SpotShadowCachePlan? spotCachePlan,
    PointShadowCachePlan? pointCachePlan,
    SharedShadowAtlas? shared,
    DirectionalShadowFilter directionalFilter =
        DirectionalShadowFilter.rotatedPoisson,
    double directionalSoftness = 0.0,
    bool hasColoredShadowCasters = false,
    bool onDemandStaticOnly = false,
    Camera? canvasCamera,
  }) : _canvasCamera = canvasCamera,
       _renderScene = renderScene,
       _cascades = cascades,
       _cascadeReceiverPlanes = cascadeReceiverPlanes,
       _layout = layout,
       _casterFaces = casterFaces,
       _casterChannelMask = casterChannelMask,
       _cameraPosition = cameraPosition,
       _lodProjection = lodProjection,
       _spotShadows = spotShadows,
       _pointShadows = pointShadows,
       _shadowUniform = shadowUniform,
       _cachePlan = cachePlan,
       _spotCachePlan = spotCachePlan,
       _pointCachePlan = pointCachePlan,
       _shared = shared,
       _directionalFilter = directionalFilter,
       _directionalSoftness = directionalSoftness,
       _hasColoredShadowCasters = hasColoredShadowCasters,
       _onDemandStaticOnly = onDemandStaticOnly;

  final RenderScene _renderScene;
  final List<ShadowCascade> _cascades;

  // The view camera cut out canvas layers are drawn for, which places
  // billboards and 2D camera offsets the same way for their shadows. None
  // draws no canvas casters.
  final Camera? _canvasCamera;

  // Draws the canvas casters into the current [tile] through [matrix].
  void _encodeCanvasCasters(
    gpu.RenderPass pass,
    RenderGraphContext context,
    Matrix4 matrix,
    gpu.Viewport tile, {
    gpu.Texture? attachment,
  }) {
    final camera = _canvasCamera;
    if (camera == null) return;
    encodeCanvasWorldShadow(
      pass,
      renderScene: _renderScene,
      camera: camera,
      lightMatrix: matrix,
      tile: tile,
      attachmentWidth: attachment?.width ?? _layout.width,
      attachmentHeight: attachment?.height ?? _layout.height,
      uniforms: context.transientsBuffer,
    );
  }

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
  final SpotShadowCachePlan? _spotCachePlan;
  final PointShadowCachePlan? _pointCachePlan;
  final SharedShadowAtlas? _shared;
  final DirectionalShadowFilter _directionalFilter;
  final double _directionalSoftness;
  final bool _hasColoredShadowCasters;
  final bool _onDemandStaticOnly;

  static final gpu.Shader _vsmConvertShader =
      baseShaderLibrary['VsmConvertFragment']!;
  static final gpu.Shader _vsmBlurShader =
      baseShaderLibrary['VsmBlurFragment']!;
  static final gpu.SamplerOptions _vsmNearestClamp = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.nearest,
    magFilter: gpu.MinMagFilter.nearest,
    widthAddressMode: gpu.SamplerAddressMode.clampToEdge,
    heightAddressMode: gpu.SamplerAddressMode.clampToEdge,
  );

  Vector3 get _casterCameraPosition =>
      _shared?.cameraPosition ?? _cameraPosition;

  ProjectionParams? get _casterLodProjection =>
      _shared == null ? _lodProjection : _shared.lodProjection;

  // The packed PostShadowInfo block, published for depth-aware custom passes.
  final ByteData? _shadowUniform;

  // Bound as FrameInfo.camera_position so a `vertex { }` material's
  // camera-relative displacement bends shadow casters the same way as the
  // color pass (see ShadowEncoder).
  final Vector3 _cameraPosition;

  // The camera's projection, for the casters' levels of detail. Tiles cached
  // past this frame's view do not use it.
  final ProjectionParams? _lodProjection;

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
    final spotPlan = _spotCachePlan;
    if (spotPlan != null && _spotShadows != null) {
      _renderSpotCacheTiles(context, spotPlan);
    }
    final pointPlan = _pointCachePlan;
    if (pointPlan != null && _pointShadows != null) {
      _renderPointCacheTiles(context, pointPlan);
    }

    final layout = _layout;
    // A cached tile that fills the whole atlas, with nothing to draw on top,
    // is the atlas, so it is published without a copy.
    final cached = plan != null && plan.entries.length == 1
        ? plan.entries.single.tile
        : null;
    if (cached != null &&
        cached.width == layout.width &&
        cached.height == layout.height &&
        _spotShadows == null &&
        _pointShadows == null &&
        !_hasColoredShadowCasters &&
        _directionalFilter != DirectionalShadowFilter.vsm &&
        (_onDemandStaticOnly || !_hasDynamicCasters())) {
      _publishAtlas(context, cached, deferredBefore);
      return;
    }
    // Always keep opaque shadow depth in fp32 (never fp16): the far cascade's
    // orthographic depth range spans hundreds of world units, and fp16's
    // ~11-bit mantissa quantizes window-space depth into steps coarser than
    // the shadow depth bias, causing moire bands on distant ground.
    // TODO(shadow-transmission-memory): move colored shadow transmission into a
    // dedicated RGBA8/RGBA16F texture once a fragment sampler slot can be
    // displaced so the main shadow atlas stays R32F and avoids the 8x atlas
    // memory growth (2x cascade slots x 4x bytes/texel).
    final useColoredAtlas =
        _hasColoredShadowCasters &&
        _directionalFilter != DirectionalShadowFilter.vsm &&
        layout.cascadeTransmissionTiles.length >= _cascades.length;
    final color = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: layout.width,
        height: layout.height,
        format: useColoredAtlas
            ? gpu.PixelFormat.r32g32b32a32Float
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
    final commandBuffer = context.beginCommandBuffer();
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
        lodProjection: _casterLodProjection,
      );
      _renderScene.cull(
        encoder.frustum,
        encoder.submitCulled,
        additionalPlanes: receiverPlanes,
      );
      encoder.flush();
      _encodeCanvasCasters(renderPass, context, matrix, _viewport(tile));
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
            lodProjection: _casterLodProjection,
          );
          for (final item in _renderScene.items) {
            encoder.submit(item);
          }
          encoder.flush();
          _encodeCanvasCasters(
            renderPass,
            context,
            _cascades[c].lightSpaceMatrix,
            _viewport(tile),
          );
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
        final transTile = layout.cascadeTransmissionTiles[c];
        final receiverPlanes = _receiverPlanesFor(c);
        // Single depth-tested pass (no FP32 blend) writes the nearest
        // translucent caster's linear RGB tint in .rgb and depth in .a.
        renderPass.setViewport(_viewport(transTile));
        final transEncoder = ShadowEncoder(
          renderPass,
          context.transientsBuffer,
          _cascades[c].lightSpaceMatrix,
          _casterCameraPosition,
          _casterFaces,
          casterChannelMask: _casterChannelMask,
          receiverPlanes: receiverPlanes,
          coloredTransmissionOnly: true,
        );
        _renderScene.cull(
          transEncoder.frustum,
          transEncoder.submitCulled,
          additionalPlanes: receiverPlanes,
        );
        transEncoder.flush();
      }
    }
    final spots = _spotShadows;
    if (spots != null) {
      for (var s = 0; s < spots.matrices.length; s++) {
        final atlasTile = layout.spotTiles[s];
        final tilePlan = spotPlan != null && s < spotPlan.tiles.length
            ? spotPlan.tiles[s]
            : null;
        if (tilePlan != null && tilePlan.cached) {
          _encodeTileCopy(renderPass, atlasTile, tilePlan.entry!.tile!);
          if (!tilePlan.onDemand) {
            renderPass.setViewport(_viewport(atlasTile));
            final encoder = ShadowEncoder(
              renderPass,
              context.transientsBuffer,
              tilePlan.matrix,
              _casterCameraPosition,
              tilePlan.casterFaces,
              filter: ShadowCasterFilter.dynamicOnly,
              casterChannelMask: tilePlan.casterChannelMask,
              lodProjection: _casterLodProjection,
            );
            for (final item in _renderScene.items) {
              encoder.submit(item);
            }
            encoder.flush();
            _encodeCanvasCasters(
              renderPass,
              context,
              tilePlan.matrix,
              _viewport(atlasTile),
            );
          }
        } else {
          renderTile(
            atlasTile,
            spots.matrices[s],
            spots.casters[s].light.shadowCasterFaces,
            casterChannelMask: spots.casterChannelMasks[s],
          );
        }
      }
    }
    final pointFrame = _pointShadows;
    if (pointFrame != null) {
      // Each caster's six 90-degree faces pack as 2x2 quadrants across two
      // tiles at half the tile edge, so a point light costs two atlas tiles
      // rather than six. The quadrant placement must stay in lockstep with the
      // shader's face -> atlas mapping (SamplePointShadow). A cached light
      // replays its static faces and draws only the dynamic casters on top.
      for (var s = 0; s < pointFrame.casters.length; s++) {
        final tilePlan = pointPlan != null && s < pointPlan.tiles.length
            ? pointPlan.tiles[s]
            : null;
        final cached = tilePlan != null && tilePlan.cached;
        if (cached) {
          final entry = tilePlan.entry!;
          for (var t = 0; t < kPointShadowTilesPerLight; t++) {
            final tile = layout.pointTiles[s * kPointShadowTilesPerLight + t];
            _encodeCopy(
              renderPass,
              _pointCacheViewport(tile, t),
              entry.tiles[t]!,
            );
          }
        }
        for (var f = 0; f < kPointShadowFaces; f++) {
          final tile =
              layout.pointTiles[s * kPointShadowTilesPerLight + f ~/ 4];
          final half = tile.size ~/ 2;
          final q = f % 4;
          final face = gpu.Viewport(
            x: tile.x + (q & 1) * half,
            y: tile.y + (q >> 1) * half,
            width: half,
            height: half,
          );
          renderPass.setViewport(face);
          final encoder = ShadowEncoder(
            renderPass,
            context.transientsBuffer,
            pointFrame.faceMatrix(s, f),
            _casterCameraPosition,
            pointFrame.casters[s].light.shadowCasterFaces,
            filter: cached
                ? ShadowCasterFilter.dynamicOnly
                : ShadowCasterFilter.all,
            casterChannelMask: pointFrame.casterChannelMasks[s],
            lodProjection: _casterLodProjection,
          );
          if (cached) {
            for (final item in _renderScene.items) {
              encoder.submit(item);
            }
          } else {
            _renderScene.cull(encoder.frustum, encoder.submitCulled);
          }
          encoder.flush();
          _encodeCanvasCasters(
            renderPass,
            context,
            pointFrame.faceMatrix(s, f),
            face,
          );
        }
      }
    }

    context.finishCommandBuffer(commandBuffer);
    final publishedAtlas =
        _directionalFilter == DirectionalShadowFilter.vsm &&
            _cascades.isNotEmpty
        ? _buildVsmMomentsAtlas(context, color, layout)
        : color;
    _publishAtlas(context, publishedAtlas, deferredBefore);
  }

  void _publishAtlas(
    RenderGraphContext context,
    gpu.Texture publishedAtlas,
    int deferredBefore,
  ) {
    final shared = _shared;
    final layout = _layout;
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
    // A pooled atlas is this view's for the rest of the frame, since its pool
    // renders nothing else until the view's next frame. A cached tile
    // published directly is rewritten only by a later plan of the same cache.
    // Either way the GPU runs the frame's command buffers in submission order.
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
      final commandBuffer = context.beginCommandBuffer();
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
      context.finishCommandBuffer(commandBuffer);
      // A sliced warm-up skipped some of its casters, so render it again on
      // the next frame rather than reuse it.
      if (deferredPipelineBuilds > deferred) entry.hasContent = false;
    }
  }

  /// Renders persistent spot shadow tiles scheduled by [spotPlan] before the
  /// frame atlas pass opens.
  void _renderSpotCacheTiles(
    RenderGraphContext context,
    SpotShadowCachePlan spotPlan,
  ) {
    for (final tilePlan in spotPlan.tiles) {
      if (!tilePlan.cached) continue;
      final entry = tilePlan.entry!;
      if (!tilePlan.renderTile && entry.tile != null && entry.hasContent) {
        continue;
      }
      final res = tilePlan.tileResolution;
      final tile = entry.tile ??= gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        res,
        res,
        format: gpu.PixelFormat.r32Float,
      );
      final depth = spotPlan.cache.tileDepths[res] ??= gpu.gpuContext
          .createTexture(
            gpu.StorageMode.deviceTransient,
            res,
            res,
            format: gpu.gpuContext.defaultDepthStencilFormat,
            enableRenderTargetUsage: true,
            enableShaderReadUsage: false,
          );
      final commandBuffer = context.beginCommandBuffer();
      final renderPass = commandBuffer.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: tile,
            clearValue: Vector4(1.0, 1.0, 1.0, 1.0),
          ),
          depthStencilAttachment: gpu.DepthStencilAttachment(
            texture: depth,
            depthClearValue: 1.0,
          ),
        ),
      );
      final encoder = ShadowEncoder(
        renderPass,
        context.transientsBuffer,
        tilePlan.matrix,
        _casterCameraPosition,
        tilePlan.casterFaces,
        filter: tilePlan.onDemand
            ? ShadowCasterFilter.all
            : ShadowCasterFilter.staticOnly,
        casterChannelMask: tilePlan.casterChannelMask,
      );
      final deferred = deferredPipelineBuilds;
      _renderScene.cull(encoder.frustum, encoder.submitCulled);
      encoder.flush();
      if (tilePlan.onDemand) {
        _encodeCanvasCasters(
          renderPass,
          context,
          tilePlan.matrix,
          gpu.Viewport(width: res, height: res),
          attachment: tile,
        );
      }
      context.finishCommandBuffer(commandBuffer);
      tilePlan.renderTile = false;
      entry.hasContent = deferredPipelineBuilds == deferred;
    }
  }

  /// Renders the static casters into the cached point light faces scheduled
  /// by [pointPlan], before the frame atlas pass opens. Each of a light's two
  /// tiles takes its own render pass, faces 0-3 as 2x2 quadrants and faces
  /// 4-5 side by side in a tile of half the height.
  void _renderPointCacheTiles(
    RenderGraphContext context,
    PointShadowCachePlan pointPlan,
  ) {
    final frame = _pointShadows!;
    for (final tilePlan in pointPlan.tiles) {
      if (!tilePlan.cached) continue;
      final entry = tilePlan.entry!;
      if (!tilePlan.renderTile &&
          entry.hasContent &&
          entry.tiles.every((tile) => tile != null)) {
        continue;
      }
      final s = tilePlan.slot;
      final res = tilePlan.tileResolution;
      final half = res ~/ 2;
      final deferred = deferredPipelineBuilds;
      for (var t = 0; t < kPointShadowTilesPerLight; t++) {
        final height = t == 0 ? res : half;
        final tile = entry.tiles[t] ??= gpu.gpuContext.createTexture(
          gpu.StorageMode.devicePrivate,
          res,
          height,
          format: gpu.PixelFormat.r32Float,
        );
        final depth = pointPlan.cache.tileDepths[(res, height)] ??= gpu
            .gpuContext
            .createTexture(
              gpu.StorageMode.deviceTransient,
              res,
              height,
              format: gpu.gpuContext.defaultDepthStencilFormat,
              enableRenderTargetUsage: true,
              enableShaderReadUsage: false,
            );
        final commandBuffer = context.beginCommandBuffer();
        final renderPass = commandBuffer.createRenderPass(
          gpu.RenderTarget.singleColor(
            gpu.ColorAttachment(
              texture: tile,
              clearValue: Vector4(1.0, 1.0, 1.0, 1.0),
            ),
            depthStencilAttachment: gpu.DepthStencilAttachment(
              texture: depth,
              depthClearValue: 1.0,
            ),
          ),
        );
        for (var f = t * 4; f < math.min(t * 4 + 4, kPointShadowFaces); f++) {
          final q = f % 4;
          renderPass.setViewport(
            gpu.Viewport(
              x: (q & 1) * half,
              y: (q >> 1) * half,
              width: half,
              height: half,
            ),
          );
          final encoder = ShadowEncoder(
            renderPass,
            context.transientsBuffer,
            frame.faceMatrix(s, f),
            _casterCameraPosition,
            frame.casters[s].light.shadowCasterFaces,
            filter: ShadowCasterFilter.staticOnly,
            casterChannelMask: frame.casterChannelMasks[s],
          );
          _renderScene.cull(encoder.frustum, encoder.submitCulled);
          encoder.flush();
        }
        context.finishCommandBuffer(commandBuffer);
      }
      tilePlan.renderTile = false;
      entry.hasContent = deferredPipelineBuilds == deferred;
    }
  }

  /// Where cached tile [index] of a point light replays into its atlas
  /// [tile]: the faces 4-5 tile covers only the upper half.
  static gpu.Viewport _pointCacheViewport(ShadowAtlasTile tile, int index) =>
      gpu.Viewport(
        x: tile.x,
        y: tile.y,
        width: tile.size,
        height: index == 0 ? tile.size : tile.size ~/ 2,
      );

  static gpu.Viewport _viewport(ShadowAtlasTile tile) =>
      gpu.Viewport(x: tile.x, y: tile.y, width: tile.size, height: tile.size);

  /// Whether anything casts the directional light's shadow from outside its
  /// cached static tiles.
  bool _hasDynamicCasters() {
    if (_canvasCamera != null && _renderScene.canvas.hasShadowCasters) {
      return true;
    }
    for (final item in _renderScene.items) {
      if (shadowCasterAccepted(
        item,
        ShadowCasterFilter.dynamicOnly,
        _casterChannelMask,
      )) {
        return true;
      }
    }
    return false;
  }

  /// Replays a cascade's cached static content into its atlas [tile],
  /// writing the stored depth to both the color channel and the fragment
  /// depth so the dynamic casters drawn after depth-test against it.
  void _encodeTileCopy(
    gpu.RenderPass pass,
    ShadowAtlasTile tile,
    gpu.Texture source,
  ) => _encodeCopy(pass, _viewport(tile), source);

  /// Replays [source] into [viewport] of the atlas, as [_encodeTileCopy].
  void _encodeCopy(
    gpu.RenderPass pass,
    gpu.Viewport viewport,
    gpu.Texture source,
  ) {
    pass.setViewport(viewport);
    pass.clearBindings();
    final pipeline = resolvePipeline(_copyVertexShader, _copyFragmentShader);
    pass.bindPipeline(pipeline);
    pass.setColorBlendEnable(false);
    pass.setCullMode(gpu.CullMode.none);
    pass.setPrimitiveType(gpu.PrimitiveType.triangle);
    pass.setDepthWriteEnable(true);
    pass.setDepthCompareOperation(gpu.CompareFunction.always);
    bindVertexBufferCompat(pass, _quadView, 6);
    pass.bindTexture(
      _copyFragmentShader.cachedUniformSlot('source_texture'),
      source,
    );
    drawCompat(pass, 6);
  }

  // Converts depth atlas to FP32 VSM moments (d, d^2 + slope bias) and runs a
  // dense unit-step separable Gaussian blur per cascade tile clamped to tile
  // bounds. FP32 avoids FP16 depth quantization and variance cancellation bands
  // on curved shadow receivers, and nearest sampling keeps float32 portable
  // across every backend.
  // TODO(vsm-rg32f): switch VSM moments to PixelFormat.r32g32Float once
  // Flutter GPU exposes a 2-channel 32-bit float format to halve memory use.
  gpu.Texture _buildVsmMomentsAtlas(
    RenderGraphContext context,
    gpu.Texture depthAtlas,
    ShadowAtlasLayout layout,
  ) {
    final tileEdge = layout.cascadeResolution;
    final momentsA = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: layout.width,
        height: layout.height,
        format: gpu.PixelFormat.r32g32b32a32Float,
        debugName: 'vsm_moments_a',
      ),
    );
    // Size the horizontal-blur scratch target to a single cascade tile so
    // intermediate VSM memory stays 1/N of the cascade block even when no
    // punctual shadow shelves exist.
    final momentsB = context.texturePool.acquireScoped(
      TransientTextureDescriptor.color(
        width: tileEdge,
        height: tileEdge,
        format: gpu.PixelFormat.r32g32b32a32Float,
        debugName: 'vsm_moments_b',
      ),
    );

    // 1. Depth -> moments conversion across the atlas.
    final convertCmd = context.beginCommandBuffer();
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
    context.finishCommandBuffer(convertCmd);

    final blurRadius = (_directionalSoftness * 24.0).round().clamp(1, 16);
    final blurPipeline = resolvePipeline(_copyVertexShader, _vsmBlurShader);
    final invAtlasW = 1.0 / layout.width;
    final invAtlasH = 1.0 / layout.height;
    final invTile = 1.0 / tileEdge;
    final tileViewport = gpu.Viewport(
      x: 0,
      y: 0,
      width: tileEdge,
      height: tileEdge,
    );

    final blurCmd = context.beginCommandBuffer();
    for (var c = 0; c < _cascades.length; c++) {
      final tile = layout.cascadeTiles[c];
      final atlasRect = tile.uvRect(layout.width, layout.height);

      // Horizontal blur: cascade tile in momentsA -> single-tile momentsB.
      final hPass = blurCmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: momentsB,
            loadAction: gpu.LoadAction.dontCare,
          ),
        ),
      );
      hPass.bindPipeline(blurPipeline);
      hPass.setColorBlendEnable(false);
      hPass.setCullMode(gpu.CullMode.none);
      hPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      bindVertexBufferCompat(hPass, _quadView, 6);
      hPass.setViewport(tileViewport);
      final hInfo = Float32List(8)
        ..[0] = invAtlasW
        ..[1] = invAtlasH
        ..[2] = blurRadius.toDouble()
        ..[3] = 0.0
        ..[4] = atlasRect.x
        ..[5] = atlasRect.y
        ..[6] = atlasRect.x + atlasRect.z
        ..[7] = atlasRect.y + atlasRect.w;
      hPass.bindUniform(
        _vsmBlurShader.cachedUniformSlot('VsmBlurInfo'),
        context.transientsBuffer.emplace(ByteData.sublistView(hInfo)),
      );
      hPass.bindTexture(
        _vsmBlurShader.cachedUniformSlot('source_moments'),
        momentsA,
        sampler: _vsmNearestClamp,
      );
      drawCompat(hPass, 6);

      // Vertical blur: single-tile momentsB -> cascade tile in momentsA.
      final vPass = blurCmd.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: momentsA,
            loadAction: gpu.LoadAction.load,
          ),
        ),
      );
      vPass.bindPipeline(blurPipeline);
      vPass.setColorBlendEnable(false);
      vPass.setCullMode(gpu.CullMode.none);
      vPass.setPrimitiveType(gpu.PrimitiveType.triangle);
      bindVertexBufferCompat(vPass, _quadView, 6);
      vPass.setViewport(_viewport(tile));
      final vInfo = Float32List(8)
        ..[0] = invTile
        ..[1] = invTile
        ..[2] = 0.0
        ..[3] = blurRadius.toDouble()
        ..[4] = 0.0
        ..[5] = 0.0
        ..[6] = 1.0
        ..[7] = 1.0;
      vPass.bindUniform(
        _vsmBlurShader.cachedUniformSlot('VsmBlurInfo'),
        context.transientsBuffer.emplace(ByteData.sublistView(vInfo)),
      );
      vPass.bindTexture(
        _vsmBlurShader.cachedUniformSlot('source_moments'),
        momentsB,
        sampler: _vsmNearestClamp,
      );
      drawCompat(vPass, 6);
    }
    context.finishCommandBuffer(blurCmd);
    context.texturePool.releaseScoped(momentsB);
    return momentsA;
  }
}
