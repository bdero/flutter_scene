import 'dart:typed_data';
import 'dart:math' as math;

import 'package:flutter_scene/src/render/viewport_camera.dart';
import 'package:flutter_scene/src/render/depth_raster.dart';
import 'package:flutter_scene/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:flutter_scene/src/mesh_draw.dart';
import 'package:flutter_scene/src/render/instance_packing.dart';
import 'package:flutter_scene/src/render/lod.dart';
import 'package:flutter_scene/src/render/projection_params.dart';
import 'package:flutter_scene/src/render/mesh_draw_selection.dart';

import 'dart:ui' as ui;

import 'package:flutter_scene/src/geometry/vertex_layout.dart'
    show VertexLayoutDescriptor;
import 'package:flutter_scene/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:flutter_scene/src/camera.dart';
import 'package:flutter_scene/src/geometry/geometry.dart'
    show Geometry, bindUnskinnedFrameInfo;
import 'package:flutter_scene/src/material/material.dart'
    show Material, samplerOrPlaceholder;
import 'package:flutter_scene/src/render/draw_recorder.dart';
import 'package:flutter_scene/src/render/render_graph.dart';
import 'package:flutter_scene/src/render/render_layers.dart';
import 'package:flutter_scene/src/render/render_scene.dart';
import 'package:flutter_scene/src/scene_encoder.dart'
    show cachedRenderPipeline, drawOrRejectPipeline, tryResolvePipeline;
import 'package:flutter_scene/src/shaders.dart';
import 'package:flutter_scene/src/render/frame_transients.dart';
import 'package:flutter_scene/src/render/pass_camera.dart';
import 'package:flutter_scene/src/render/region_copy.dart' show drawTextureCopy;
import 'package:flutter_scene/src/render/instance_batching.dart';
import 'package:flutter_scene/src/material/vertex_attributes.dart';
import 'package:flutter_scene/src/render/uniform_slots.dart';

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

