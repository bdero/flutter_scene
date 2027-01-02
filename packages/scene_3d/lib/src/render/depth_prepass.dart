import 'dart:typed_data';
import 'dart:math' as math;

import 'package:scene_core/src/base/geometry.dart';
import 'package:scene_3d/src/render/viewport_camera.dart';
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/clipping.dart' show clipInUse;
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_3d/src/mesh_draw.dart';
import 'package:scene_3d/src/render/instance_packing.dart';
import 'package:scene_3d/src/render/mesh_draw_selection.dart';
import 'package:scene_3d/src/render/canvas_world_encoding.dart';

import 'package:scene_3d/src/geometry/vertex_layout.dart'
    show VertexLayoutDescriptor;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/camera.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/geometry/geometry.dart'
    show
        Geometry,
        SkinnedGeometry,
        UnskinnedGeometry,
        emplaceUnskinnedFrameInfo;
import 'package:scene_3d/src/material/material.dart'
    show Material, samplerOrPlaceholder;
import 'package:scene_3d/src/render/draw_recorder.dart';
import 'package:scene_3d/src/render/render_graph.dart';
import 'package:scene_3d/src/render/render_layers.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show
        cachedRenderPipeline,
        currentSceneEncoderViewport,
        drawOrRejectPipeline,
        tryResolvePipeline;
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/render/pass_camera.dart';
import 'package:scene_3d/src/render/region_copy.dart' show drawTextureCopy;
import 'package:scene_3d/src/render/instance_batching.dart';
import 'package:scene_3d/src/material/vertex_attributes.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/render/velocity_pass.dart'
    show kVelocityBlackboardKey, itemNeedsVelocity;

/// Blackboard key set to true when [DepthPrepass] already produced the
/// velocity output (via MRT) or confirmed no moving items are visible.
const String kVelocityHandledBlackboardKey = 'velocity_handled';

/// Blackboard key carrying the visible moving items culled by [DepthPrepass]
/// so a fallback [VelocityPass] skips a second scene frustum cull.
const String kPrepassMovingItemsBlackboardKey = 'prepass_moving_items';

/// Render-graph blackboard key under which [DepthPrepass] publishes the
/// camera linear-depth texture: planar view-space depth (world units) in
/// the red channel, with the far value where no geometry was drawn.
/// [TranslucentDepthPatchPass] republishes it with translucent depth
/// patched in.
const String kLinearDepthBlackboardKey = 'linear_depth';

/// Render-graph blackboard key under which [DepthPrepass] publishes its
/// hardware depth-stencil attachment, only when constructed with
/// `keepDepthStencil`. [TranslucentDepthPatchPass] loads it to depth-test
/// translucent surfaces against the opaque scene.
const String kPrepassDepthStencilBlackboardKey = 'prepass_depth_stencil';

/// Renders the opaque scene's depth from the camera into a linear-depth
/// color target and publishes it on the render-graph blackboard.
///
/// Screen-space effects (ambient occlusion today, and depth-aware effects
/// later) read this to reconstruct view-space positions. The prepass also
/// primes early-Z for the following color pass.
///
/// Planar view-space depth is written into the red channel of a
/// floating-point color target (rather than relying on a shader-readable
/// depth-stencil texture), mirroring how the shadow pass stores depth in a
/// color attachment. That keeps the texture sampleable identically on
/// every backend.
class DepthPrepass extends RenderGraphPass {
  DepthPrepass({
    required Camera camera,
    required RenderScene renderScene,
    required Size2D dimensions,
    required Vector3 cameraForward,
    required double farDepth,
    Size2D? viewDimensions,
    int layerMask = kRenderLayerAll,
    Set<Node>? excludeNodes,
    bool writeNormals = false,
    bool writeVelocity = false,
    bool keepDepthStencil = false,
    Vector3? cameraRight,
    Vector3? cameraUp,
    List<Plane> cullingPlanes = const [],
    Frustum? cullingFrustum,
    Matrix4? cameraTransform,
    Matrix4? previousViewProjection,
    Vector2? currentJitterNdc,
    Vector2? previousJitterNdc,
    bool primaryView = false,
    int frameSerial = -1,
    Vector3? previousCameraPosition,
  }) : _primaryView = primaryView,
       _frameSerial = frameSerial,
       _previousCameraPosition = previousCameraPosition,
       _cullingFrustum = cullingFrustum,
       _camera = camera,
       _renderScene = renderScene,
       _dimensions = dimensions,
       _viewDimensions = viewDimensions ?? dimensions,
       _cameraForward = cameraForward,
       _farDepth = farDepth,
       _layerMask = layerMask,
       _excludeNodes = excludeNodes,
       _cullingPlanes = cullingPlanes,
       _writeNormals = writeNormals,
       _writeVelocity = writeVelocity,
       _keepDepthStencil = keepDepthStencil,
       _cameraRight = cameraRight ?? Vector3.zero(),
       _cameraUp = cameraUp ?? Vector3.zero(),
       _cameraTransform = cameraTransform,
       _previousViewProjection = previousViewProjection,
       _currentJitterNdc = currentJitterNdc ?? Vector2.zero(),
       _previousJitterNdc = previousJitterNdc ?? Vector2.zero();

  final Matrix4? _cameraTransform;
  final Matrix4? _previousViewProjection;
  final Vector2 _currentJitterNdc;
  final Vector2 _previousJitterNdc;
  final bool _primaryView;
  final Frustum? _cullingFrustum;

  // What [itemNeedsVelocity] asks a material's vertex stage about, the count
  // of drawn frames and where the camera was last frame (null on its first).
  final int _frameSerial;
  final Vector3? _previousCameraPosition;

  final Camera _camera;
  final RenderScene _renderScene;
  final Size2D _dimensions;

  // The size of the view's color target, which a geometry sized in pixels
  // (point sprites) measures against. This pass may draw at a lower size.
  final Size2D _viewDimensions;
  final Vector3 _cameraForward;
  final double _farDepth;
  final int _layerMask;
  final Set<Node>? _excludeNodes;
  final List<Plane> _cullingPlanes;

  // When set, the prepass also writes the interpolated view-space normal
  // into the linear-depth target's green/blue/alpha channels (the depth uses
  // only red), for screen-space reflections. This forces the full vertex
  // shader (the depth-only position path carries no normal), so it is left
  // off when only ambient occlusion needs the prepass.
  final bool _writeNormals;

  // When set, emits screen-space velocity alongside linear depth via MRT when
  // all visible prepass items qualify, or hands culled moving items to
  // [VelocityPass] otherwise.
  final bool _writeVelocity;

  // When set, the depth-stencil attachment is stored (instead of the default
  // discard) and published, so [TranslucentDepthPatchPass] can test against
  // it later in the frame. Off unless a patch will actually run; the extra
  // store costs bandwidth on tiled GPUs.
  final bool _keepDepthStencil;
  final Vector3 _cameraRight;
  final Vector3 _cameraUp;

  static final gpu.Shader _depthVelocityVertexShader =
      baseShaderLibrary['DepthVelocityUnskinnedVertex']!;
  static final gpu.Shader _depthVelocityFragmentShader =
      baseShaderLibrary['LinearDepthVelocityFragment']!;
  static Float32List _mrtInstanceScratch = Float32List(32 * 64);

