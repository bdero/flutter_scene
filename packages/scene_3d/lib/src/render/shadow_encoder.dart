import 'dart:typed_data';

import 'package:scene_3d/src/clipping.dart' show clipInUse;
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_3d/src/render/depth_raster.dart';
import 'package:scene_3d/src/render/uniform_slots.dart';
import 'package:scene_3d/src/geometry/geometry.dart'
    show Geometry, UnskinnedGeometry, emplaceUnskinnedFrameInfo;
import 'package:scene_3d/src/geometry/vertex_layout.dart'
    show VertexLayoutDescriptor;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/light.dart' show ShadowCasterFaces;
import 'package:scene_3d/src/render/draw_recorder.dart';
import 'package:scene_3d/src/render/instance_batching.dart';
import 'package:scene_3d/src/fmat/fmat_ast.dart' show DepthSurfaceKind;
import 'package:scene_3d/src/mesh_draw.dart';
import 'package:scene_3d/src/render/instance_packing.dart';
import 'package:scene_3d/src/render/mesh_draw_selection.dart';
import 'package:scene_3d/src/render/lod.dart';
import 'package:scene_3d/src/render/pass_camera.dart';
import 'package:scene_3d/src/render/projection_params.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show cachedRenderPipeline, drawOrRejectPipeline, tryResolvePipeline;
import 'package:scene_3d/src/shaders.dart';
import 'package:scene_3d/src/render/frame_transients.dart';
import 'package:scene_3d/src/material/material.dart' show Material;
import 'package:scene_3d/src/material/vertex_attributes.dart';

/// Which shadow casters a [ShadowEncoder] draws, keyed off
/// `RenderItem.shadowStatic`. The shadow cache renders static casters into
/// reusable tiles and dynamic casters on top every frame.
enum ShadowCasterFilter { all, staticOnly, dynamicOnly }

/// Whether [item] belongs in a shadow map drawn under [filter] for a light
/// whose casters are limited to [casterChannelMask].
///
/// The view-independent half of [ShadowEncoder.submit] (frustum culling and
/// material opacity are the rest), pulled out so the filter and channel rules
/// are testable without a render pass. Ordered so the common rejection is a
/// plain flag read.
bool shadowCasterAccepted(
  RenderItem item,
  ShadowCasterFilter filter,
  int casterChannelMask,
) {
  if (filter == ShadowCasterFilter.staticOnly && !item.shadowStatic) {
    return false;
  }
  if (filter == ShadowCasterFilter.dynamicOnly && item.shadowStatic) {
    return false;
  }
  if (!item.castsShadows) return false;
  if ((item.lightChannelMask & casterChannelMask) == 0) return false;
  if (!item.visible) return false;
  return item.material.supportsShadowCasting;
}

/// Whether [material] emits depth into a standard shadow map (excluding
/// shadow-disabled, non-shadow-casting translucent, and display-referred UI
/// materials). Shared by [ShadowEncoder] and [SpotShadowCache].
bool materialCastsDepthShadow(Material material) {
  if (!material.supportsShadowCasting) return false;
  if (!material.drawsOpaque && !material.castsShadowWhenTranslucent) {
    return false;
  }
  return !material.displayReferred;
}

/// Whether [item]'s shadow records every face, whatever faces the light asks
/// for.
bool castsFromBothFaces(RenderItem item) =>
    item.shadowDoubleSided ||
    item.shadowGeometry.castsShadowFromBothFaces ||
    item.shadowMaterial.renderCullMode == gpu.CullMode.none;