/// Render-graph blackboard key under which [DepthPrepass] publishes whether
/// every surface it drew wrote the depth the color pass will draw it at, so
/// the scene pass may depth-test against it (see `Scene.depthPriming`).
const String kPrepassDepthMatchesColorBlackboardKey =
    'prepass_depth_matches_color';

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
    required ui.Size dimensions,
    required Vector3 cameraForward,
    required double farDepth,
    int layerMask = kRenderLayerAll,
    bool writeNormals = false,
    bool keepDepthStencil = false,
    bool depthStencilShaderRead = false,
    Vector3? cameraRight,
    Vector3? cameraUp,
    List<Plane> cullingPlanes = const [],
    Frustum? cullingFrustum,
    Matrix4? cameraTransform,
    bool primaryView = false,
  }) : _primaryView = primaryView,
       _cullingFrustum = cullingFrustum,
       _camera = camera,
       _renderScene = renderScene,
       _dimensions = dimensions,
       _cameraForward = cameraForward,
       _farDepth = farDepth,
       _layerMask = layerMask,
       _cullingPlanes = cullingPlanes,
       _writeNormals = writeNormals,
       _keepDepthStencil = keepDepthStencil,
       _depthStencilShaderRead = depthStencilShaderRead,
       _cameraRight = cameraRight ?? Vector3.zero(),
       _cameraUp = cameraUp ?? Vector3.zero(),
       _cameraTransform = cameraTransform;

  final Matrix4? _cameraTransform;
  final bool _primaryView;
  final Frustum? _cullingFrustum;

  final Camera _camera;
  final RenderScene _renderScene;
  final ui.Size _dimensions;
  final Vector3 _cameraForward;
  final double _farDepth;
  final int _layerMask;
  final List<Plane> _cullingPlanes;

  // When set, the prepass also writes the interpolated view-space normal
  // into the linear-depth target's green/blue/alpha channels (the depth uses
  // only red), for screen-space reflections. This forces the full vertex
  // shader (the depth-only position path carries no normal), so it is left
  // off when only ambient occlusion needs the prepass.
  final bool _writeNormals;

  // When set, the depth-stencil attachment is stored (instead of the default
  // discard) and published, so later passes (the scene pass when priming
  // depth, the velocity pass, [TranslucentDepthPatchPass]) can test against
  // it. Off unless one will actually run; the extra store costs bandwidth on
  // tiled GPUs.
  final bool _keepDepthStencil;

  // The kept depth-stencil is also sampled, as the scene pass's depth is when
  // it captures scene color and that depth is the primed one.
  final bool _depthStencilShaderRead;
  final Vector3 _cameraRight;
  final Vector3 _cameraUp;

  @override
  String get name => 'DepthPrepass';

  @override
  void execute(RenderGraphContext context) {
    final width = _dimensions.width.toInt();
    final height = _dimensions.height.toInt();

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
        attachmentKey: _keepDepthStencil ? 'depth_stored' : 'depth_transient',
      ),
    );
    // A kept depth-stencil cannot live in transient tile memory (storing a
    // deviceTransient attachment is invalid); allocate it device-private so
    // the patch pass can reload it later in the frame.
    final depth = context.texturePool.acquire(
      _keepDepthStencil
          ? TransientTextureDescriptor(
              width: width,
              height: height,
              format: depthRasterOf(_camera).depthStencilFormat,
              enableShaderReadUsage: _depthStencilShaderRead,
              debugName: 'depth_prepass_depth',
            )
          : TransientTextureDescriptor.depth(
              width: width,
              height: height,
              format: depthRasterOf(_camera).depthStencilFormat,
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
        depthClearValue: depthRasterOf(_camera).clearDepth,
        depthStoreAction: _keepDepthStencil
            ? gpu.StoreAction.store
            : gpu.StoreAction.dontCare,
      ),
    );

    final commandBuffer = gpu.gpuContext.createCommandBuffer();
    final renderPass = commandBuffer.createRenderPass(target);
    final encoder = _DepthPrepassEncoder(
      renderPass,
      context.transientsBuffer,
      _cameraTransform ?? rasterViewTransformOf(_camera, _dimensions),
      _cullingFrustum ?? cullingFrustumOf(_camera, _dimensions),
      depthRasterOf(_camera),
      _camera.position,
      _cameraForward,
      _layerMask,
      _cullingPlanes,
      writeNormals: _writeNormals,
      cameraRight: _cameraRight,
      cameraUp: _cameraUp,
      primaryView: _primaryView,
      lodProjection: lodProjectionOf(
        ProjectionParams.of(_camera.projection, _dimensions),
      ),
    );
    _renderScene.cull(
      encoder.frustum,
      encoder.submit,
      additionalPlanes: _cullingPlanes,
    );
    encoder.flush();
    rendererSubmissions.submit(commandBuffer);

    context.blackboard.set(kLinearDepthBlackboardKey, linearDepth);
    if (_keepDepthStencil) {
      context.blackboard.set(kPrepassDepthStencilBlackboardKey, depth);
      context.blackboard.set(
        kPrepassDepthMatchesColorBlackboardKey,
        encoder.depthMatchesColor,
      );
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
      !item.material.isOpaque() && item.material.translucentEffectsDepth;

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
    final dimensions = ui.Size(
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
    final commandBuffer = gpu.gpuContext.createCommandBuffer();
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
      lodProjection: lodProjectionOf(
        ProjectionParams.of(_camera.projection, dimensions),
      ),
    );
    for (final item in records) {
      encoder.submit(item);
    }
    encoder.flush();
    rendererSubmissions.submit(commandBuffer);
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
    ProjectionParams? lodProjection,
  }) : _writeNormals = writeNormals,
       _translucentPatch = translucentPatch,
       _primaryView = primaryView,
       _lodProjection = lodProjection {
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setColorBlendEnable(false);
    _renderPass.setDepthCompareOperation(_raster.nearerOrEqual);
    // Winding and culling are matched to each material per draw in [submit]
    // (winding follows the node/instance parity, culling follows the material's
    // own mode), so the same faces the color pass draws contribute depth.
    _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
    // The camera axes are constant across the pass. Pack them once and
    // rebind per draw (clearBindings drops the binding between draws). The
    // normal-writing path also needs the right/up axes to rotate the world
    // normal into view space; the depth-only path uses just forward.
    if (writeNormals) {
      _depthInfo = Float32List(20)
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

  // The level-of-detail metric, so an LOD node draws the level the color
  // pass draws.
  final ProjectionParams? _lodProjection;

  /// False once a draw wrote depth through a vertex shader other than the one
  /// its color draw runs (a raw `ShaderMaterial` with no depth variant), so
  /// the color pass must not trust this depth to reject its fragments.
  bool depthMatchesColor = true;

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
  final List<_DepthRecord> _records = [];
  // Shared by every encoder (each flushes before the next records), so
  // recording allocates nothing once warm.
  static final List<_DepthRecord> _recordPool = [];
  // See SceneEncoder._batchPool: refilled per group, read-only downstream.
  final InstanceDataBatchPool _batchPool = InstanceDataBatchPool();

  /// Records [item]'s depth, unless it is hidden, rejected by its layer
  /// mask, or outside this encoder's set (prepass-participating items
  /// normally, which is the opaque scene plus opt-ins like the shadow
  /// catcher; translucent depth-writing items in the patch mode).
  void submit(RenderItem item) {
    if (!item.drawsColor) return;
    if ((item.layers & _layerMask) == 0) return;
    if (!_participates(item.material) && item.lod == null) return;
    if (!item.cullVisibleInstances(frustum, _cullingPlanes)) return;
    var geometry = item.geometry;
    var material = item.material;
    final lod = item.lod;
    if (lod != null) {
      final selections = resolveLodForView(
        lod,
        item.worldBounds,
        _lodProjection,
        _cameraPosition,
      );
      // A fading level dithers in the color pass's coverage pre-draw, which
      // this pass does not reproduce, so it leaves fading levels to it.
      if (selections.length != 1 || selections.first.fade != 1.0) return;
      final level = lod.levels[selections.first.level];
      geometry = level.geometry;
      material = level.material;
      if (!_participates(material)) return;
    }
    final _DepthRecord record;
    if (_records.length < _recordPool.length) {
      record = _recordPool[_records.length];
    } else {
      record = _DepthRecord();
      _recordPool.add(record);
    }
    record
      ..item = item
      ..geometry = geometry
      ..material = material
      ..geometryIdentity = identical(geometry, item.geometry)
          ? item.geometryIdentity
          : identityHashCode(geometry)
      ..materialIdentity = identical(material, item.material)
          ? item.materialIdentity
          : identityHashCode(material);
    _records.add(record);
  }

  bool _participates(Material material) => _translucentPatch
      ? !material.isOpaque() && material.translucentEffectsDepth
      : material.depthPrepassParticipates;

  void flush() {
    _records.sort((a, b) {
      final byMaterial = a.materialIdentity.compareTo(b.materialIdentity);
      if (byMaterial != 0) return byMaterial;
      return a.geometryIdentity.compareTo(b.geometryIdentity);
    });
    var index = 0;
    while (index < _records.length) {
      final first = _records[index];
      final end = _batchEnd(index);
      if (end > index + 1) {
        _batchPool.reset();
        for (var batchIndex = index; batchIndex < end; batchIndex++) {
          final item = _records[batchIndex].item;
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
    // Drop the references, so the pool keeps no removed item alive.
    for (final record in _records) {
      record.clear();
    }
    _records.clear();
  }

  // [depthBatchEnd] over the resolved geometry and material.
  int _batchEnd(int start) {
    final first = _records[start];
    final firstItem = first.item;
    if (first.geometry.instancedVertexLayout == null ||
        firstItem.jointsTexture != null ||
        firstItem.morphWeights != null ||
        hasMeshDrawSelector(firstItem)) {
      return start + 1;
    }
    var end = start + 1;
    while (end < _records.length) {
      final next = _records[end];
      final nextItem = next.item;
      if (!identical(first.geometry, next.geometry) ||
          !identical(first.material, next.material) ||
          nextItem.jointsTexture != null ||
          nextItem.morphWeights != null ||
          hasMeshDrawSelector(nextItem)) {
        break;
      }
      end++;
    }
    return end;
  }

  void _encode(_DepthRecord record, {List<InstanceDataBatch>? batches}) {
    if (batches != null) {
      _encodeBody(record, batches: batches);
      return;
    }
    final item = record.item;
    final geometry = record.geometry;
    final selection = beginMeshDraw(
      item,
      geometry,
      MeshDrawPass.depth,
      _cameraPosition,
      _primaryView,
    );
    try {
      if (selection.instanceCount == 0) return;
      _encodeBody(record, instanceLimit: selection.instanceCount);
    } finally {
      endMeshDraw(geometry);
    }
  }

  void _encodeBody(
    _DepthRecord record, {
    List<InstanceDataBatch>? batches,
    int? instanceLimit,
  }) {
    final item = record.item;
    final material = record.material;
    // Cull the same faces as the color pass; a double-sided (culling: none)
    // material must stay double-sided here, or its camera-facing back faces are
    // absent from the prepass and SSAO/SSR read the farther surface behind them.
    _renderPass.setCullMode(material.renderCullMode);
    final geometry = record.geometry;
    // Skinned items draw through the full bind path below; apply this item's
    // skeleton to the (possibly shared) geometry first.
    item.applyJointsTexture(geometry);
    item.applyMorphWeights(geometry);
    // A cutout `.fmat` supplies its own depth fragment, cut by its surface
    // alpha. That and an alpha-masked material both read the full-vertex
    // varyings, so they skip the position-only path.
    // An explicitly configured mask wins over the automatic surface variant.
    final surfaceShader = material.depthAlphaMasked
        ? null
        : material.depthSurfaceShader(
            _writeNormals
                ? DepthSurfaceKind.linearDepthNormal
                : DepthSurfaceKind.linearDepth,
          );
    // The engine's depth fragment cannot cut what the material's own discards,
    // so the scene pass would lose what shows through those holes.
    if (surfaceShader == null && material.colorCutsCoverage) {
      depthMatchesColor = false;
    }
    final masked = surfaceShader != null || material.depthAlphaMasked;
    final fragmentShader = surfaceShader ?? _fragmentShaderFor(masked);
    // Unskinned geometry draws depth through a position-only shader and layout
    // (fetching only position); skinned geometry has no such variant, so it
    // falls back to its full vertex shader and bind. The normal-writing path
    // always uses the full vertex shader, since the position-only path
    // carries no normal.
    final depthVertex =
        (_writeNormals || masked || material.needsFullVertexForDepth(geometry))
        ? null
        : geometry.depthOnlyVertex;
    // A `vertex { }` material displaces geometry in the color pass, so the
    // prepass must apply the same displacement or its depth mismatches. Prefer
    // the material's vertex variant for this pass (its position-only `depth`
    // variant when the geometry has one, else the mesh-type variant), binding
    // its FrameInfo and MaterialParams against it below. This pass binds the
    // real camera transform and position, so a camera-relative displacement is
    // correct here.
    final materialVertex = material.vertexShaderForGeometry(
      geometry,
      depth: depthVertex != null,
    );
    final activeVertex =
        materialVertex ?? depthVertex?.shader ?? geometry.vertexShader;
    // A material whose own vertex shader moves the geometry but has no
    // position-only variant draws depth through the engine's, undisplaced.
    if (materialVertex == null &&
        depthVertex != null &&
        material.vertexShaderForGeometry(geometry) != null) {
      // TODO(depth-priming): draw such a material through its color vertex
      // shader once a mismatched varyings interface fails safely on every
      // supported engine, so its depth matches and priming keeps working.
      depthMatchesColor = false;
    }
    // Without a position-only path this pass runs the material's color vertex
    // variant, which declares its per-instance attribute inputs, so the
    // instance record has to be as wide here as in the color pass.
    final instanceSchema = depthVertex == null
        ? material.instanceAttributes
        : null;
    final attributeFloats = instanceSchema?.floatCount ?? 0;
    // The full-vertex path supplies the custom attributes its vertex shader
    // reads; the position-only path fetches none.
    final attributes = depthVertex == null
        ? material.vertexAttributesFor(materialVertex)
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
    }
    _renderPass.setPrimitiveType(geometry.primitiveType);
    activeDrawRecorder?.setContext(
      DrawContext(
        phase: DrawPhase.depth,
        item: item,
        geometry: geometry,
        material: material,
        vertexShader: activeVertex,
        fragmentShader: fragmentShader,
        pipeline: pipeline,
        batchedItems: batches?.length ?? 1,
      ),
    );
    if (_writeNormals) {
      // Carry this material's roughness so the reflection trace can fade out
      // on rough surfaces. camera_forward.w holds the roughness factor; the
      // map (a white placeholder when the material has none) supplies the
      // per-pixel roughness in its green channel.
      _depthInfo[3] = material.reflectionRoughnessFactor;
      final roughnessTransform = material.reflectionRoughnessTextureTransform;
      _depthInfo
        ..[12] = roughnessTransform.offset.x
        ..[13] = roughnessTransform.offset.y
        ..[14] = roughnessTransform.scale.x
        ..[15] = roughnessTransform.scale.y
        ..[16] = math.cos(roughnessTransform.rotation)
        ..[17] = math.sin(roughnessTransform.rotation)
        ..[18] = material.reflectionRoughnessTextureTexCoord
            .clamp(0, 1)
            .toDouble();
      // A surface fragment takes its roughness from Surface() instead.
      if (surfaceShader == null) {
        final roughness = material.reflectionRoughnessTexture;
        _renderPass.bindTexture(
          fragmentShader.cachedUniformSlot('metallic_roughness_texture'),
          Material.whitePlaceholder(roughness),
          sampler: samplerOrPlaceholder(
            roughness,
            material.reflectionRoughnessTextureSampler ?? _roughnessSampler,
          ),
        );
      }
    }
    _renderPass.bindUniform(
      fragmentShader.cachedUniformSlot(_infoBlockName),
      _transientsBuffer.emplace(scratchBytesOf(_depthInfo)),
    );
    if (surfaceShader != null) {
      material.bindDepthSurface(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
        cameraPosition: _cameraPosition,
        cameraForward: _cameraForward,
        orthographic: _orthographic,
      );
    } else if (masked) {
      material.bindDepthAlphaMask(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
      );
    }

    // Binds the vertex/index buffers and the per-frame uniform for one draw.
    // The position-only path resolves FrameInfo against the depth shader; the
    // skinned fallback uses the geometry's own bind (which ignores the model
    // transform passed here, since skinned uses joint matrices).
    setCurrentDrawDepthOffset(
      _raster,
      material.depthLayer,
      material.tieBreakRank,
    );
    _drawMaterial = material;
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
      if (geometry.instancedVertexLayout == null) {
        // Skinned geometry has no instance-attribute path; loop.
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
    // Skip the model-transform instance buffer for geometry that supplies its
    // own per-instance buffer (see the color encoder), or it clobbers the
    // stream slot.
    if (geometry.instancedVertexLayout != null &&
        geometry.bindsModelTransformInstance) {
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
  Material? _drawMaterial;
  Geometry? _drawGeometry;
  bool _drawDepthPath = false;
  gpu.Shader? _drawVertex;
  gpu.Shader? _drawMaterialVertex;

  // Binds the vertex/index buffers and the per-frame uniforms for one draw.
  void _bindDraw(Matrix4 worldTransform) {
    final material = _drawMaterial!;
    final geometry = _drawGeometry!;
    final activeVertex = _drawVertex!;
    final materialVertex = _drawMaterialVertex;
    if (_drawDepthPath) {
      geometry.bindPositionStream(_renderPass);
      bindUnskinnedFrameInfo(
        _renderPass,
        _transientsBuffer,
        activeVertex,
        _cameraTransform,
        _cameraPosition,
        depthBias: material.depthBias,
      );
    } else {
      geometry.bind(
        _renderPass,
        _transientsBuffer,
        worldTransform,
        _cameraTransform,
        _cameraPosition,
        shaderOverride: materialVertex,
        depthBias: material.depthBias,
      );
    }
    // Feed the material's parameters to its vertex variant so the same
    // displacement runs here as in the color pass.
    if (materialVertex != null) {
      material.bindVertexStage(_renderPass, materialVertex, _transientsBuffer);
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

// One draw the prepass encodes: the item with the geometry and material its
// level of detail resolved to.
final class _DepthRecord {
  RenderItem? _item;
  Geometry? _geometry;
  Material? _material;
  int geometryIdentity = 0;
  int materialIdentity = 0;

  RenderItem get item => _item!;
  set item(RenderItem value) => _item = value;
  Geometry get geometry => _geometry!;
  set geometry(Geometry value) => _geometry = value;
  Material get material => _material!;
  set material(Material value) => _material = value;

  void clear() {
    _item = null;
    _geometry = null;
    _material = null;
  }
}