  static Float32List _ensureMrtScratch(int floatCount) {
    if (_mrtInstanceScratch.length >= floatCount) return _mrtInstanceScratch;
    var next = _mrtInstanceScratch.length;
    while (next < floatCount) {
      next <<= 1;
    }
    return _mrtInstanceScratch = Float32List(next);
  }

  @override
  String get name => 'DepthPrepass';

  bool _supportsMrtDepthVelocity(RenderItem item) {
    final geometry = item.geometry;
    if (geometry is SkinnedGeometry) return false;
    if (geometry.depthOnlyVertex == null) return false;
    if (geometry.depthVelocityLayout == null) return false;
    if (hasMeshDrawSelector(item)) return false;
    if (item.instanceTransforms != null) return false;
    if (item.material.depthAlphaMasked) return false;
    if (clipInUse && clipCutsDraw(geometry, item.material)) return false;
    if (item.material.depthSurfaceShader(DepthSurfaceKind.linearDepth) !=
        null) {
      return false;
    }
    if (item.material.vertexShaderForGeometry(geometry, depth: true) != null) {
      return false;
    }
    if (item.material.needsFullVertexForDepth(geometry)) return false;
    return true;
  }

  @override
  void execute(RenderGraphContext context) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();
    currentSceneEncoderViewport = _viewDimensions;

    final cameraTransform =
        _cameraTransform ?? rasterViewTransformOf(_camera, _dimensions);
    final frustum = _cullingFrustum ?? cullingFrustumOf(_camera, _dimensions);
    final raster = depthRasterOf(_camera);

    // Cull once up front so we know which visible items move and can partition
    // standard unskinned items onto the merged MRT depth+velocity path.
    final mrtItems = <RenderItem>[];
    final regularItems = <RenderItem>[];
    final fallbackMovingItems = <RenderItem>[];
    var mrtHasMoving = false;
    // Cut out canvas layers write their depth and motion on the
    // single-target path.
    // TODO(canvas-merged-velocity): draw them in the merged pass too.
    final canvasMoves =
        _writeVelocity &&
        hasCanvasWorld(_renderScene, sceneReferred: true, cutout: true);
    final allowMrt =
        _writeVelocity &&
        !_writeNormals &&
        _previousViewProjection != null &&
        !canvasMoves &&
        gpu.gpuHost.capabilities.multipleColorAttachments;
    final previousCameraPosition = _previousCameraPosition;
    final cameraMoved =
        previousCameraPosition != null &&
        previousCameraPosition != _camera.position;
    _renderScene.cull(
      frustum,
      (item) {
        if (!item.drawsColor) return;
        if ((item.layers & _layerMask) == 0) return;
        if (!item.material.depthPrepassParticipates) return;
        final excluded = _excludeNodes;
        if (excluded != null && isNodeExcluded(item.sourceNode, excluded)) {
          return;
        }
        if (!item.cullVisibleInstances(frustum, _cullingPlanes)) return;
        if (allowMrt && _supportsMrtDepthVelocity(item)) {
          mrtItems.add(item);
          if (item.isMoving) mrtHasMoving = true;
        } else {
          regularItems.add(item);
          if (_writeVelocity &&
              itemNeedsVelocity(
                item,
                frameSerial: _frameSerial,
                cameraMoved: cameraMoved,
              )) {
            fallbackMovingItems.add(item);
          }
        }
      },
      additionalPlanes: _cullingPlanes,
      sourceItems: _excludeNodes != null,
    );

    final anyMoving =
        mrtHasMoving || fallbackMovingItems.isNotEmpty || canvasMoves;
    if (_writeVelocity && !anyMoving) {
      context.blackboard.set(kVelocityHandledBlackboardKey, true);
    }

    if (allowMrt && mrtHasMoving) {
      _executeMergedDepthVelocity(
        context,
        width: width,
        height: height,
        cameraTransform: cameraTransform,
        frustum: frustum,
        raster: raster,
        mrtItems: mrtItems,
        regularItems: regularItems,
        fallbackMovingItems: fallbackMovingItems,
      );
      return;
    }

    // No moving MRT items: combine all culled items on the single-color path.
    if (mrtItems.isNotEmpty) {
      regularItems.addAll(mrtItems);
    }
    final needsFallbackVelocity = _writeVelocity && anyMoving;
    final storeDepthStencil = _keepDepthStencil || needsFallbackVelocity;