/// The [RenderItem.shadowMergeKey] of [item] in an opaque shadow map.
///
/// A material only shows in its shadow through a cutout, a vertex stage, or
/// per-instance attributes. Without those, casters of one geometry share a
/// draw whatever their materials. [tinted] is a colored transmission map, which
/// records the material's color.
int shadowMergeKeyFor(RenderItem item, {bool tinted = false}) {
  final material = item.shadowMaterial;
  final geometry = item.shadowGeometry;
  final bothFaces = castsFromBothFaces(item);
  final needsMaterial =
      tinted ||
      // Clip planes cut by material, since one may opt out or bring its own.
      FrameClip.current.clips(material) ||
      material.depthAlphaMasked ||
      material.depthSurfaceShader(DepthSurfaceKind.shadow) != null ||
      material.instanceAttributes != null ||
      material.vertexShaderForGeometry(geometry) != null ||
      material.vertexShaderForGeometry(geometry, depth: true) != null;
  if (!needsMaterial) return bothFaces ? -2 : -1;
  final identity = item.shadowLevel == null
      ? item.materialIdentity
      : identityHashCode(material);
  return identity * 2 + (bothFaces ? 1 : 0);
}

/// The level of detail [item]'s shadow is drawn from in a view from
/// [cameraPosition] through [projection], or null for its highest detail.
///
/// A `shadowStatic` caster keeps the highest detail: its shadow is cached past
/// the view that would pick the level. So does a level whose material casts no
/// shadow, or the shadow would come and go with the distance.
LodLevel? shadowLevelFor(
  RenderItem item,
  Vector3 cameraPosition,
  ProjectionParams? projection,
) {
  final lod = item.lod;
  final bounds = item.worldBounds;
  if (lod == null ||
      !lod.shadowFollowsLod ||
      item.shadowStatic ||
      bounds == null ||
      projection == null ||
      projection.scaleY <= 0.0) {
    return null;
  }
  final size = lodScreenSizeInView(bounds, cameraPosition, projection);
  final level = lod.levels[lod.shadowLevel(size)];
  return materialCastsDepthShadow(level.material) ? level : null;
}

/// Records each opaque shadow caster's depth into a shadow-map render
/// pass, from a directional light's point of view.
///
/// Reuses the engine's standard vertex shaders (so unskinned and skinned
/// geometry both cast shadows) paired with the `DepthOnlyFragment`
/// shader, supplying the light-space view-projection matrix in place of
/// the camera transform. Translucent materials don't cast shadows.
class ShadowEncoder {
  final ClipBinding _clipBinding = ClipBinding();

  ShadowEncoder(
    this._renderPass,
    this._transientsBuffer,
    this._lightSpaceMatrix,
    this._cameraPosition,
    ShadowCasterFaces casterFaces, {
    ShadowCasterFilter filter = ShadowCasterFilter.all,
    int casterChannelMask = 0xFF,
    this.receiverPlanes = const [],
    bool coloredTransmissionOnly = false,
    ProjectionParams? lodProjection,
  }) : _filter = filter,
       _lodProjection = lodProjection,
       _casterChannelMask = casterChannelMask,
       _coloredTransmissionOnly = coloredTransmissionOnly {
    frustum = Frustum.matrix(_lightSpaceMatrix);
    _renderPass.setDepthWriteEnable(true);
    _renderPass.setColorBlendEnable(false);
    _renderPass.setDepthCompareOperation(gpu.CompareFunction.lessEqual);
    // TODO(shadow-slope-bias): set a slope-scaled caster bias with
    // RenderPass.setDepthBias once Flutter GPU has it, so grazing casters stop
    // relying on the receiver's shadowNormalBias alone.
    // Cull the complement of the faces that should cast: rendering front faces
    // (the default) means culling back faces, and vice versa. With base CCW
    // winding (flipped per-item for mirrored casters below), back-face culling
    // keeps the light-facing faces. [ShadowCasterFaces.back] (second-depth)
    // suits solid geometry, recording the far face to avoid self-shadow acne.
    _casterCullMode = switch (casterFaces) {
      ShadowCasterFaces.front => gpu.CullMode.backFace,
      ShadowCasterFaces.back => gpu.CullMode.frontFace,
      ShadowCasterFaces.both => gpu.CullMode.none,
    };
    _renderPass.setCullMode(_casterCullMode);
    _currentCullMode = _casterCullMode;
    _renderPass.setWindingOrder(gpu.WindingOrder.counterClockwise);
  }

  final gpu.RenderPass _renderPass;
  final TransientWriter _transientsBuffer;
  final Matrix4 _lightSpaceMatrix;
  final ShadowCasterFilter _filter;
  final bool _coloredTransmissionOnly;

  // The light's shadow-caster channels. An item casts only when its node's
  // light channels intersect these, independently of whether the light
  // shades it.
  final int _casterChannelMask;

  // The scene camera position, bound as FrameInfo.camera_position so a
  // `vertex { }` material's camera-relative displacement (e.g. a world curve)
  // bends shadow casters the same way as the color pass. The depth fragment
  // shader ignores it, so it is harmless for materials without a vertex stage.
  final Vector3 _cameraPosition;

  // The scene camera's projection, which picks each caster's level of detail
  // (see [shadowLevelFor]). Null draws the highest detail, for tiles that
  // outlive the view.
  final ProjectionParams? _lodProjection;

  // The light's view, handed to a surface depth fragment so a cut that
  // depends on the view (a parallax silhouette) cuts as the light sees it.
  late final PassCamera _lightView = PassCamera.fromViewProjection(
    _lightSpaceMatrix,
  );

  static final gpu.Shader _depthShader =
      baseShaderLibrary['DepthOnlyFragment']!;
  static final gpu.Shader _maskedDepthShader =
      baseShaderLibrary['DepthOnlyMaskedFragment']!;
  static final gpu.Shader _transmissionShader =
      baseShaderLibrary['ShadowTransmissionFragment']!;
  static final Float32List _transmissionScratch = Float32List(4);

  /// The cull mode the light's caster-face setting maps to, applied to
  /// non-masked casters.
  late final gpu.CullMode _casterCullMode;

  /// The cull mode currently set on the pass; alpha-masked casters switch to
  /// their material's own culling and back (see [submit]).
  late gpu.CullMode _currentCullMode;

  /// Frustum of the light-space view-projection, used for per-item
  /// culling.
  late final Frustum frustum;

  /// Extra planes rejecting casters that cannot shadow a visible receiver
  /// (see `shadowReceiverCullingPlanes`), tested alongside [frustum].
  final List<Plane> receiverPlanes;

  final Aabb3 _cullScratchAabb = Aabb3();

  /// The pipeline currently bound on the render pass, or null before the
  /// first draw. `clearBindings` leaves the pipeline in place, so
  /// consecutive casters that share one only bind it once.
  gpu.RenderPipeline? _boundPipeline;
  // Shadow FrameInfo is pass-constant (fixed light-space matrix, camera
  // position, and zero depth offset); emplace once and rebind only on shader
  // or pipeline switches.
  gpu.BufferView? _passFrameInfoView;
  gpu.Shader? _boundFrameInfoShader;
  final List<RenderItem> _records = [];
  // See SceneEncoder._batchPool: refilled per group, read-only downstream.
  final InstanceDataBatchPool _batchPool = InstanceDataBatchPool();

  /// Records [item]'s depth, unless it is hidden, translucent (no shadow),
  /// or culled by the light frustum.
  void submit(RenderItem item) => _submit(item, false);

  /// Records an item already accepted by [RenderScene.cull].
  void submitCulled(RenderItem item) => _submit(item, true);