    // fp32 (not fp16): the occlusion pass reconstructs view-space positions
    // and normals from this depth, and fp16's ~11-bit mantissa quantizes it
    // into visibly banded steps (the same reason the shadow map is fp32).
    // Depth alone fills the red channel; the normals take the other three.
    final linearDepth = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: _writeNormals
            ? gpu.PixelFormat.r32g32b32a32Float
            : gpu.PixelFormat.r32Float,
        debugName: 'linear_depth',
        // The kept and transient depth attachments below are different
        // textures, so the color target gets a ring per setup.
        attachmentKey: storeDepthStencil ? 'depth_stored' : 'depth_transient',
      ),
    );
    // A kept depth-stencil cannot live in transient tile memory (storing a
    // deviceTransient attachment is invalid); allocate it device-private so
    // the patch pass can reload it later in the frame.
    final depth = context.texturePool.acquire(
      storeDepthStencil
          ? TransientTextureDescriptor(
              width: width,
              height: height,
              format: raster.depthStencilFormat,
              enableShaderReadUsage: false,
              debugName: 'depth_prepass_depth',
            )
          : TransientTextureDescriptor.depth(
              width: width,
              height: height,
              format: raster.depthStencilFormat,
              debugName: 'depth_prepass_depth',
            ),
    );
    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(
        texture: linearDepth,
        // Background texels (no geometry) read as the far plane, i.e. fully
        // unoccluded for any consumer.
        clearValue: Vector4(_farDepth, 0.0, 0.0, 1.0),
      ),
      depthStencilAttachment: gpu.DepthStencilAttachment(
        texture: depth,
        depthClearValue: raster.clearDepth,
        depthStoreAction: storeDepthStencil
            ? gpu.StoreAction.store
            : gpu.StoreAction.dontCare,
      ),
    );

    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);
    final encoder = _DepthPrepassEncoder(
      renderPass,
      context.transientsBuffer,
      cameraTransform,
      frustum,
      raster,
      _camera.position,
      _cameraForward,
      _layerMask,
      _cullingPlanes,
      writeNormals: _writeNormals,
      cameraRight: _cameraRight,
      cameraUp: _cameraUp,
      primaryView: _primaryView,
    );
    encoder.addPreculled(regularItems);
    encoder.flush();
    encodeCanvasWorldLinearDepth(
      renderPass,
      renderScene: _renderScene,
      camera: _camera,
      viewProjection:
          _cameraTransform ?? rasterViewTransformOf(_camera, _dimensions),
      targetSize: _dimensions,
      uniforms: context.transientsBuffer,
    );
    context.finishCommandBuffer(commandBuffer);

    context.blackboard.set(kLinearDepthBlackboardKey, linearDepth);
    if (storeDepthStencil) {
      context.blackboard.set(kPrepassDepthStencilBlackboardKey, depth);
    }
    if (needsFallbackVelocity) {
      context.blackboard.set(
        kPrepassMovingItemsBlackboardKey,
        fallbackMovingItems,
      );
    }
  }

  void _executeMergedDepthVelocity(
    RenderGraphContext context, {
    required int width,
    required int height,
    required Matrix4 cameraTransform,
    required Frustum frustum,
    required DepthRaster raster,
    required List<RenderItem> mrtItems,
    required List<RenderItem> regularItems,
    required List<RenderItem> fallbackMovingItems,
  }) {
    final hasRegular = regularItems.isNotEmpty;
    final needsFallbackVelocity = fallbackMovingItems.isNotEmpty;
    final keepDepthAfterMrt = _keepDepthStencil || needsFallbackVelocity;
    // If regular (non-MRT) items run first, depth must be device-private so
    // the MRT pass can reload it with LoadAction.load.
    final depthDevicePrivate = hasRegular || keepDepthAfterMrt;

    final linearDepth = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: width,
        height: height,
        format: gpu.PixelFormat.r32Float,
        debugName: 'linear_depth',
        attachmentKey: depthDevicePrivate
            ? 'depth_vel_stored'
            : 'depth_vel_transient',
      ),
    );
    final velocityTexture = context.texturePool.acquire(
      TransientTextureDescriptor(
        width: width,
        height: height,
        format: gpu.PixelFormat.r16g16b16a16Float,
        debugName: 'velocity_pass_output',
        attachmentKey: depthDevicePrivate
            ? 'mrt_depth_stored'
            : 'mrt_depth_transient',
      ),
    );
    final depth = context.texturePool.acquire(
      depthDevicePrivate
          ? TransientTextureDescriptor(
              width: width,
              height: height,
              format: raster.depthStencilFormat,
              enableShaderReadUsage: false,
              debugName: 'depth_prepass_depth',
            )
          : TransientTextureDescriptor.depth(
              width: width,
              height: height,
              format: raster.depthStencilFormat,
              debugName: 'depth_prepass_depth',
            ),
    );

    final commandBuffer = context.beginCommandBuffer();

    // Non-MRT items (custom vertex/depth shaders, skinned, instanced) draw
    // first so their depth blocks occluded moving MRT items from writing
    // velocity into their pixels.
    if (hasRegular) {
      final regularTarget = gpu.RenderTarget.singleColor(
        gpu.ColorAttachment(
          texture: linearDepth,
          clearValue: Vector4(_farDepth, 0.0, 0.0, 1.0),
        ),
        depthStencilAttachment: gpu.DepthStencilAttachment(
          texture: depth,
          depthClearValue: raster.clearDepth,
          depthStoreAction: gpu.StoreAction.store,
        ),
      );
      final regularPass = commandBuffer.createRenderPass(regularTarget);
      final regularEncoder = _DepthPrepassEncoder(
        regularPass,
        context.transientsBuffer,
        cameraTransform,
        frustum,
        raster,
        _camera.position,
        _cameraForward,
        _layerMask,
        _cullingPlanes,
        writeNormals: false,
        cameraRight: _cameraRight,
        cameraUp: _cameraUp,
        primaryView: _primaryView,
      );
      regularEncoder.addPreculled(regularItems);
      regularEncoder.flush();
    }

    final target = gpu.RenderTarget(
      colorAttachments: [
        gpu.ColorAttachment(
          texture: linearDepth,
          loadAction: hasRegular ? gpu.LoadAction.load : gpu.LoadAction.clear,
          clearValue: Vector4(_farDepth, 0.0, 0.0, 1.0),
        ),
        gpu.ColorAttachment(
          texture: velocityTexture,
          clearValue: Vector4.zero(),
        ),
      ],
      depthStencilAttachment: gpu.DepthStencilAttachment(
        texture: depth,
        depthLoadAction: hasRegular
            ? gpu.LoadAction.load
            : gpu.LoadAction.clear,
        depthClearValue: raster.clearDepth,
        depthStoreAction: keepDepthAfterMrt
            ? gpu.StoreAction.store
            : gpu.StoreAction.dontCare,
      ),
    );

    final renderPass = commandBuffer.createRenderPass(target);
    renderPass.setDepthWriteEnable(true);
    renderPass.setDepthCompareOperation(raster.nearerOrEqual);
    renderPass.setColorBlendEnable(false, colorAttachmentIndex: 0);
    renderPass.setColorBlendEnable(false, colorAttachmentIndex: 1);

    final frameInfo = Float32List(44);
    frameInfo.setRange(0, 16, cameraTransform.storage);
    frameInfo.setRange(16, 32, _previousViewProjection!.storage);
    frameInfo[32] = _currentJitterNdc.x;
    frameInfo[33] = _currentJitterNdc.y;
    frameInfo[34] = _previousJitterNdc.x;
    frameInfo[35] = _previousJitterNdc.y;
    frameInfo[36] = _camera.position.x;
    frameInfo[37] = _camera.position.y;
    frameInfo[38] = _camera.position.z;
    frameInfo[40] = _cameraForward.x;
    frameInfo[41] = _cameraForward.y;
    frameInfo[42] = _cameraForward.z;
    final frameInfoView = context.transientsBuffer.emplace(
      ByteData.sublistView(frameInfo),
    );

    final items = mrtItems;
    items.sort((a, b) {
      var cmp = a.geometryIdentity.compareTo(b.geometryIdentity);
      if (cmp != 0) return cmp;
      cmp = (a.isMoving ? 1 : 0).compareTo(b.isMoving ? 1 : 0);
      if (cmp != 0) return cmp;
      cmp = (a.windingFlipped ? 1 : 0).compareTo(b.windingFlipped ? 1 : 0);
      if (cmp != 0) return cmp;
      cmp = a.material.renderCullMode.index.compareTo(
        b.material.renderCullMode.index,
      );
      if (cmp != 0) return cmp;
      cmp = a.material.depthLayer.compareTo(b.material.depthLayer);
      if (cmp != 0) return cmp;
      cmp = a.material.tieBreakRank.compareTo(b.material.tieBreakRank);
      if (cmp != 0) return cmp;
      return a.material.depthBias.compareTo(b.material.depthBias);
    });

    final drawInfo = Float32List(8);
    gpu.RenderPipeline? boundPipeline;
    var index = 0;
    while (index < items.length) {
      final first = items[index];
      final geomId = first.geometryIdentity;
      final isMoving = first.isMoving;
      final flipped = first.windingFlipped;
      final cullMode = first.material.renderCullMode;
      final depthLayer = first.material.depthLayer;
      final tieBreakRank = first.material.tieBreakRank;
      final depthBias = first.material.depthBias;

      var end = index + 1;
      while (end < items.length) {
        final next = items[end];
        if (next.geometryIdentity != geomId ||
            next.isMoving != isMoving ||
            next.windingFlipped != flipped ||
            next.material.renderCullMode != cullMode ||
            next.material.depthLayer != depthLayer ||
            next.material.tieBreakRank != tieBreakRank ||
            next.material.depthBias != depthBias) {
          break;
        }
        end++;
      }

      final geometry = first.geometry;
      final layout = geometry.depthVelocityLayout!;
      final pipeline =
          cachedRenderPipeline(
            _depthVelocityVertexShader,
            _depthVelocityFragmentShader,
            layout,
          ) ??
          tryResolvePipeline(
            _depthVelocityVertexShader,
            _depthVelocityFragmentShader,
            vertexLayout: layout,
          );
      if (pipeline == null) {
        index = end;
        continue;
      }
      if (!identical(boundPipeline, pipeline)) {
        renderPass.clearBindings();
        renderPass.bindPipeline(pipeline);
        renderPass.bindUniform(
          _depthVelocityVertexShader.cachedUniformSlot(
            'DepthVelocityFrameInfo',
          ),
          frameInfoView,
        );
        renderPass.bindUniform(
          _depthVelocityFragmentShader.cachedUniformSlot(
            'DepthVelocityFrameInfo',
          ),
          frameInfoView,
        );
        boundPipeline = pipeline;
      }

      renderPass.setCullMode(cullMode);
      renderPass.setPrimitiveType(geometry.primitiveType);
      renderPass.setWindingOrder(
        flipped
            ? gpu.WindingOrder.clockwise
            : gpu.WindingOrder.counterClockwise,
      );

      setCurrentDrawDepthOffset(raster, depthLayer, tieBreakRank);
      drawInfo.setRange(0, 4, currentDrawDepthOffset);
      drawInfo[4] = depthBias;
      drawInfo[5] = isMoving ? 1.0 : 0.0;
      renderPass.bindUniform(
        _depthVelocityVertexShader.cachedUniformSlot('DepthVelocityDrawInfo'),
        context.transientsBuffer.emplace(ByteData.sublistView(drawInfo)),
      );

      final count = end - index;
      final floatCount = count * 32;
      final scratch = _ensureMrtScratch(floatCount);
      for (var i = 0; i < count; i++) {
        final item = items[index + i];
        final base = i * 32;
        scratch.setRange(base, base + 16, item.worldTransform.storage);
        scratch.setRange(
          base + 16,
          base + 32,
          isMoving
              ? item.previousWorldTransform.storage
              : item.worldTransform.storage,
        );
      }

      geometry.bindPositionStream(renderPass);
      renderPass.bindVertexBuffer(
        instanceTransients.emplaceTyped(
          Float32List.sublistView(scratch, 0, floatCount),
        ),
        slot: 1,
      );
      drawOrRejectPipeline(
        renderPass,
        geometry,
        pipeline,
        instanceCount: count,
      );
      index = end;
    }

    context.finishCommandBuffer(commandBuffer);
    context.blackboard.set(kLinearDepthBlackboardKey, linearDepth);
    context.blackboard.set(kVelocityBlackboardKey, velocityTexture);
    if (needsFallbackVelocity) {
      context.blackboard.set(
        kPrepassMovingItemsBlackboardKey,
        fallbackMovingItems,
      );
    } else {
      context.blackboard.set(kVelocityHandledBlackboardKey, true);
    }
    if (keepDepthAfterMrt) {
      context.blackboard.set(kPrepassDepthStencilBlackboardKey, depth);
    }
  }
}