  void _submit(RenderItem item, bool alreadyCulled) {
    // The flag and channel checks run first: the dynamic composite iterates
    // the whole item list (most of which is static), so the common case must
    // reject before any virtual call.
    if (!shadowCasterAccepted(item, _filter, _casterChannelMask)) return;
    if (_coloredTransmissionOnly) {
      if (item.material.drawsOpaque ||
          item.material.shadowTransmissionColor == null ||
          item.material.displayReferred) {
        return;
      }
    } else if (!materialCastsDepthShadow(item.material)) {
      return;
    }
    if (!alreadyCulled && item.frustumCulled) {
      final bounds = item.cullBounds;
      if (bounds != null) {
        _cullScratchAabb
          ..copyFrom(bounds)
          ..transform(item.worldTransform);
        if (!frustum.intersectsWithAabb3(_cullScratchAabb)) return;
        for (final plane in receiverPlanes) {
          if (_aabbOutsidePlane(_cullScratchAabb, plane)) return;
        }
      }
    }
    // Select instances for this light's volume, not the camera's. The
    // selection lives on the item, so this encoder's flush must consume it.
    if (!item.cullVisibleInstances(frustum, receiverPlanes)) return;
    item.shadowLevel = shadowLevelFor(item, _cameraPosition, _lodProjection);
    item.shadowMergeKey = shadowMergeKeyFor(
      item,
      tinted: _coloredTransmissionOnly,
    );
    _records.add(item);
  }

  // Matches the Bvh's plane test: outside when the corner farthest along the
  // normal is below the plane.
  static bool _aabbOutsidePlane(Aabb3 box, Plane plane) {
    final n = plane.normal;
    final x = n.x < 0 ? box.min.x : box.max.x;
    final y = n.y < 0 ? box.min.y : box.max.y;
    final z = n.z < 0 ? box.min.z : box.max.z;
    return n.x * x + n.y * y + n.z * z + plane.constant < 0;
  }