/// Publishes a copy of the prepass linear depth with translucent
/// depth-carrying surfaces patched in, after the passes that need
/// opaque-only depth (ambient occlusion, reflections) and before the ones
/// that want the visible surface (depth of field).
///
/// Draws items whose material is translucent but declares
/// [Material.translucentEffectsDepth] (fmat `depth_write: true` or
/// `effects_depth: true`, or a transmissive [PhysicallyBasedMaterial]), cut
/// by the material's own alpha where it supplies a depth fragment,
/// depth-tested against the opaque
/// scene through the prepass depth-stencil. Without this, depth of field
/// reads the backdrop's depth at a glass surface's pixels and smears the
/// backdrop's blur across it. Content seen through the surface inherits the
/// surface's depth, the same tradeoff every depth-writing translucency
/// scheme accepts.
///
/// Requires [DepthPrepass] to have run with `keepDepthStencil`; does
/// nothing when either blackboard texture is absent or no visible item
/// qualifies. The prepass texture is left as it was, so passes that read the
/// blackboard key before this one see opaque-only depth and normals. Custom
/// render passes from [RenderStage.afterScene] on read the patched copy and
/// therefore see patched depth and normals at depth-writing translucent
/// pixels; that is the visible-surface semantics depth of field and
/// depth-fogging passes want, and the accepted tradeoff for any pass wanting
/// opaque-only geometry.
class TranslucentDepthPatchPass extends RenderGraphPass {
  TranslucentDepthPatchPass({
    required Camera camera,
    required RenderScene renderScene,
    required Vector3 cameraForward,
    int layerMask = kRenderLayerAll,
    List<Plane> cullingPlanes = const [],
    Frustum? cullingFrustum,
    bool primaryView = false,
  }) : _camera = camera,
       _renderScene = renderScene,
       _cameraForward = cameraForward,
       _layerMask = layerMask,
       _cullingPlanes = cullingPlanes,
       _cullingFrustum = cullingFrustum,
       _primaryView = primaryView;

  final Camera _camera;
  final RenderScene _renderScene;
  final Vector3 _cameraForward;
  final int _layerMask;
  final List<Plane> _cullingPlanes;
  final Frustum? _cullingFrustum;
  // Whether this is a screen view, for mesh draw selectors, so the patch
  // draws what the color pass drew.
  final bool _primaryView;

  @override
  String get name => 'TranslucentDepthPatchPass';

  static bool _qualifies(RenderItem item) =>
      !item.material.drawsOpaque && item.material.translucentEffectsDepth;

  @override
  void execute(RenderGraphContext context) {
    final linearDepth = context.blackboard.get<gpu.Texture>(
      kLinearDepthBlackboardKey,
    );
    final depthStencil = context.blackboard.get<gpu.Texture>(
      kPrepassDepthStencilBlackboardKey,
    );
    if (linearDepth == null || depthStencil == null) return;

    // Collect qualifying items before opening a render pass, so a scene with
    // no depth-carrying translucents pays only this walk.
    final dimensions = Size2D(
      linearDepth.width.toDouble(),
      linearDepth.height.toDouble(),
    );
    final frustum = _cullingFrustum ?? cullingFrustumOf(_camera, dimensions);
    final records = <RenderItem>[];
    _renderScene.cull(frustum, (item) {
      if (!item.drawsColor) return;
      if ((item.layers & _layerMask) == 0) return;
      if (!_qualifies(item)) return;
      if (!item.cullVisibleInstances(frustum, _cullingPlanes)) return;
      records.add(item);
    }, additionalPlanes: _cullingPlanes);
    if (records.isEmpty) return;

    // Impeller's Vulkan backend reuses the first render pass built for a
    // color texture whatever load action a later pass asks for, so loading
    // the prepass target here would clear it. The patch draws into its own
    // texture instead, seeded with a copy of the prepass depth, and publishes
    // that one.
    // TODO(vulkan-render-pass-cache): load into the prepass target again and
    // drop the copy and its extra ring once the pubspec Flutter floor carries
    // an engine fix for flutter/flutter#193804.
    final patched = context.texturePool.acquire(
      TransientTextureDescriptor.color(
        width: linearDepth.width,
        height: linearDepth.height,
        format: linearDepth.format,
        debugName: 'linear_depth_patched',
      ),
    );
    final target = gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: patched),
      depthStencilAttachment: gpu.DepthStencilAttachment(
        texture: depthStencil,
        depthLoadAction: gpu.LoadAction.load,
      ),
    );
    final commandBuffer = context.beginCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);
    drawTextureCopy(renderPass, linearDepth);
    final encoder = _DepthPrepassEncoder(
      renderPass,
      context.transientsBuffer,
      rasterViewTransformOf(_camera, dimensions),
      frustum,
      depthRasterOf(_camera),
      _camera.position,
      _cameraForward,
      _layerMask,
      _cullingPlanes,
      writeNormals: false,
      cameraRight: Vector3.zero(),
      cameraUp: Vector3.zero(),
      translucentPatch: true,
      primaryView: _primaryView,
    );
    for (final item in records) {
      encoder.submit(item);
    }
    encoder.flush();
    context.finishCommandBuffer(commandBuffer);
    context.blackboard.set(kLinearDepthBlackboardKey, patched);
  }
}

/// Records each opaque object's planar view-space depth into the prepass
/// render pass, from the camera's point of view.
///
/// Mirrors `ShadowEncoder`: it reuses the engine's standard vertex shaders
/// (so unskinned and skinned geometry are both covered) paired with the
/// `LinearDepthFragment` shader, and supplies the camera view-projection in
/// place of the light-space matrix. Translucent objects do not write depth.
class _DepthPrepassEncoder {
  _DepthPrepassEncoder(
    this._renderPass,
    this._transientsBuffer,
    this._cameraTransform,
    this.frustum,
    this._raster,
    this._cameraPosition,
    this._cameraForward,
    this._layerMask,
    this._cullingPlanes, {
    required bool writeNormals,
    required Vector3 cameraRight,
    required Vector3 cameraUp,
    bool translucentPatch = false,
    bool primaryView = false,
  }) : _writeNormals = writeNormals,
       _translucentPatch = translucentPatch,
       _primaryView = primaryView {
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setColorBlendEnable(false);
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
    // Winding and culling are matched to each material per draw in [submit]
    // (winding follows the node/instance parity, culling follows the material's
    // own mode), so the same faces the color pass draws contribute depth.
    _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
    // The camera axes are constant across the pass. Pack them once; the
    // encoded UBO is memoized, re-emplaced only when SSR fields change, and
    // rebound when the UBO changes or on shader/pipeline switches (where
    // clearBindings drops pass bindings). The normal-writing path also needs
    // the right/up axes to rotate the world normal into view space; the
    // depth-only path uses just forward.
    if (writeNormals) {
      _depthInfo = Float32List(28)
        ..[0] = _cameraForward.x
        ..[1] = _cameraForward.y
        ..[2] = _cameraForward.z
        ..[4] = cameraRight.x
        ..[5] = cameraRight.y
        ..[6] = cameraRight.z
        ..[8] = cameraUp.x
        ..[9] = cameraUp.y
        ..[10] = cameraUp.z;
    } else {
      _depthInfo = Float32List(4)
        ..[0] = _cameraForward.x
        ..[1] = _cameraForward.y
        ..[2] = _cameraForward.z;
    }
  }

  final gpu.RenderPass _renderPass;
  final TransientWriter _transientsBuffer;
  // The view-projection draws rasterize with (see DepthRaster).
  final Matrix4 _cameraTransform;
  final DepthRaster _raster;
  final Vector3 _cameraPosition;
  final Vector3 _cameraForward;
  late final bool _orthographic = PassCamera.fromViewProjection(
    _cameraTransform,
  ).orthographic;
  final int _layerMask;
  final List<Plane> _cullingPlanes;
  final bool _writeNormals;

  // Whether this encodes a screen view's camera, for [MeshDrawSelector]s.
  final bool _primaryView;

  // Flips the item filter from the prepass's opaque set to the translucent
  // depth-carrying set drawn by [TranslucentDepthPatchPass].
  final bool _translucentPatch;
  late final Float32List _depthInfo;

  static final gpu.Shader _depthShader =
      baseShaderLibrary['LinearDepthFragment']!;
  static final gpu.Shader _depthNormalShader =
      baseShaderLibrary['LinearDepthNormalFragment']!;
  static final gpu.Shader _maskedDepthShader =
      baseShaderLibrary['LinearDepthMaskedFragment']!;
  static final gpu.Shader _maskedDepthNormalShader =
      baseShaderLibrary['LinearDepthNormalMaskedFragment']!;

  final ClipBinding _clipBinding = ClipBinding();
  static final Float32List _clipMaskInfo = Float32List(12);

  // Binds the alpha mask of a draw cut by clip planes alone, so that it
  // keeps everything. The normal-writing fragment reads its base color from
  // the mask texture, so that draw gets the material's.
  void _bindClipOnlyMask(gpu.Shader shader, Material material) {
    final texture = _writeNormals ? material.reflectionBaseColorTexture : null;
    if (texture == null) {
      bindNoAlphaMask(_renderPass, shader, _transientsBuffer);
      return;
    }
    final transform = material.reflectionBaseColorTextureTransform;
    _clipMaskInfo
      ..[0] = -1.0
      ..[1] = 1.0
      ..[2] = 0.0
      ..[3] = 0.0
      ..[4] = transform.offset.x
      ..[5] = transform.offset.y
      ..[6] = transform.scale.x
      ..[7] = transform.scale.y
      ..[8] = math.cos(transform.rotation)
      ..[9] = math.sin(transform.rotation)
      ..[10] = material.reflectionBaseColorTextureTexCoord
          .clamp(0, 1)
          .toDouble()
      ..[11] = 0.0;
    _renderPass.bindUniform(
      shader.cachedUniformSlot('MaskInfo'),
      _transientsBuffer.emplace(scratchBytesOf(_clipMaskInfo)),
    );
    _renderPass.bindTexture(
      shader.cachedUniformSlot('mask_texture'),
      Material.whitePlaceholder(texture),
      sampler: samplerOrPlaceholder(
        texture,
        material.reflectionBaseColorTextureSampler ?? _roughnessSampler,
      ),
    );
  }

  // The roughness map is a tiled material texture; sample it with repeat.
  static final gpu.SamplerOptions _roughnessSampler = gpu.SamplerOptions(
    minFilter: gpu.MinMagFilter.linear,
    magFilter: gpu.MinMagFilter.linear,
    widthAddressMode: gpu.SamplerAddressMode.repeat,
    heightAddressMode: gpu.SamplerAddressMode.repeat,
  );

  // The fragment shader for this pass; alpha-masked materials draw through
  // the masked variant so only their opaque texels write depth.
  gpu.Shader _fragmentShaderFor(bool masked) => _writeNormals
      ? (masked ? _maskedDepthNormalShader : _depthNormalShader)
      : (masked ? _maskedDepthShader : _depthShader);
  String get _infoBlockName => _writeNormals ? 'DepthNormalInfo' : 'DepthInfo';

  /// Frustum of the camera view-projection, used for per-item culling.
  final Frustum frustum;

  /// The pipeline currently bound on the render pass, or null before the
  /// first draw. `clearBindings` leaves the pipeline in place, so
  /// consecutive objects that share one only bind it once.
  gpu.RenderPipeline? _boundPipeline;
  // Memoized uniform views and bindings for the active pass. Pipeline
  // switches call `clearBindings`, which clears `_bound*` while keeping the
  // last emplaced views reusable when the next draw matches.
  gpu.BufferView? _depthInfoView;
  gpu.Shader? _boundDepthInfoShader;
  Float32List? _lastDepthInfo;

  gpu.BufferView? _lastFrameInfoView;
  double _lastFrameInfoDepthBias = double.nan;
  int _lastFrameInfoDepthKey = -1;
  gpu.Shader? _boundFrameInfoShader;
  gpu.BufferView? _boundFrameInfoView;

  bool _depthInfoEqualsLast() {
    final last = _lastDepthInfo;
    if (last == null) return false;
    for (var i = 0; i < _depthInfo.length; i++) {
      if (_depthInfo[i] != last[i]) return false;
    }
    return true;
  }

  final List<RenderItem> _records = [];
  // See SceneEncoder._batchPool: refilled per group, read-only downstream.
  final InstanceDataBatchPool _batchPool = InstanceDataBatchPool();