  /// Emits the accepted casters, merging compatible spatial cells back into
  /// one hardware-instanced draw after culling.
  void flush() {
    _records.sort((a, b) {
      if (a.shadowMergeKey != b.shadowMergeKey) {
        return a.shadowMergeKey - b.shadowMergeKey;
      }
      return a.shadowGeometryIdentity - b.shadowGeometryIdentity;
    });
    var index = 0;
    while (index < _records.length) {
      final first = _records[index];
      final end = depthBatchEnd(_records, index, shadow: true);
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
    final geometry = item.shadowGeometry;
    final selection = beginMeshDraw(
      item,
      geometry,
      MeshDrawPass.shadow,
      _cameraPosition,
      false,
    );
    try {
      if (selection.instanceCount == 0) return;
      _encodeBody(item, instanceLimit: selection.instanceCount);
    } finally {
      endMeshDraw(geometry);
    }
  }

  // Every material input read here or in [_bindDraw] must be in
  // [shadowMergeKeyFor], or casters merged across materials draw with the
  // first one's.
  void _encodeBody(
    RenderItem item, {
    List<InstanceDataBatch>? batches,
    int? instanceLimit,
  }) {
    final geometry = item.shadowGeometry;
    // Skinned casters bind their joints texture through the full-vertex
    // path below; apply this item's skeleton to the (possibly shared)
    // geometry first.
    item.applyJointsTexture(geometry);
    item.applyMorphWeights(geometry);
    // An alpha-masked caster draws through the masked depth shader (so only
    // its opaque texels cast) and needs the full-vertex varyings, so it skips
    // the position-only path. It also keeps the material's own culling, so the
    // faces that are visible are the faces that cast; the caster-face mode's
    // second-depth trick has no meaning for cutout sheets.
    // A cutout `.fmat` casts through its own depth fragment, cut by its
    // surface alpha; it culls like a masked caster.
    // An explicitly configured mask wins over the automatic surface variant.
    final surfaceShader =
        _coloredTransmissionOnly || item.shadowMaterial.depthAlphaMasked
        ? null
        : item.shadowMaterial.depthSurfaceShader(DepthSurfaceKind.shadow);
    // The user clip planes cut a caster in the masked fragment too.
    final clipped =
        clipInUse &&
        !_coloredTransmissionOnly &&
        clipCutsDraw(geometry, item.shadowMaterial);
    final cutout =
        surfaceShader != null || item.shadowMaterial.depthAlphaMasked;
    final masked = !_coloredTransmissionOnly && (cutout || clipped);
    // A clipped caster takes the masked shader's twin that tests the planes,
    // which a page may still be fetching.
    final clipTwin = clipped && surfaceShader == null
        ? clipTwinShader('DepthOnlyMaskedClipFragment')
        : null;
    if (clipped && surfaceShader == null && clipTwin == null) return;
    final fragmentShader = _coloredTransmissionOnly
        ? _transmissionShader
        : (surfaceShader ??
              clipTwin ??
              (masked ? _maskedDepthShader : _depthShader));
    // A double-sided caster records every face regardless of the light's
    // caster-face mode or the material's culling, which is what closes the
    // light leak through single-sided geometry. A double-sided material casts
    // from both faces too: it has no inside for the caster-face mode to pick
    // against, and culling one side of a card drops half of it from the map.
    final materialCull = item.shadowMaterial.renderCullMode;
    final cullMode = castsFromBothFaces(item)
        ? gpu.CullMode.none
        : (cutout && masked ? materialCull : _casterCullMode);
    if (cullMode != _currentCullMode) {
      _renderPass.setCullMode(cullMode);
      _currentCullMode = cullMode;
    }
    // Unskinned casters draw depth through a position-only shader and layout;
    // skinned geometry falls back to its full vertex shader and bind.
    // A `vertex { }` material displaces geometry in the color pass, so run its
    // vertex variant here too or the shadow detaches from the visible surface.
    final depthVertex =
        masked || item.shadowMaterial.needsFullVertexForDepth(geometry)
        ? null
        : geometry.depthOnlyVertex;
    final materialVertex = item.shadowMaterial.vertexShaderForGeometry(
      geometry,
      depth: depthVertex != null,
    );
    // A masked caster's fragment reads the standard varyings, which this vertex
    // stage does not write.
    if (masked && materialVertex == null && !geometry.emitsStandardVaryings) {
      return;
    }
    final activeVertex =
        materialVertex ?? depthVertex?.shader ?? geometry.vertexShader;
    // A masked caster runs the material's color vertex variant, which declares
    // its per-instance attribute inputs, so the instance record has to be as
    // wide here as in the color pass.
    final instanceSchema = depthVertex == null
        ? item.shadowMaterial.instanceAttributes
        : null;
    assert(
      item.shadowMergeKey >= 0 ||
          (!masked && materialVertex == null && instanceSchema == null),
      'A caster merged across materials reads its own material',
    );
    final attributeFloats = instanceSchema?.floatCount ?? 0;
    // The full-vertex path supplies the custom attributes its vertex shader
    // reads; the position-only path fetches none.
    final attributes = depthVertex == null
        ? item.shadowMaterial.vertexAttributesFor(materialVertex)
        : VertexAttributeSchema.none;
    geometry.useVertexAttributes(attributes);
    // A caster whose pipeline cannot build skips its own draw rather than
    // throwing out of the whole shadow pass.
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
      _boundFrameInfoShader = null;
    }
    _renderPass.setPrimitiveType(geometry.primitiveType);
    activeDrawRecorder?.setContext(
      DrawContext(
        phase: DrawPhase.shadow,
        item: item,
        geometry: geometry,
        material: item.shadowMaterial,
        vertexShader: activeVertex,
        fragmentShader: fragmentShader,
        pipeline: pipeline,
        batchedItems: batches?.length ?? 1,
      ),
    );

    // Shadow maps take no depth layers or tie-break offsets.
    clearCurrentDrawDepthOffset();

    _drawItem = item;
    _drawGeometry = geometry;
    _drawDepthPath = depthVertex != null;
    _drawVertex = activeVertex;
    _drawMaterialVertex = materialVertex;
    _drawSurfaceShader = surfaceShader;
    _drawMasked = masked;
    _drawClipped = clipped;
    _drawFragment = fragmentShader;

    // The instance-rate model transform sits in the slot after the bound
    // vertex streams: slot 1 on the position-only path, slot
    // [vertexStreamCount] when the full stream set is bound (masked casters),
    // matching the prepass and color encoders.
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
    // Mirrored casters reverse winding; flip the cull order so the same faces
    // that are visible also cast shadows.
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
  gpu.Shader? _drawSurfaceShader;
  bool _drawMasked = false;
  bool _drawClipped = false;
  gpu.Shader? _drawFragment;

  // Binds the vertex/index buffers and the per-frame uniform for one draw.
  // The light-space matrix takes the place of the camera transform (the depth
  // fragment shader ignores camera_position, but a material's Vertex() hook
  // reads it, so the real camera position is bound).
  void _bindDraw(Matrix4 worldTransform) {
    final item = _drawItem!;
    final geometry = _drawGeometry!;
    final activeVertex = _drawVertex!;
    final materialVertex = _drawMaterialVertex;
    final surfaceShader = _drawSurfaceShader;
    final masked = _drawMasked;
    final fragmentShader = _drawFragment!;
    if (_drawDepthPath ||
        (geometry is UnskinnedGeometry && geometry.morphTargets == null)) {
      if (_drawDepthPath) {
        geometry.bindPositionStream(_renderPass);
      } else {
        geometry.bindGeometryBuffers(_renderPass);
      }
      final frameInfoView = _passFrameInfoView ??= emplaceUnskinnedFrameInfo(
        _transientsBuffer,
        _lightSpaceMatrix,
        _cameraPosition,
        depthBias: 0.0,
      );
      if (!identical(_boundFrameInfoShader, activeVertex)) {
        _renderPass.bindUniform(
          activeVertex.cachedUniformSlot('FrameInfo'),
          frameInfoView,
        );
        _boundFrameInfoShader = activeVertex;
      }
    } else {
      geometry.bind(
        _renderPass,
        _transientsBuffer,
        worldTransform,
        _lightSpaceMatrix,
        _cameraPosition,
        shaderOverride: materialVertex,
        depthBias: 0.0,
      );
      _boundFrameInfoShader = null;
    }
    if (materialVertex != null) {
      item.shadowMaterial.bindVertexStage(
        _renderPass,
        materialVertex,
        _transientsBuffer,
      );
    }
    if (_coloredTransmissionOnly) {
      final tint = item.shadowMaterial.shadowTransmissionColor!;
      _transmissionScratch[0] = tint.x;
      _transmissionScratch[1] = tint.y;
      _transmissionScratch[2] = tint.z;
      _transmissionScratch[3] = 0.0;
      _renderPass.bindUniform(
        fragmentShader.cachedUniformSlot('ShadowTransmissionInfo'),
        _transientsBuffer.emplace(ByteData.sublistView(_transmissionScratch)),
      );
    } else if (surfaceShader != null) {
      item.shadowMaterial.bindDepthSurface(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
        cameraPosition: _lightView.orthographic
            ? _cameraPosition
            : _lightView.position,
        cameraForward: _lightView.forward,
        orthographic: _lightView.orthographic,
        viewProjection: _lightSpaceMatrix,
      );
    } else if (item.shadowMaterial.depthAlphaMasked) {
      item.shadowMaterial.bindDepthAlphaMask(
        _renderPass,
        fragmentShader,
        _transientsBuffer,
      );
    } else if (clipInUse && masked) {
      // Masked for its clip planes alone.
      bindNoAlphaMask(_renderPass, fragmentShader, _transientsBuffer);
    }
    // A clip twin and a material's own depth fragment declare the planes.
    if (_drawClipped || surfaceShader != null) {
      _clipBinding.bind(
        _renderPass,
        fragmentShader,
        item.shadowMaterial,
        _transientsBuffer,
        cut: clipInUse && _drawClipped,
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
    debugContext: () => 'shadow caster ${geometry.runtimeType}',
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