  void addPreculled(List<RenderItem> items) => _records.addAll(items);

  /// Records [item]'s depth, unless it is hidden, rejected by its layer
  /// mask, or outside this encoder's set (prepass-participating items
  /// normally, which is the opaque scene plus opt-ins like the shadow
  /// catcher; translucent depth-writing items in the patch mode).
  void submit(RenderItem item) {
    if (!item.drawsColor) return;
    if ((item.layers & _layerMask) == 0) return;
    if (_translucentPatch
        ? (item.material.drawsOpaque || !item.material.translucentEffectsDepth)
        : !item.material.depthPrepassParticipates) {
      return;
    }
    if (!item.cullVisibleInstances(frustum, _cullingPlanes)) return;
    _records.add(item);
  }

  void flush() {
    _records.sort((a, b) {
      final byMaterial = a.materialIdentity.compareTo(b.materialIdentity);
      if (byMaterial != 0) return byMaterial;
      return a.geometryIdentity.compareTo(b.geometryIdentity);
    });
    var index = 0;
    while (index < _records.length) {
      final first = _records[index];
      final end = depthBatchEnd(_records, index);
      if (end > index + 1) {
        _batchPool.reset();
        for (var batchIndex = index; batchIndex < end; batchIndex++) {
          final item = _records[batchIndex];
          _batchPool.addFor(item, indices: item.visibleInstanceIndices);
        }
        final batches = _batchPool.batches;
        _encode(first, batches: batches);
        index = end;
        continue;
      }
      _encode(first);
      index++;
    }
    _records.clear();
  }

  void _encode(RenderItem item, {List<InstanceDataBatch>? batches}) {
    if (batches != null) {
      _encodeBody(item, batches: batches);
      return;
    }
    final geometry = item.geometry;
    final selection = beginMeshDraw(
      item,
      geometry,
      MeshDrawPass.depth,
      _cameraPosition,
      _primaryView,
    );
    try {
      if (selection.instanceCount == 0) return;
      _encodeBody(item, instanceLimit: selection.instanceCount);
    } finally {
      endMeshDraw(geometry);
    }
  }

  void _encodeBody(
    RenderItem item, {
    List<InstanceDataBatch>? batches,
    int? instanceLimit,
  }) {
    // Cull the same faces as the color pass; a double-sided (culling: none)
    // material must stay double-sided here, or its camera-facing back faces are
    // absent from the prepass and SSAO/SSR read the farther surface behind them.
    _renderPass.setCullMode(item.material.renderCullMode);
    final geometry = item.geometry;
    // Skinned items draw through the full bind path below; apply this item's
    // skeleton to the (possibly shared) geometry first.
    item.applyJointsTexture(geometry);
    item.applyMorphWeights(geometry);
    // A cutout `.fmat` supplies its own depth fragment, cut by its surface
    // alpha. That and an alpha-masked material both read the full-vertex
    // varyings, so they skip the position-only path.
    // An explicitly configured mask wins over the automatic surface variant.
    final surfaceShader = item.material.depthAlphaMasked
        ? null
        : item.material.depthSurfaceShader(
            _writeNormals
                ? DepthSurfaceKind.linearDepthNormal
                : DepthSurfaceKind.linearDepth,
          );
    // The user clip planes cut a draw in the masked fragments too.
    final clipped = clipInUse && clipCutsDraw(geometry, item.material);
    final masked =
        surfaceShader != null || item.material.depthAlphaMasked || clipped;
    // A clipped draw takes the masked shader's twin that tests the planes,
    // which a page may still be fetching.
    final clipTwin = clipped && surfaceShader == null
        ? clipTwinShader(
            _writeNormals
                ? 'LinearDepthNormalMaskedClipFragment'
                : 'LinearDepthMaskedClipFragment',
          )
        : null;
    if (clipped && surfaceShader == null && clipTwin == null) return;
    final fragmentShader =
        surfaceShader ?? clipTwin ?? _fragmentShaderFor(masked);
    // Unskinned geometry draws depth through a position-only shader and layout
    // (fetching only position); skinned geometry has no such variant, so it
    // falls back to its full vertex shader and bind. The normal-writing path
    // always uses the full vertex shader, since the position-only path
    // carries no normal.
    final depthVertex =
        (_writeNormals ||
            masked ||
            item.material.needsFullVertexForDepth(geometry))
        ? null
        : geometry.depthOnlyVertex;
    // A `vertex { }` material displaces geometry in the color pass, so the
    // prepass must apply the same displacement or its depth mismatches. Prefer
    // the material's vertex variant for this pass (its position-only `depth`
    // variant when the geometry has one, else the mesh-type variant), binding
    // its FrameInfo and MaterialParams against it below. This pass binds the
    // real camera transform and position, so a camera-relative displacement is
    // correct here.
    final materialVertex = item.material.vertexShaderForGeometry(
      geometry,
      depth: depthVertex != null,
    );
    // The prepass fragments read the standard varyings, which this vertex
    // stage does not write.
    // TODO(custom-depth-prepass): derive the depth from gl_FragCoord for these,
    // so ambient occlusion and reflections see them.
    // A material that brings a fragment for its geometry's own vertex stage
    // (point sprites) draws through it.
    if (depthVertex == null &&
        materialVertex == null &&
        !geometry.emitsStandardVaryings &&
        surfaceShader == null) {
      return;
    }
    final activeVertex =
        materialVertex ?? depthVertex?.shader ?? geometry.vertexShader;
    // Without a position-only path this pass runs the material's color vertex
    // variant, which declares its per-instance attribute inputs, so the
    // instance record has to be as wide here as in the color pass.
    final instanceSchema = depthVertex == null
        ? item.material.instanceAttributes
        : null;
    final attributeFloats = instanceSchema?.floatCount ?? 0;
    // The full-vertex path supplies the custom attributes its vertex shader
    // reads; the position-only path fetches none.
    final attributes = depthVertex == null
        ? item.material.vertexAttributesFor(materialVertex)
        : VertexAttributeSchema.none;
    geometry.useVertexAttributes(attributes);
    final vertexLayout =
        depthVertex?.layout ??
        geometry.instancedVertexLayoutFor(instanceSchema, attributes);
    final pipeline =
        cachedRenderPipeline(activeVertex, fragmentShader, vertexLayout) ??
        _resolvePipeline(activeVertex, fragmentShader, vertexLayout, geometry);
    // A sliced warm-up builds this pipeline in a later slice.
    if (pipeline == null) return;
    if (!identical(_boundPipeline, pipeline)) {
      _renderPass.clearBindings();
      _renderPass.bindPipeline(pipeline);
      _boundPipeline = pipeline;
      _boundDepthInfoShader = null;
      _boundFrameInfoShader = null;
      _boundFrameInfoView = null;
    }
    _renderPass.setPrimitiveType(geometry.primitiveType);
    activeDrawRecorder?.setContext(
      DrawContext(
        phase: DrawPhase.depth,
        item: item,
        geometry: geometry,
        material: item.material,
        vertexShader: activeVertex,
        fragmentShader: fragmentShader,
        pipeline: pipeline,
        batchedItems: batches?.length ?? 1,
      ),
    );
    if (_writeNormals) {
      // Carry this material's roughness, metallic, and base color so the
      // reflection trace can fade out on rough surfaces and apply metallic F0
      // Fresnel. camera_forward.w holds roughness (or 2.0 to opt out of SSR),
      // camera_right.w metallic, and camera_up.w packed sqrt-encoded RGB.
      final receiveSsr = item.material.receiveScreenSpaceReflections;
      _depthInfo[3] = receiveSsr
          ? item.material.reflectionRoughnessFactor
          : 2.0;
      final metallic = receiveSsr
          ? item.material.reflectionMetallicFactor.clamp(0.0, 1.0)
          : 0.0;
      _depthInfo[7] = metallic;
      if (metallic > 0.001) {
        final baseColor = item.material.reflectionBaseColor;
        final cr = (math.sqrt(baseColor.x.clamp(0.0, 1.0)) * 255.0)
            .round()
            .clamp(0, 255);
        final cg = (math.sqrt(baseColor.y.clamp(0.0, 1.0)) * 255.0)
            .round()
            .clamp(0, 255);
        final cb = (math.sqrt(baseColor.z.clamp(0.0, 1.0)) * 255.0)
            .round()
            .clamp(0, 255);
        _depthInfo[11] = (cr + cg * 256 + cb * 65536).toDouble();
      } else {
        _depthInfo[11] = 0.0;
      }
      final roughnessTransform =
          item.material.reflectionRoughnessTextureTransform;
      _depthInfo
        ..[12] = roughnessTransform.offset.x
        ..[13] = roughnessTransform.offset.y
        ..[14] = roughnessTransform.scale.x
        ..[15] = roughnessTransform.scale.y
        ..[16] = math.cos(roughnessTransform.rotation)
        ..[17] = math.sin(roughnessTransform.rotation)
        ..[18] = item.material.reflectionRoughnessTextureTexCoord
            .clamp(0, 1)
            .toDouble();
      final baseColorTexture =
          (metallic > 0.001 && !masked && surfaceShader == null)
          ? item.material.reflectionBaseColorTexture
          : null;
      if (baseColorTexture != null) {
        final baseColorTransform =
            item.material.reflectionBaseColorTextureTransform;
        _depthInfo
          ..[20] = baseColorTransform.offset.x
          ..[21] = baseColorTransform.offset.y
          ..[22] = baseColorTransform.scale.x
          ..[23] = baseColorTransform.scale.y
          ..[24] = math.cos(baseColorTransform.rotation)
          ..[25] = math.sin(baseColorTransform.rotation)
          ..[26] = item.material.reflectionBaseColorTextureTexCoord
              .clamp(0, 1)
              .toDouble();
      } else {
        _depthInfo
          ..[20] = 0.0
          ..[21] = 0.0
          ..[22] = 1.0
          ..[23] = 1.0
          ..[24] = 1.0
          ..[25] = 0.0
          ..[26] = 0.0;
      }
      // A surface fragment takes its roughness and base color from Surface().
      if (surfaceShader == null) {
        final roughness = item.material.reflectionRoughnessTexture;
        _renderPass.bindTexture(
          fragmentShader.cachedUniformSlot('metallic_roughness_texture'),
          Material.whitePlaceholder(roughness),
          sampler: samplerOrPlaceholder(
            roughness,
            item.material.reflectionRoughnessTextureSampler ??
                _roughnessSampler,
          ),
        );
        // The masked variant already binds baseColorTexture as mask_texture.
        if (!masked) {
          _renderPass.bindTexture(
            fragmentShader.cachedUniformSlot('base_color_texture'),
            Material.whitePlaceholder(baseColorTexture),
            sampler: samplerOrPlaceholder(
              baseColorTexture,
              item.material.reflectionBaseColorTextureSampler ??
                  _roughnessSampler,
            ),
          );
        }
      }
    }
    final depthInfoChanged =
        _depthInfoView == null || (_writeNormals && !_depthInfoEqualsLast());
    if (depthInfoChanged) {
      if (_writeNormals) {
        (_lastDepthInfo ??= Float32List(
          _depthInfo.length,
        )).setAll(0, _depthInfo);
      }
      _depthInfoView = _transientsBuffer.emplace(scratchBytesOf(_depthInfo));
    }
    if (depthInfoChanged || !identical(_boundDepthInfoShader, fragmentShader)) {
      _renderPass.bindUniform(
        fragmentShader.cachedUniformSlot(_infoBlockName),
        _depthInfoView!,
      );
      _boundDepthInfoShader = fragmentShader;
    }
    if (surfaceShader != null) {
      item.material.bindDepthSurface(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
        cameraPosition: _cameraPosition,
        cameraForward: _cameraForward,
        orthographic: _orthographic,
        viewProjection: _cameraTransform,
      );
    } else if (item.material.depthAlphaMasked) {
      item.material.bindDepthAlphaMask(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
      );
    } else if (clipInUse && masked) {
      _bindClipOnlyMask(fragmentShader, item.material);
    }
    // A clip twin and a material's own depth fragment declare the planes.
    if (clipped || surfaceShader != null) {
      _clipBinding.bind(
        _renderPass,
        fragmentShader,
        item.material,
        _transientsBuffer,
        cut: clipped,
      );
    }

    // Binds the vertex/index buffers and the per-frame uniform for one draw.
    // The position-only path resolves FrameInfo against the depth shader; the
    // skinned fallback uses the geometry's own bind (which ignores the model
    // transform passed here, since skinned uses joint matrices).
    setCurrentDrawDepthOffset(
      _raster,
      item.material.depthLayer,
      item.material.tieBreakRank,
    );
    _drawItem = item;
    _drawGeometry = geometry;
    _drawDepthPath = depthVertex != null;
    _drawVertex = activeVertex;
    _drawMaterialVertex = materialVertex;

    // The instance-rate model transform sits in the slot after the bound
    // vertex streams. The depth-only path binds just the position stream
    // (slot 0), so its instance is slot 1; the normal-writing path binds the
    // full stream set, so the instance follows them (slot
    // [vertexStreamCount]), matching the color encoder.
    final instanceSlot = depthVertex != null ? 1 : geometry.vertexStreamCount;

    if (batches != null) {
      _bindDraw(_identityTransform);
      final PackedInstances packed = depthVertex == null
          ? packInstanceDataBatches(
              batches,
              attributeFloats: attributeFloats,
              scratch: transientInstancePackingScratch,
            )
          : packInstanceTransformBatches(
              batches,
              scratch: transientInstancePackingScratch,
            );
      _drawPacked(geometry, packed, depthVertex == null, instanceSlot);
      return;
    }

    final instances = item.instanceTransforms;
    if (instances != null) {
      final visible = limitInstanceIndices(
        item.visibleInstanceIndices,
        instances.length,
        instanceLimit,
      );
      if (depthVertex == null && !geometry.drawsInstancesTogether) {
        // Skinned and custom geometry have no instance-attribute path; loop.
        final count = visible?.length ?? instances.length;
        for (var slot = 0; slot < count; slot++) {
          final instanceIndex = visible?[slot] ?? slot;
          final instanceTransform = instances[instanceIndex];
          _bindDraw(item.worldTransform * instanceTransform);
          final flip =
              item.windingFlipped != (instanceTransform.determinant() < 0);
          _renderPass.setWindingOrder(
            flip
                ? gpu.WindingOrder.clockwise
                : gpu.WindingOrder.counterClockwise,
          );
          drawOrRejectPipeline(_renderPass, geometry, _boundPipeline);
        }
        return;
      }
      _bindDraw(item.worldTransform);
      final packedWorldData = item.instanceWorldData;
      final packedWinding = item.instanceWorldWindingFlipped;
      if (depthVertex == null &&
          item.visibleInstanceIndices == null &&
          packedWorldData != null &&
          packedWinding != null &&
          item.instanceAttributeFloats == attributeFloats) {
        final flipped = bindRetainedInstanceData(
          _renderPass,
          packedWorldData,
          packedWinding,
          slot: instanceSlot,
        );
        if (flipped != null) {
          _renderPass.setWindingOrder(
            flipped
                ? gpu.WindingOrder.clockwise
                : gpu.WindingOrder.counterClockwise,
          );
          drawOrRejectPipeline(
            _renderPass,
            geometry,
            _boundPipeline,
            instanceCount: visible?.length ?? instances.length,
          );
          return;
        }
      }
      final cached = packedWorldData == null || packedWinding == null
          ? null
          : transientInstancePackingScratch.singleCachedBatch(
              packedWorldData: packedWorldData,
              packedWindingFlipped: packedWinding,
              indices: visible,
              attributeFloats: item.instanceAttributeFloats,
            );
      final PackedInstances packed = depthVertex == null
          ? (cached == null
                ? packInstanceData(
                    item.worldTransform,
                    instances,
                    item.instanceColors!,
                    nodeWindingFlipped: item.windingFlipped,
                    instanceWindingFlipped: item.instanceWindingFlipped,
                    indices: visible,
                    attributeData: item.instanceAttributeData,
                    attributeFloats: attributeFloats,
                    scratch: transientInstancePackingScratch,
                  )
                : packInstanceDataBatches(
                    cached,
                    attributeFloats: attributeFloats,
                    scratch: transientInstancePackingScratch,
                  ))
          : (cached == null
                ? packInstanceTransforms(
                    item.worldTransform,
                    instances,
                    nodeWindingFlipped: item.windingFlipped,
                    instanceWindingFlipped: item.instanceWindingFlipped,
                    indices: visible,
                    scratch: transientInstancePackingScratch,
                  )
                : packInstanceTransformBatches(
                    cached,
                    scratch: transientInstancePackingScratch,
                  ));
      _drawPacked(geometry, packed, depthVertex == null, instanceSlot);
      transientInstancePackingScratch.releaseSingleBatch();
      return;
    }

    _bindDraw(item.worldTransform);
    // The position-only layout always carries the transform at slot 1. A
    // full-vertex draw skips it for geometry that supplies its own
    // per-instance buffer (see the color encoder), or it clobbers that slot.
    if (depthVertex != null ||
        (geometry.instancedVertexLayout != null &&
            geometry.bindsModelTransformInstance)) {
      if (depthVertex == null) {
        bindSingleInstanceData(
          _renderPass,
          item.worldTransform,
          slot: instanceSlot,
          attributeFloats: attributeFloats,
        );
      } else {
        bindSingleInstanceTransform(
          _renderPass,
          item.worldTransform,
          slot: instanceSlot,
        );
      }
    }
    _renderPass.setWindingOrder(
      item.windingFlipped
          ? gpu.WindingOrder.clockwise
          : gpu.WindingOrder.counterClockwise,
    );
    drawOrRejectPipeline(_renderPass, geometry, _boundPipeline);
  }

  static final Matrix4 _identityTransform = Matrix4.identity();

  // Per-draw state for [_bindDraw], set by the encode path. Fields rather
  // than a local closure, which would allocate on every draw.
  RenderItem? _drawItem;
  Geometry? _drawGeometry;
  bool _drawDepthPath = false;
  gpu.Shader? _drawVertex;
  gpu.Shader? _drawMaterialVertex;

  // Binds the vertex/index buffers and the per-frame uniforms for one draw.
  void _bindDraw(Matrix4 worldTransform) {
    final item = _drawItem!;
    final geometry = _drawGeometry!;
    final activeVertex = _drawVertex!;
    final materialVertex = _drawMaterialVertex;
    final depthBias = item.material.depthBias;
    if (_drawDepthPath ||
        (geometry is UnskinnedGeometry && geometry.morphTargets == null)) {
      if (_drawDepthPath) {
        geometry.bindPositionStream(_renderPass);
      } else {
        geometry.bindGeometryBuffers(_renderPass);
      }
      final depthKey = depthOffsetKey(
        _raster,
        item.material.depthLayer,
        item.material.tieBreakRank,
      );
      final gpu.BufferView frameInfoView;
      if (_lastFrameInfoView != null &&
          _lastFrameInfoDepthBias == depthBias &&
          _lastFrameInfoDepthKey == depthKey) {
        frameInfoView = _lastFrameInfoView!;
      } else {
        frameInfoView = _lastFrameInfoView = emplaceUnskinnedFrameInfo(
          _transientsBuffer,
          _cameraTransform,
          _cameraPosition,
          depthBias: depthBias,
        );
        _lastFrameInfoDepthBias = depthBias;
        _lastFrameInfoDepthKey = depthKey;
      }
      if (!identical(_boundFrameInfoShader, activeVertex) ||
          !identical(_boundFrameInfoView, frameInfoView)) {
        _renderPass.bindUniform(
          activeVertex.cachedUniformSlot('FrameInfo'),
          frameInfoView,
        );
        _boundFrameInfoShader = activeVertex;
        _boundFrameInfoView = frameInfoView;
      }
    } else {
      geometry.bind(
        _renderPass,
        _transientsBuffer,
        worldTransform,
        _cameraTransform,
        _cameraPosition,
        shaderOverride: materialVertex,
        depthBias: depthBias,
      );
      _boundFrameInfoShader = null;
      _boundFrameInfoView = null;
    }
    // Feed the material's parameters to its vertex variant so the same
    // displacement runs here as in the color pass.
    if (materialVertex != null) {
      item.material.bindVertexStage(
        _renderPass,
        materialVertex,
        _transientsBuffer,
      );
    }
  }

  // The pipeline-cache miss path. Its debug closure lives here so the
  // per-draw path does not allocate a capture context.
  gpu.RenderPipeline? _resolvePipeline(
    gpu.Shader vertexShader,
    gpu.Shader fragmentShader,
    VertexLayoutDescriptor? vertexLayout,
    Geometry geometry,
  ) => tryResolvePipeline(
    vertexShader,
    fragmentShader,
    vertexLayout: vertexLayout,
    debugContext: () => 'depth prepass ${geometry.runtimeType}',
  );

  void _drawPacked(
    Geometry geometry,
    PackedInstances packed,
    bool withColor,
    int instanceSlot,
  ) {
    if (packed.ccwCount > 0) {
      if (withColor) {
        bindInstanceData(_renderPass, packed.ccw, slot: instanceSlot);
      } else {
        bindInstanceTransforms(_renderPass, packed.ccw, slot: instanceSlot);
      }
      _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
      drawOrRejectPipeline(
        _renderPass,
        geometry,
        _boundPipeline,
        instanceCount: packed.ccwCount,
      );
    }
    if (packed.cwCount > 0) {
      if (withColor) {
        bindInstanceData(_renderPass, packed.cw, slot: instanceSlot);
      } else {
        bindInstanceTransforms(_renderPass, packed.cw, slot: instanceSlot);
      }
      _renderPass.setWindingOrder(gpu.WindingOrder.clockwise);
      drawOrRejectPipeline(
        _renderPass,
        geometry,
        _boundPipeline,
        instanceCount: packed.cwCount,
      );
    }
  }
}
