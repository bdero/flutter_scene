import 'dart:math' as math;
import 'dart:typed_data';

import 'package:vector_math/vector_math.dart';

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene3d/src/animation.dart' show SceneAnimationResolver;
import 'package:scene3d/src/render/debug_view.dart';
import 'package:scene3d/src/skin.dart';
import 'package:scene3d/src/camera.dart';
import 'package:scene3d/src/components/camera_component.dart';
import 'package:scene3d/src/components/directional_light_component.dart';
import 'package:scene3d/src/components/environment_volume_component.dart';
import 'package:scene3d/src/components/hemisphere_light_component.dart';
import 'package:scene3d/src/components/irradiance_volume_component.dart';
import 'package:scene3d/src/components/point_light_component.dart';
import 'package:scene3d/src/components/rect_area_light_component.dart';
import 'package:scene3d/src/components/sphere_area_light_component.dart';
import 'package:scene3d/src/components/tube_area_light_component.dart';
import 'package:scene3d/src/components/planar_reflector_component.dart';
import 'package:scene3d/src/components/reflection_probe_component.dart';
import 'package:scene3d/src/components/spot_light_component.dart';
import 'package:scene3d/src/geometry/geometry.dart';
import 'package:scene3d/src/geometry/joint_palette.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/clipping.dart';
import 'package:scene3d/src/render/bvh.dart';
import 'package:scene3d/src/render/clip_state.dart';
import 'package:scene3d/src/render/custom_render_pass.dart';
import 'package:scene3d/src/render/instance_packing.dart'
    show invalidateRetainedInstanceData, updateRetainedInstanceRanges;
import 'package:scene3d/src/mesh_draw.dart';
import 'package:scene3d/src/render/lod.dart';
import 'package:scene3d/src/render/occluder_polygons.dart';
import 'package:scene3d/src/render/occlusion_buffer.dart';
import 'package:scene3d/src/render/static_batch.dart';
import 'package:scene3d/src/render/render_layers.dart';
import 'package:scene3d/src/render_view.dart';
import 'package:scene3d/src/canvas/canvas_order.dart' show CanvasRegistry;

/// One drawable primitive in the flat render layer.
///
/// A [RenderItem] is created when a mesh-bearing node is mounted into a
/// scene and lives until that node is unmounted or its geometry changes. The
/// scene pre-pass refreshes [material], [visible], [frustumCulled], and
/// [worldTransform] each frame; the render passes iterate the flat
/// [RenderScene] and never walk the node tree.
class RenderItem {
  RenderItem({required this.geometry, required Material material})
    : _material = material,
      geometryIdentity = identityHashCode(geometry),
      materialIdentity = identityHashCode(material);

  static int _nextSequence = 0;

  /// The order this item was created in, which keeps one node's primitives
  /// in their mesh order when nothing else separates them.
  final int sequence = _nextSequence++;

  /// Vertex and index data for this primitive.
  final Geometry geometry;

  /// The mesh part this item draws, for its [MeshDrawSelector].
  @internal
  MeshDrawSource? drawSource;

  /// Shader and per-material parameters.
  Material get material => _material;
  set material(Material value) {
    if (identical(_material, value)) return;
    _material = value;
    materialIdentity = identityHashCode(value);
    staticBatch?.owner.noteChanged(this);
  }

  /// The batch drawing this item in its place, while it holds still with
  /// others like it. A batched item is out of the render scene.
  @internal
  StaticBatch? staticBatch;

  /// The items this one draws in place of, when it is a batch's own item.
  @internal
  List<RenderItem>? batchMembers;

  /// The batch this item is the drawn item of.
  @internal
  StaticBatch? batchOf;

  /// The batcher's frame at which this item's node was last seen settled, or
  /// -1 while it is not.
  @internal
  int settledFrame = -1;

  /// Frames this item must hold still before it joins a batch.
  @internal
  int settleWait = StaticBatcher.settleFrames;

  Material _material;

  /// Identity sort keys for [geometry] and [material], cached so the batching
  /// sorts in the depth prepass and shadow encoder compare plain integers.
  /// Those comparators run O(n log n) times per pass per frame, and
  /// identityHashCode is a runtime call that installs a hash in the object
  /// header on first use. [materialIdentity] is refreshed by the setter above.
  final int geometryIdentity;
  int materialIdentity;

  /// Which casters of the same geometry this one draws with in the shadow map
  /// being recorded. Negative when the shadow does not depend on the material.
  /// Set by the shadow encoder, which consumes it before the next map.
  int shadowMergeKey = 0;

  /// Level-of-detail state, set by an [LodComponent] when the item is
  /// registered. When non-null the encoder picks one of its levels per view
  /// (or culls) from the item's projected screen size, instead of drawing
  /// [geometry] and [material]. Those serve as the highest-detail fallback
  /// and the source of [cullBounds].
  LodSelection? lod;

  /// The `Node` that owns this item, set once when the item is registered.
  ///
  /// Typed as `Object?` to keep the render layer free of a node import (the
  /// same reason [RenderScene.widgetComponents] is loosely typed). Consumers
  /// that need the node (the object-filtered draw's node predicate and
  /// per-node color) cast it back to `Node`.
  Object? sourceNode;

  /// Whether the owning node and all of its ancestors are visible.
  /// Refreshed each frame by the scene pre-pass.
  bool visible = false;

  /// Mirrors the owning `MeshPrimitive.visible`, refreshed each frame.
  /// Ands with [visible] to gate the color passes; independent of
  /// [castsShadows], so a primitive can be excluded from color while still
  /// casting a shadow.
  bool primitiveVisible = true;

  /// Mirrors the owning node's frustum-cull opt-in, refreshed each frame.
  bool frustumCulled = true;

  /// The owning node's render layers (a 32-bit bitmask), refreshed each
  /// frame. A render pass skips this item when its view's layer mask does
  /// not intersect (`layers & layerMask == 0`).
  int layers = kRenderLayerAll;

  /// The owning node's [Node.renderOrder], sorted right after the
  /// material's render order.
  double renderOrder = 0.0;

  /// The owning node's light channels (an 8-bit bitmask), refreshed each
  /// frame. A light shades this item only when its own channel mask
  /// intersects (`light.channelMask & lightChannelMask != 0`), and a
  /// directional light's caster mask is tested against it the same way.
  int lightChannelMask = 0xFF;

  /// The owning node's effective surface debug view override, refreshed each
  /// frame (null inherits the scene's view). See `Node.debugView`.
  DebugView? debugView;

  /// Whether the owning node's world transform reverses triangle winding.
  bool nodeWindingFlipped = false;

  /// Whether this item's base geometry needs reversed native winding.
  bool get windingFlipped => windingFor(geometry);

  /// Stores the owning node's transform parity.
  @internal
  void refreshWinding(bool value) => nodeWindingFlipped = value;

  /// Returns the winding parity for [drawnGeometry].
  ///
  /// A selected level of detail can use a different source convention from
  /// the item's base geometry.
  @internal
  bool windingFor(Geometry drawnGeometry) =>
      nodeWindingFlipped != drawnGeometry.sourceWindingFlipped;

  /// Mirrors the owning node's `shadowStatic` promise, refreshed each frame.
  /// Static casters render into cached shadow tiles; dynamic casters render
  /// every frame (see the shadow cache).
  bool shadowStatic = false;

  /// Mirrors the owning node's `shadowCastingMode`, refreshed each frame.
  ShadowCastingMode shadowCastingMode = ShadowCastingMode.on;

  /// Mirrors the owning node's `receivesShadows`, refreshed each frame. The
  /// encoder hands it to the material before picking its shader.
  bool receivesShadows = true;

  /// Mirrors the owning `MeshPrimitive.castsShadow`, refreshed each frame.
  /// Kept apart from [shadowCastingMode] rather than folded into it: a
  /// primitive opting out must stop the casting without also pulling a
  /// shadows-only node back into the color image.
  bool primitiveCastsShadow = true;

  /// Whether this item renders into shadow maps at all.
  bool get castsShadows =>
      primitiveCastsShadow && shadowCastingMode != ShadowCastingMode.off;

  /// Whether this item casts from every face, ignoring material culling.
  bool get shadowDoubleSided =>
      shadowCastingMode == ShadowCastingMode.doubleSided;

  /// Whether this item draws into the color image this frame: visible, its
  /// primitive shown, and not a shadows-only caster. The shadow passes test
  /// [castsShadows] instead, so the two are independent.
  bool get drawsColor =>
      visible &&
      primitiveVisible &&
      shadowCastingMode != ShadowCastingMode.shadowsOnly;

  /// The owning node's joints texture and its edge length in texels, or
  /// null/0 for an unskinned node. Refreshed each frame from the node's
  /// [Skin]. Carried per item rather than on the geometry so nodes sharing
  /// one skinned geometry (clones of a skinned model) each draw with their
  /// own skeleton; every render pass applies it via [applyJointsTexture]
  /// just before binding a draw.
  gpu.Texture? jointsTexture;
  gpu.Texture? previousJointsTexture;
  int jointsTextureWidth = 0;

  /// The owning node's skin, or null for an unskinned node. Refreshed with
  /// [jointsTexture].
  Skin? skin;

  /// [preSkinnedSource]'s vertices skinned by this frame's compute pass, or
  /// null to skin in the vertex shader. Set by `ComputeSkinning.dispatch`.
  gpu.BufferView? preSkinnedVertices;

  /// The geometry [preSkinnedVertices] were skinned from. A draw of another
  /// (a level of detail) skins in its vertex shader.
  Geometry? preSkinnedSource;

  /// Applies this item's joints texture to [drawnGeometry] (which differs
  /// from [geometry] when a level of detail was selected), clearing any prior
  /// skeleton on a [SkinnedGeometry] when this item has no skin. No-op for
  /// unskinned geometries. Render passes call this immediately before the
  /// geometry's bind, so a geometry shared between items holds the right
  /// skeleton (or bind pose) for each draw.
  void applyJointsTexture(Geometry drawnGeometry) {
    final texture = jointsTexture;
    if (texture == null && drawnGeometry is! SkinnedGeometry) return;
    drawnGeometry.setJointsTexture(texture, jointsTextureWidth);
    drawnGeometry.setDrawSkin(texture == null ? null : skin);
    drawnGeometry.setPreSkinnedVertices(
      texture != null && identical(drawnGeometry, preSkinnedSource)
          ? preSkinnedVertices
          : null,
    );
  }

  /// The owning node's live morph target weights, or null for an unmorphed
  /// node. Refreshed each frame. Carried per item (like [jointsTexture]) so
  /// nodes sharing one morphed geometry each draw with their own weights.
  Float32List? morphWeights;

  /// Applies this item's morph weights to [drawnGeometry]. No-op for
  /// unmorphed items. Render passes call this immediately before the
  /// geometry's bind, next to [applyJointsTexture].
  void applyMorphWeights(Geometry drawnGeometry) {
    final weights = morphWeights;
    if (weights == null) return;
    drawnGeometry.setMorphWeights(weights);
  }

  /// The values of [morphWeights] in the frame before.
  Float32List? get previousMorphWeights => _previousMorphWeights;
  Float32List? _previousMorphWeights;
  Float32List? _lastMorphWeights;
  bool _isMorphing = false;

  /// Sets [morphWeights] for this frame and keeps the last ones as
  /// [previousMorphWeights].
  void updateMorphWeights(Float32List? weights) {
    morphWeights = weights;
    _isMorphing = false;
    if (weights == null) {
      _previousMorphWeights = _lastMorphWeights = null;
      return;
    }
    final last = _lastMorphWeights;
    if (last == null || last.length != weights.length) {
      _lastMorphWeights = Float32List.fromList(weights);
      _previousMorphWeights = Float32List.fromList(weights);
      return;
    }
    for (var i = 0; i < weights.length; i++) {
      if (last[i] != weights[i]) _isMorphing = true;
    }
    _lastMorphWeights = _previousMorphWeights!..setAll(0, weights);
    _previousMorphWeights = last;
  }

  /// Whether this item needs motion vectors: it moved, or its morph weights
  /// changed.
  bool get needsVelocity =>
      isMoving || (_isMorphing && geometry.usesGpuMorphing);

  /// World-space transform, refreshed each frame from the owning node.
  final Matrix4 worldTransform = Matrix4.identity();

  /// The previous frame's world-space transform, for motion vector rendering.
  final Matrix4 previousWorldTransform = Matrix4.identity();

  /// Whether this item moved, deformed, or changed instances this frame.
  bool isMoving = false;

  /// Start index of this item's punctual-light list in the shared per-frame
  /// light-index buffer, and how many lights follow. Refreshed each frame by
  /// the light culler; the shader loops that slice so a fragment only shades
  /// the lights that reach this item. `count` 0 means no punctual lights.
  int lightListOffset = 0;
  int lightListCount = 0;

  /// Scratch accumulator the light culler appends this item's light indices to
  /// before flattening them into the shared buffer. Reused across frames to
  /// avoid per-item allocation; cleared at the start of each cull.
  final List<int> lightScratch = [];

  /// The owning node's highlight color (linear RGBA), or null when the node
  /// is not highlighted. Refreshed each frame; the selection-outline pass
  /// draws only highlighted items, using this as the mask color.
  Vector4? highlightColor;

  /// Index into [RenderScene.items] while registered, or `-1`. Maintained
  /// by [RenderScene.add] and [RenderScene.remove] so unregistering is a
  /// swap removal instead of a list scan.
  int sceneSlot = -1;

  /// Per-instance model transforms, or `null` for a non-instanced item.
  ///
  /// When set, this item draws [geometry] / [material] once per entry,
  /// each at `worldTransform * transform`. Refreshed each frame from the
  /// owning [InstancedMeshComponent].
  List<Matrix4>? instanceTransforms;

  /// Monotonic revision of [instanceTransforms] copied from `InstancedMesh`,
  /// so in-place instance mutations invalidate static shadow signatures even
  /// when the list identity is unchanged.
  int instanceRevision = 0;

  /// Per-instance linear RGBA multipliers matching [instanceTransforms].
  List<Vector4>? instanceColors;

  /// Packed custom per-instance attribute floats, [instanceAttributeFloats]
  /// per instance in declaration order, or null when none are supplied.
  Float32List? instanceAttributeData;

  /// Custom attribute floats each instance carries, zero unless the material
  /// declares `instance_attributes`.
  int instanceAttributeFloats = 0;

  /// Per-instance local winding parity matching [instanceTransforms].
  List<bool>? instanceWindingFlipped;

  /// Whether each instance is culled after this item's aggregate BVH test.
  bool cullInstances = false;

  /// Whether translucent instances are sorted back to front within this item.
  bool sortTransparentInstances = true;

  /// Indices accepted by the current view, or null when every instance passes.
  List<int>? visibleInstanceIndices;

  final List<int> _visibleInstanceScratch = [];

  /// Packed world-space instance AABBs, six floats per instance.
  Float32List? _instanceWorldBounds;

  /// Packed world transform and color records, twenty floats per instance plus
  /// [instanceAttributeFloats] custom attribute floats.
  @internal
  Float32List? instanceWorldData;

  /// Combined node/instance winding parity matching [instanceWorldData].
  @internal
  Uint8List? instanceWorldWindingFlipped;

  static final Matrix4 _instanceWorldScratch = Matrix4.zero();
  static final Aabb3 _instanceAabbScratch = Aabb3();

  /// Rebuilds cached world-space bounds and draw data after a node, geometry,
  /// or instance change. Static groups pay this once during setup. When
  /// [dirtyRanges] is non-null and existing buffers already match the current
  /// instance layout, only the dirty index spans are repacked.
  @internal
  void refreshInstanceData({List<({int start, int end})>? dirtyRanges}) {
    _depthFitInstanceBounds = null;
    final instances = instanceTransforms;
    final bounds = geometry.localBounds;
    final colors = instanceColors;
    if (instances == null) {
      _instanceWorldBounds = null;
      instanceWorldData = null;
      instanceWorldWindingFlipped = null;
      return;
    }
    final boundsLength = instances.length * 6;
    final boundsSameLayout = (bounds == null || !cullInstances)
        ? _instanceWorldBounds == null
        : _instanceWorldBounds?.length == boundsLength;
    final packedBounds = bounds == null || !cullInstances
        ? null
        : (_instanceWorldBounds?.length == boundsLength
              ? _instanceWorldBounds!
              : Float32List(boundsLength));
    final attributes = instanceAttributeData;
    final attributeFloats = attributes == null ? 0 : instanceAttributeFloats;
    final recordFloats = 20 + attributeFloats;
    final dataLength = instances.length * recordFloats;
    final dataSameLayout = colors == null || colors.length != instances.length
        ? instanceWorldData == null
        : instanceWorldData?.length == dataLength;
    final packedData = colors == null || colors.length != instances.length
        ? null
        : (instanceWorldData?.length == dataLength
              ? instanceWorldData!
              : Float32List(dataLength));
    final windingSameLayout =
        instanceWorldWindingFlipped?.length == instances.length;
    final packedWinding = windingSameLayout
        ? instanceWorldWindingFlipped!
        : Uint8List(instances.length);
    final retainedWinding = instanceWindingFlipped;

    void packIndex(int i) {
      _instanceWorldScratch
        ..setFrom(worldTransform)
        ..multiply(instances[i]);
      if (packedBounds != null) {
        _instanceAabbScratch
          ..copyFrom(bounds!)
          ..transform(_instanceWorldScratch);
        final offset = i * 6;
        packedBounds[offset] = _instanceAabbScratch.min.x;
        packedBounds[offset + 1] = _instanceAabbScratch.min.y;
        packedBounds[offset + 2] = _instanceAabbScratch.min.z;
        packedBounds[offset + 3] = _instanceAabbScratch.max.x;
        packedBounds[offset + 4] = _instanceAabbScratch.max.y;
        packedBounds[offset + 5] = _instanceAabbScratch.max.z;
      }
      if (packedData != null) {
        final offset = i * recordFloats;
        packedData.setAll(offset, _instanceWorldScratch.storage);
        packedData.setAll(offset + 16, colors![i].storage);
        if (attributeFloats > 0) {
          packedData.setRange(
            offset + 20,
            offset + recordFloats,
            attributes!,
            i * attributeFloats,
          );
        }
      }
      final instanceFlipped =
          retainedWinding?[i] ?? (instances[i].determinant() < 0);
      packedWinding[i] = windingFlipped != instanceFlipped ? 1 : 0;
    }

    final incremental =
        dirtyRanges != null &&
        boundsSameLayout &&
        dataSameLayout &&
        windingSameLayout;
    if (incremental) {
      for (final range in dirtyRanges) {
        final start = range.start < 0 ? 0 : range.start;
        final end = range.end > instances.length ? instances.length : range.end;
        for (var i = start; i < end; i++) {
          packIndex(i);
        }
      }
    } else {
      for (var i = 0; i < instances.length; i++) {
        packIndex(i);
      }
    }
    _instanceWorldBounds = packedBounds;
    if (packedData != null) {
      if (incremental) {
        updateRetainedInstanceRanges(
          packedData,
          packedWinding,
          dirtyRanges,
          recordFloats,
        );
      } else {
        invalidateRetainedInstanceData(packedData);
      }
    }
    instanceWorldData = packedData;
    instanceWorldWindingFlipped = packedWinding;
  }

  /// Refreshes [visibleInstanceIndices] and returns whether anything remains.
  @internal
  bool cullVisibleInstances(Frustum frustum, List<Plane> additionalPlanes) {
    final instances = instanceTransforms;
    final bounds = geometry.localBounds;
    if (!cullInstances || instances == null || bounds == null) {
      visibleInstanceIndices = null;
      return true;
    }

    final aggregate = worldBounds;
    if (aggregate != null &&
        _insidePlane(aggregate, frustum.plane0) &&
        _insidePlane(aggregate, frustum.plane1) &&
        _insidePlane(aggregate, frustum.plane2) &&
        _insidePlane(aggregate, frustum.plane3) &&
        _insidePlane(aggregate, frustum.plane4) &&
        _insidePlane(aggregate, frustum.plane5)) {
      var insideAdditionalPlanes = true;
      for (final plane in additionalPlanes) {
        if (!_insidePlane(aggregate, plane)) {
          insideAdditionalPlanes = false;
          break;
        }
      }
      if (insideAdditionalPlanes) {
        visibleInstanceIndices = null;
        return true;
      }
    }

    if (_instanceWorldBounds?.length != instances.length * 6) {
      refreshInstanceData();
    }
    final instanceWorldBounds = _instanceWorldBounds!;

    final visible = _visibleInstanceScratch..clear();
    for (var i = 0; i < instances.length; i++) {
      final offset = i * 6;
      if (_outsidePlane(instanceWorldBounds, offset, frustum.plane0) ||
          _outsidePlane(instanceWorldBounds, offset, frustum.plane1) ||
          _outsidePlane(instanceWorldBounds, offset, frustum.plane2) ||
          _outsidePlane(instanceWorldBounds, offset, frustum.plane3) ||
          _outsidePlane(instanceWorldBounds, offset, frustum.plane4) ||
          _outsidePlane(instanceWorldBounds, offset, frustum.plane5)) {
        continue;
      }
      var outside = false;
      for (final plane in additionalPlanes) {
        if (_outsidePlane(instanceWorldBounds, offset, plane)) {
          outside = true;
          break;
        }
      }
      if (!outside) visible.add(i);
    }
    visibleInstanceIndices = visible.length == instances.length
        ? null
        : visible;
    return visible.isNotEmpty;
  }

  // World-space instance AABBs for the near-plane fit when instance culling
  // keeps none, built on demand and dropped by [refreshInstanceData].
  Float32List? _depthFitInstanceBounds;

  // Instanced items with more instances than this fall back to their
  // aggregate bounds in the near-plane fit, bounding its per-frame cost.
  // Dense sets (grass, debris) hug the ground, where the aggregate bound is
  // already close to the per-instance one.
  static const int _maxDepthFitInstances = 2048;

  /// A lower bound on the planar view depth of any of this item's visible
  /// points (see [aabbDepthLowerBound]). An instanced item whose aggregate
  /// bounds could set a new [best] is refined per instance, since a spread
  /// set (a skyline ring around the camera) has aggregate bounds far nearer
  /// than any instance. Infinity when the item draws nothing in [frustum];
  /// the search stops early once a bound reaches [floor].
  @internal
  double depthLowerBound(
    Frustum frustum,
    Vector3 eye,
    Vector3 forward,
    double cosHalfAngle,
    double best, {
    double floor = 0.0,
  }) {
    final aggregate = worldBounds;
    if (aggregate == null) return 0.0;
    final whole = aggregate.depthLowerBound(eye, forward, cosHalfAngle);
    final instances = instanceTransforms;
    final localBounds = geometry.localBounds;
    if (whole >= best ||
        instances == null ||
        localBounds == null ||
        instances.length > _maxDepthFitInstances) {
      return whole;
    }
    final packed = _packedInstanceBounds(instances, localBounds);
    var nearest = double.infinity;
    for (var i = 0; i < instances.length; i++) {
      final offset = i * 6;
      if (_outsidePlane(packed, offset, frustum.plane0) ||
          _outsidePlane(packed, offset, frustum.plane1) ||
          _outsidePlane(packed, offset, frustum.plane2) ||
          _outsidePlane(packed, offset, frustum.plane3) ||
          _outsidePlane(packed, offset, frustum.plane4) ||
          _outsidePlane(packed, offset, frustum.plane5)) {
        continue;
      }
      final bound = aabbDepthLowerBound(
        packed[offset],
        packed[offset + 1],
        packed[offset + 2],
        packed[offset + 3],
        packed[offset + 4],
        packed[offset + 5],
        eye.x,
        eye.y,
        eye.z,
        forward.x,
        forward.y,
        forward.z,
        cosHalfAngle,
      );
      if (bound < nearest) {
        nearest = bound;
        if (nearest <= floor) break;
      }
    }
    return nearest;
  }

  // World-space AABBs of [instances], six floats each: the culling cache
  // when instance culling keeps one, else built on demand and kept until
  // [refreshInstanceData].
  Float32List _packedInstanceBounds(
    List<Matrix4> instances,
    Aabb3 localBounds,
  ) {
    final culled = _instanceWorldBounds;
    if (culled != null && culled.length == instances.length * 6) {
      return culled;
    }
    final cached = _depthFitInstanceBounds;
    if (cached != null && cached.length == instances.length * 6) {
      return cached;
    }
    final packed = Float32List(instances.length * 6);
    for (var i = 0; i < instances.length; i++) {
      _instanceWorldScratch
        ..setFrom(worldTransform)
        ..multiply(instances[i]);
      _instanceAabbScratch
        ..copyFrom(localBounds)
        ..transform(_instanceWorldScratch);
      final offset = i * 6;
      packed[offset] = _instanceAabbScratch.min.x;
      packed[offset + 1] = _instanceAabbScratch.min.y;
      packed[offset + 2] = _instanceAabbScratch.min.z;
      packed[offset + 3] = _instanceAabbScratch.max.x;
      packed[offset + 4] = _instanceAabbScratch.max.y;
      packed[offset + 5] = _instanceAabbScratch.max.z;
    }
    return _depthFitInstanceBounds = packed;
  }

  /// How far along the ray from [origin] in unit [direction] this item's
  /// bounds start (each instance's for an instanced item), zero from inside,
  /// or null when the ray misses them. For diagnostics that name where on
  /// screen something happens.
  @internal
  double? rayBoundsDistance(Vector3 origin, Vector3 direction) {
    final aggregate = worldBounds;
    if (aggregate == null) return null;
    final instances = instanceTransforms;
    final localBounds = geometry.localBounds;
    final packed = instances == null || localBounds == null
        ? Float32List.fromList([
            aggregate.min.x,
            aggregate.min.y,
            aggregate.min.z,
            aggregate.max.x,
            aggregate.max.y,
            aggregate.max.z,
          ])
        : _packedInstanceBounds(instances, localBounds);
    var nearest = double.infinity;
    for (var offset = 0; offset < packed.length; offset += 6) {
      var near = 0.0;
      var far = double.infinity;
      for (var axis = 0; axis < 3 && near <= far; axis++) {
        final o = origin[axis];
        final d = direction[axis];
        final lo = packed[offset + axis];
        final hi = packed[offset + axis + 3];
        if (d.abs() < 1e-12) {
          if (o < lo || o > hi) far = -1.0;
          continue;
        }
        final t0 = (lo - o) / d;
        final t1 = (hi - o) / d;
        near = math.max(near, math.min(t0, t1));
        far = math.min(far, math.max(t0, t1));
      }
      if (near <= far && near < nearest) nearest = near;
    }
    return nearest.isFinite ? nearest : null;
  }

  static bool _outsidePlane(Float32List bounds, int offset, Plane plane) {
    final normal = plane.normal;
    final x = bounds[offset + (normal.x < 0 ? 0 : 3)];
    final y = bounds[offset + (normal.y < 0 ? 1 : 4)];
    final z = bounds[offset + (normal.z < 0 ? 2 : 5)];
    return normal.x * x + normal.y * y + normal.z * z + plane.constant < 0;
  }

  static bool _insidePlane(Aabb3 bounds, Plane plane) {
    final normal = plane.normal;
    final x = normal.x < 0 ? bounds.max.x : bounds.min.x;
    final y = normal.y < 0 ? bounds.max.y : bounds.min.y;
    final z = normal.z < 0 ? bounds.max.z : bounds.min.z;
    return normal.x * x + normal.y * y + normal.z * z + plane.constant >= 0;
  }

  /// Node-local aggregate AABB covering every instance, used to
  /// frustum-cull an instanced item as a single unit.
  ///
  /// `null` means the instanced item is unbounded and always drawn.
  /// Ignored for non-instanced items.
  Aabb3? instanceBounds;

  /// The local-space AABB this item is frustum-culled against, or `null`
  /// when it should be treated as always visible.
  ///
  /// An instanced item uses its [instanceBounds]; an unskinned
  /// [SkinnedGeometry] uses its bind-pose vertex bounds instead of any posed
  /// skeleton union stored in [Geometry.localBounds].
  Aabb3? get cullBounds {
    if (instanceTransforms != null) return instanceBounds;
    final geom = geometry;
    if (geom is SkinnedGeometry && jointsTexture == null) {
      return geom.bindPoseBounds;
    }
    return geom.localBounds;
  }

  /// World-space AABB ([cullBounds] transformed by [worldTransform]), or
  /// `null` when the item is unbounded.
  ///
  /// Refreshed each frame by [refreshWorldBounds] and consumed by the
  /// scene's spatial structure.
  Aabb3? worldBounds;

  // Reused across [refreshWorldBounds] calls so a steady-state refresh
  // allocates nothing.
  static final Aabb3 _worldBoundsScratch = Aabb3();

  /// Recomputes [worldBounds] from [cullBounds] and [worldTransform], and
  /// returns whether the value changed since the previous call.
  ///
  /// Call after refreshing [worldTransform]. The owning component uses
  /// the return value to know when the spatial structure is stale.
  bool refreshWorldBounds() {
    final local = cullBounds;
    if (local == null) {
      if (worldBounds == null) return false;
      worldBounds = null;
      return true;
    }
    _worldBoundsScratch
      ..copyFrom(local)
      ..transform(worldTransform);
    final current = worldBounds;
    if (current == null) {
      worldBounds = Aabb3.copy(_worldBoundsScratch);
      return true;
    }
    if (current.min == _worldBoundsScratch.min &&
        current.max == _worldBoundsScratch.max) {
      return false;
    }
    current.copyFrom(_worldBoundsScratch);
    return true;
  }
}

/// The retained render layer for a `Scene`: every [RenderItem], plus a
/// spatial structure the render passes cull against.
///
/// The node graph registers and unregisters items as mesh-bearing nodes
/// are mounted into and out of the scene. Bounded items are placed in a
/// [Bvh]; unbounded items (no [RenderItem.worldBounds], or
/// [RenderItem.frustumCulled] off) are always visited.
class RenderScene {
  /// Every registered render item, in no particular order.
  final List<RenderItem> items = [];

  /// Blends and writes every animation source mounted in this scene.
  SceneAnimationResolver? animationResolver;

  /// The resolver, made when the first animation source registers. A scene
  /// that animates nothing never has one, so a build of such a scene does
  /// not carry it.
  SceneAnimationResolver ensureAnimationResolver() =>
      animationResolver ??= SceneAnimationResolver();

  /// Skins whose joint matrices this frame's pre-pass computed but has not
  /// uploaded yet (see [flushJointUploads]).
  final Set<Skin> pendingJointUploads = {};

  /// Commits the pending joint matrices as this frame's pose. The scene calls
  /// this only once it knows the frame draws, so a frame that re-presents its
  /// previous image never waits on the uploads (each is a synchronous submit
  /// on Vulkan). Where the engine's skinned shaders read joint palettes, the
  /// joints texture uploads only for a draw that binds it.
  void flushJointUploads() {
    if (pendingJointUploads.isEmpty) return;
    final uploadTexture = !engineSkinsFromJointPalettes;
    for (final skin in pendingJointUploads) {
      skin.commitJointMatrices(uploadTexture: uploadTexture);
    }
    pendingJointUploads.clear();
  }

  /// The directional lights contributed by mounted
  /// [DirectionalLightComponent]s, in registration order.
  final List<DirectionalLightComponent> directionalLights = [];

  /// Selects the directional light used by features that currently accept one
  /// light, including cascaded shadows and sun scattering.
  ///
  /// Higher explicit priority wins. Equal priorities use emitted luminance,
  /// matching the usual dominant-light fallback. Registration order is only
  /// the final tie breaker for otherwise equivalent lights.
  // TODO(directional-shadows): allocate cascade atlas slots per light so more
  // than one directional light can cast shadows in the same view.
  DirectionalLightComponent? get primaryDirectionalLight {
    DirectionalLightComponent? best;
    var bestPriority = 0;
    var bestStrength = 0.0;
    for (final component in directionalLights) {
      // A hidden node's light does not contribute.
      if (!component.node.internalEffectiveVisible) continue;
      final light = component.light;
      final strength =
          light.intensity *
          (light.color.x * 0.2126 +
              light.color.y * 0.7152 +
              light.color.z * 0.0722);
      if (best == null ||
          light.priority > bestPriority ||
          (light.priority == bestPriority && strength > bestStrength)) {
        best = component;
        bestPriority = light.priority;
        bestStrength = strength;
      }
    }
    return best;
  }

  /// Registers [light] as an active directional light. Called by a
  /// [DirectionalLightComponent] when its owning node mounts.
  void addDirectionalLight(DirectionalLightComponent light) {
    directionalLights.add(light);
  }

  /// The mounted widget components, in registration order. `SceneView`
  /// listens to [widgetComponentsChanged] and hosts each component's widget
  /// subtree invisibly.
  final List<Object> widgetComponents = [];

  /// Bumped whenever [widgetComponents] changes.
  final SceneValueNotifier<int> widgetComponentsChanged =
      SceneValueNotifier<int>(0);

  /// Registers a mounted widget component (typed as Object to keep this
  /// render-layer file free of a widgets dependency).
  void addWidgetComponent(Object component) {
    widgetComponents.add(component);
    widgetComponentsChanged.value++;
  }

  /// Unregisters an unmounted widget component.
  void removeWidgetComponent(Object component) {
    widgetComponents.remove(component);
    widgetComponentsChanged.value++;
  }

  /// The mounted semantics components, in registration order. `SceneView`
  /// projects each one's node bounds into its semantics tree while
  /// assistive technology is active.
  final List<Object> semanticsComponents = [];

  /// Bumped whenever [semanticsComponents] changes.
  final SceneValueNotifier<int> semanticsComponentsChanged =
      SceneValueNotifier<int>(0);

  /// Registers a mounted semantics component. Called by the component
  /// when its owning node mounts.
  void addSemanticsComponent(Object component) {
    semanticsComponents.add(component);
    semanticsComponentsChanged.value++;
  }

  /// Unregisters an unmounted semantics component.
  void removeSemanticsComponent(Object component) {
    semanticsComponents.remove(component);
    semanticsComponentsChanged.value++;
  }

  /// Unregisters [light]. Called when its owning node unmounts.
  void removeDirectionalLight(DirectionalLightComponent light) {
    directionalLights.remove(light);
  }

  /// The point lights contributed by mounted [PointLightComponent]s, in
  /// registration order. Collected into the per-frame punctual light buffer.
  final List<PointLightComponent> pointLights = [];

  /// Registers [light] as an active point light. Called by a
  /// [PointLightComponent] when its owning node mounts.
  void addPointLight(PointLightComponent light) {
    pointLights.add(light);
  }

  /// Unregisters [light]. Called when its owning node unmounts.
  void removePointLight(PointLightComponent light) {
    pointLights.remove(light);
  }

  /// The rect area lights contributed by mounted [RectAreaLightComponent]s,
  /// in registration order. Collected into the per-frame punctual light
  /// buffer.
  final List<RectAreaLightComponent> rectAreaLights = [];

  /// Registers [light] as an active rect area light. Called by a
  /// [RectAreaLightComponent] when its owning node mounts.
  void addRectAreaLight(RectAreaLightComponent light) {
    rectAreaLights.add(light);
  }

  /// Unregisters [light]. Called when its owning node unmounts.
  void removeRectAreaLight(RectAreaLightComponent light) {
    rectAreaLights.remove(light);
  }

  /// The spherical area lights contributed by mounted
  /// [SphereAreaLightComponent]s, in registration order.
  final List<SphereAreaLightComponent> sphereAreaLights = [];

  /// Registers [light] as an active sphere area light.
  void addSphereAreaLight(SphereAreaLightComponent light) {
    sphereAreaLights.add(light);
  }

  /// Unregisters [light] when its owning node unmounts.
  void removeSphereAreaLight(SphereAreaLightComponent light) {
    sphereAreaLights.remove(light);
  }

  /// The tube area lights contributed by mounted [TubeAreaLightComponent]s,
  /// in registration order.
  final List<TubeAreaLightComponent> tubeAreaLights = [];

  /// Registers [light] as an active tube area light.
  void addTubeAreaLight(TubeAreaLightComponent light) {
    tubeAreaLights.add(light);
  }

  /// Unregisters [light] when its owning node unmounts.
  void removeTubeAreaLight(TubeAreaLightComponent light) {
    tubeAreaLights.remove(light);
  }

  /// The spot lights contributed by mounted [SpotLightComponent]s, in
  /// registration order. Collected into the per-frame punctual light buffer.
  final List<SpotLightComponent> spotLights = [];

  /// Registers [light] as an active spot light. Called by a
  /// [SpotLightComponent] when its owning node mounts.
  void addSpotLight(SpotLightComponent light) {
    spotLights.add(light);
  }

  /// Unregisters [light]. Called when its owning node unmounts.
  void removeSpotLight(SpotLightComponent light) {
    spotLights.remove(light);
  }

  /// The environment volumes contributed by mounted
  /// [EnvironmentVolumeComponent]s, in registration order. Folded into the
  /// scene's environment blend by camera position each frame.
  final List<EnvironmentVolumeComponent> environmentVolumeComponents = [];

  /// Registers [volume] as an active environment volume. Called by an
  /// [EnvironmentVolumeComponent] when its owning node mounts.
  void addEnvironmentVolumeComponent(EnvironmentVolumeComponent volume) {
    environmentVolumeComponents.add(volume);
  }

  /// Unregisters [volume]. Called when its owning node unmounts.
  void removeEnvironmentVolumeComponent(EnvironmentVolumeComponent volume) {
    environmentVolumeComponents.remove(volume);
  }

  /// The irradiance volumes contributed by mounted
  /// [IrradianceVolumeComponent]s, in registration order. At most one is
  /// active per frame, chosen by priority among those containing the camera.
  final List<IrradianceVolumeComponent> irradianceVolumeComponents = [];

  /// Registers [volume] as an active irradiance volume. Called by an
  /// [IrradianceVolumeComponent] when its owning node mounts.
  void addIrradianceVolumeComponent(IrradianceVolumeComponent volume) {
    irradianceVolumeComponents.add(volume);
  }

  /// Unregisters [volume]. Called when its owning node unmounts.
  void removeIrradianceVolumeComponent(IrradianceVolumeComponent volume) {
    irradianceVolumeComponents.remove(volume);
  }

  /// The reflection probes contributed by mounted
  /// [ReflectionProbeComponent]s, in registration order. Each contributes
  /// its captured environment to the image-based-lighting cross-fade by
  /// camera position, and pending captures render before the frame's views.
  final List<ReflectionProbeComponent> reflectionProbeComponents = [];

  /// Registers [probe] as an active reflection probe. Called by a
  /// [ReflectionProbeComponent] when its owning node mounts.
  void addReflectionProbeComponent(ReflectionProbeComponent probe) {
    reflectionProbeComponents.add(probe);
  }

  /// Unregisters [probe]. Called when its owning node unmounts.
  void removeReflectionProbeComponent(ReflectionProbeComponent probe) {
    reflectionProbeComponents.remove(probe);
  }

  /// The hemisphere lights contributed by mounted [HemisphereLightComponent]s.
  final List<HemisphereLightComponent> hemisphereLights = [];

  /// Registers [light] as an active hemisphere light.
  void addHemisphereLightComponent(HemisphereLightComponent light) {
    hemisphereLights.add(light);
  }

  /// Unregisters [light].
  void removeHemisphereLightComponent(HemisphereLightComponent light) {
    hemisphereLights.remove(light);
  }

  /// Sums the exact L0/L1 diffuse spherical harmonics of every enabled,
  /// visible [HemisphereLightComponent] in the scene, or null when none are
  /// active (keeping the zero-cost path when unused).
  List<Vector3>? activeHemisphereSh({Matrix3? environmentTransform}) {
    List<Vector3>? sum;
    for (final component in hemisphereLights) {
      if (!component.enabled ||
          !component.node.internalEffectiveVisible ||
          component.light.intensity <= 0.0) {
        continue;
      }
      final sh = component.light.toSphericalHarmonics(
        directionOverride: component.worldDirection,
        environmentTransform: environmentTransform,
      );
      if (sum == null) {
        sum = sh;
      } else {
        for (var i = 0; i < 4; i++) {
          sum[i].add(sh[i]);
        }
      }
    }
    return sum;
  }

  /// The planar reflectors contributed by mounted
  /// [PlanarReflectorComponent]s, in registration order. Each visible one
  /// renders a per-frame mirrored scene capture before the primary view's
  /// scene pass.
  final List<PlanarReflectorComponent> planarReflectorComponents = [];

  /// Registers [reflector] as an active planar reflector. Called by a
  /// [PlanarReflectorComponent] when its owning node mounts.
  void addPlanarReflectorComponent(PlanarReflectorComponent reflector) {
    planarReflectorComponents.add(reflector);
  }

  /// Unregisters [reflector]. Called when its owning node unmounts.
  void removePlanarReflectorComponent(PlanarReflectorComponent reflector) {
    planarReflectorComponents.remove(reflector);
  }

  /// The 2D content: drawables, canvas layers and 2D cameras.
  final CanvasRegistry canvas = CanvasRegistry();

  /// The mounted [CameraComponent]s, in mount order. The first is the
  /// auto-promoted primary when no [cameraOverride] is set.
  final List<CameraComponent> cameras = [];

  /// An explicit primary-camera override, set through `Scene.camera`. When
  /// non-null it wins over auto-promotion; when null the primary resolves to
  /// the first mounted [CameraComponent], then the current `Camera2D`'s 3D
  /// camera, or null when there are neither.
  Camera? cameraOverride;

  /// Registers [camera] as a mounted camera. Called by a [CameraComponent]
  /// when its owning node mounts.
  void addCamera(CameraComponent camera) {
    cameras.add(camera);
  }

  /// Unregisters [camera]. Called when its owning node unmounts.
  void removeCamera(CameraComponent camera) {
    cameras.remove(camera);
  }

  /// The scene's primary camera: the explicit [cameraOverride] if set, else
  /// the first mounted [CameraComponent]'s camera, else the current
  /// `Camera2D`'s 3D camera, else null.
  Camera? get primaryCamera =>
      cameraOverride ??
      (cameras.isEmpty
          ? canvas.currentCamera?.camera
          : cameras.first.toCamera());

  Camera? _lastViewCamera;

  /// The camera of the first on-screen view the last frame rendered (or of
  /// its first view when all render offscreen), or null before a frame.
  Camera? get lastViewCamera => _lastViewCamera;

  /// Records the views a frame renders, so [listenerCamera] can follow the
  /// first on-screen one (or the first view when all render offscreen).
  void recordRenderedViews(List<RenderView> views) {
    if (views.isEmpty) return;
    _lastViewCamera = views
        .firstWhere((view) => view.target == null, orElse: () => views.first)
        .camera;
  }

  /// The camera the audio listener follows when no `AudioListener` is
  /// mounted: [primaryCamera], else the camera of the last recorded on-screen
  /// view (a `SceneView`'s camera or camera builder). A tick that runs before
  /// render sees the previous frame's view, so the ears trail a moving view
  /// camera by one frame.
  Camera? get listenerCamera => primaryCamera ?? _lastViewCamera;

  Bvh _bvh = Bvh.build([]);
  int _structureRevision = 0;
  int _staticShadowRevision = 0;

  /// Changes when render items are added or removed.
  int get structureRevision => _structureRevision;

  /// Changes when a retained static shadow caster changes.
  int get staticShadowRevision => _staticShadowRevision;

  /// Invalidates the cached static-caster fingerprint.
  void markStaticShadowDirty() {
    _staticShadowRevision++;
  }

  /// The spatial structure over the bounded items, current after
  /// [rebuildIfDirty]. Used by the light culler to scatter each light onto the
  /// items it reaches.
  Bvh get bvh => _bvh;

  final List<RenderItem> _alwaysVisible = [];

  // The BVH needs a full rebuild: an item was added or removed, or an
  // item's BVH membership changed.
  bool _structureDirty = true;

  // A bounded item moved; the BVH can refit instead of rebuilding.
  bool _boundsDirty = false;

  /// Optional callback fired when scene graph contents or bounds mutate, used
  /// by `Scene` to wake on-demand `SceneView`s.
  void Function()? onSceneMutated;

  void notifySceneMutated() => onSceneMutated?.call();

  void add(RenderItem item) {
    item.sceneSlot = items.length;
    items.add(item);
    _structureRevision++;
    _structureDirty = true;
    onSceneMutated?.call();
  }

  /// The automatic batches of still meshes.
  late final StaticBatcher staticBatches = StaticBatcher(this);

  /// The occluders of the view whose passes are being encoded, or null.
  /// [cull] asks it on behalf of any pass whose frustum it serves.
  OcclusionBuffer? occlusion;

  final OcclusionBuffer _occlusionBuffer = OcclusionBuffer();
  static final Float32List _occluderCorners = Float32List(12);
  // Occluder polygons drawn for one view, which bounds the CPU cost.
  static const int _maxOccluderPolygons = 256;
  // An occluder must be at least this wide for its distance to be drawn, a
  // radius a quarter of how far off it is.
  static const double _minOccluderSize = 0.25;
  // Occluders covering less of the image than this are not worth asking.
  static const double _minOcclusionCoverage = 0.05;

  // Frames left to sit out after occluders hid next to nothing, and how many
  // to sit out the next time, so a view with a floor and open sky stops
  // paying for the question.
  int _occlusionIdleFrames = 0;
  int _occlusionBackoff = 1;
  // Items the occluders were asked about and hid, in the view's color pass.
  int _occlusionAsked = 0;
  int _occlusionHid = 0;

  /// Draws the large opaque meshes in front of [eye] into the occlusion
  /// buffer for a perspective view with [viewProjection] and [frustum], and
  /// makes it [occlusion] until [endOcclusion]. Items outside [layerMask]
  /// are not drawn by the view, so they hide nothing.
  void beginOcclusion(
    Matrix4 viewProjection,
    Frustum frustum,
    Vector3 eye,
    int layerMask,
  ) {
    occlusion = null;
    if (!OcclusionBuffer.enabled) return;
    // What the last frame's occluders were worth decides this frame's.
    if (_occlusionAsked > 0) {
      if (_occlusionHid * 20 < _occlusionAsked) {
        _occlusionIdleFrames = _occlusionBackoff;
        if (_occlusionBackoff < 64) _occlusionBackoff *= 2;
      } else {
        _occlusionBackoff = 1;
      }
      _occlusionAsked = 0;
      _occlusionHid = 0;
    }
    if (_occlusionIdleFrames > 0) {
      _occlusionIdleFrames--;
      return;
    }
    final m = viewProjection.storage;
    // An orthographic view has no depth in clip w to compare.
    if (m[3] == 0 && m[7] == 0 && m[11] == 0) return;
    final buffer = _occlusionBuffer..begin(viewProjection);
    final clip = FrameClip.current;
    var polygons = 0;
    void consider(RenderItem item) {
      if (polygons >= _maxOccluderPolygons) return;
      final batch = item.batchOf;
      if (batch != null) {
        // A batch keeps no readable copy, but the meshes it stands in for
        // do. They are looked at largest first, down to the first that is
        // too small from anywhere in the batch's bounds.
        final bounds = item.worldBounds!;
        final dx = eye.x < bounds.min.x
            ? bounds.min.x - eye.x
            : (eye.x > bounds.max.x ? eye.x - bounds.max.x : 0.0);
        final dy = eye.y < bounds.min.y
            ? bounds.min.y - eye.y
            : (eye.y > bounds.max.y ? eye.y - bounds.max.y : 0.0);
        final dz = eye.z < bounds.min.z
            ? bounds.min.z - eye.z
            : (eye.z > bounds.max.z ? eye.z - bounds.max.z : 0.0);
        final nearest = math.sqrt(dx * dx + dy * dy + dz * dz);
        final radii = batch.radii;
        final members = batch.largestFirst;
        for (var i = 0; i < members.length; i++) {
          final radius = radii[i];
          if (radius < _minOccluderSize * nearest) break;
          final member = members[i];
          final box = member.worldBounds!;
          final cx = (box.min.x + box.max.x) * 0.5 - eye.x;
          final cy = (box.min.y + box.max.y) * 0.5 - eye.y;
          final cz = (box.min.z + box.max.z) * 0.5 - eye.z;
          final limit = radius / _minOccluderSize;
          if (cx * cx + cy * cy + cz * cz <= limit * limit) consider(member);
        }
        return;
      }
      final material = item.material;
      final geometry = item.geometry;
      if (!item.visible ||
          !item.primitiveVisible ||
          item.shadowCastingMode == ShadowCastingMode.shadowsOnly ||
          (item.layers & layerMask) == 0 ||
          item.lod != null ||
          item.instanceTransforms != null ||
          item.jointsTexture != null ||
          item.morphWeights != null ||
          item.drawSource?.drawSelector != null ||
          !material.drawsOpaque ||
          material.drawsNothing ||
          material.depthAlphaMasked ||
          material.coverageSurfaceShader != null ||
          material.overridesDepth ||
          material.displayReferred ||
          clip.clips(material) ||
          geometry.vertexSpace != VertexSpace.model ||
          material.vertexShaderForGeometry(geometry) != null) {
        return;
      }
      final source = OccluderPolygons.of(geometry);
      if (source == null) return;
      final cull = material.renderCullMode;
      final world = item.worldTransform.storage;
      final flipped = item.windingFlipped;
      final local = source.positions;
      final out = _occluderCorners;
      for (var p = 0; p < source.count; p++) {
        final o = p * 12;
        for (var c = 0; c < 4; c++) {
          final x = local[o + c * 3];
          final y = local[o + c * 3 + 1];
          final z = local[o + c * 3 + 2];
          out[c * 3] = world[0] * x + world[4] * y + world[8] * z + world[12];
          out[c * 3 + 1] =
              world[1] * x + world[5] * y + world[9] * z + world[13];
          out[c * 3 + 2] =
              world[2] * x + world[6] * y + world[10] * z + world[14];
        }
        if (cull != gpu.CullMode.none) {
          // A face the material culls from here is not drawn, so it hides
          // nothing. Counter-clockwise corners face along their normal.
          final ux = out[3] - out[0],
              uy = out[4] - out[1],
              uz = out[5] - out[2];
          final vx = out[6] - out[0],
              vy = out[7] - out[1],
              vz = out[8] - out[2];
          final nx = uy * vz - uz * vy;
          final ny = uz * vx - ux * vz;
          final nz = ux * vy - uy * vx;
          final toward =
              nx * (eye.x - out[0]) +
              ny * (eye.y - out[1]) +
              nz * (eye.z - out[2]);
          final front = flipped ? toward < 0 : toward > 0;
          if (front != (cull == gpu.CullMode.backFace)) continue;
        }
        final triangle =
            out[9] == out[6] && out[10] == out[7] && out[11] == out[8];
        buffer.addPolygon(out, 0, triangle ? 3 : 4);
        polygons++;
      }
    }

    _bvh.visitLarge(eye, _minOccluderSize, consider);
    for (final item in _alwaysVisible) {
      if (item.worldBounds != null) consider(item);
    }
    if (buffer.coverage < _minOcclusionCoverage) return;
    buffer.serve(frustum);
    occlusion = buffer;
  }

  /// Ends the view [beginOcclusion] was called for.
  void endOcclusion() => occlusion = null;

  /// Takes [item] out of the drawn set because a batch now draws it.
  @internal
  void removeBatched(RenderItem item) => _remove(item);

  /// Puts back an item a batch stopped drawing.
  @internal
  void restoreBatched(RenderItem item) => add(item);

  /// Every item a node registered, looking through batches to the items
  /// they stand in for. For code that reads items by node or reads their
  /// geometry, which a batch's own item cannot answer for.
  List<RenderItem> get sourceItems {
    if (staticBatches.batches.isEmpty) return items;
    return [
      for (final item in items)
        if (item.batchMembers case final members?) ...members else item,
    ];
  }

  void remove(RenderItem item) {
    // Leaving the scene takes the item's batch apart, which puts it back in
    // the list for the removal below.
    staticBatches.noteChanged(item);
    _remove(item);
  }

  void _remove(RenderItem item) {
    final slot = item.sceneSlot;
    if (slot < 0) return;
    final last = items.removeLast();
    if (!identical(last, item)) {
      items[slot] = last;
      last.sceneSlot = slot;
    }
    item.sceneSlot = -1;
    _structureRevision++;
    _structureDirty = true;
    onSceneMutated?.call();
  }

  /// Flags the BVH for a full rebuild. Called when an item's BVH
  /// membership changed (its `frustumCulled` flag toggled, or it became
  /// bounded or unbounded).
  void markBvhStructureDirty() {
    _structureDirty = true;
    onSceneMutated?.call();
  }

  /// Flags the BVH for a refit. Called when a bounded item moved but the
  /// item set and membership are unchanged.
  void markBvhBoundsDirty() {
    _boundsDirty = true;
    onSceneMutated?.call();
  }

  /// Brings the spatial structure up to date with the current items.
  /// Call once per frame, after the pre-pass and before the render
  /// passes. Rebuilds on a structural change, otherwise refits when an
  /// item moved, otherwise does nothing.
  void rebuildIfDirty() {
    if (_structureDirty) {
      _structureDirty = false;
      _boundsDirty = false;
      _alwaysVisible.clear();
      final bounded = <RenderItem>[];
      for (final item in items) {
        if (item.frustumCulled && item.worldBounds != null) {
          bounded.add(item);
        } else {
          _alwaysVisible.add(item);
        }
      }
      _bvh = Bvh.build(bounded);
    } else if (_boundsDirty) {
      _boundsDirty = false;
      _bvh.refit();
    }
  }

  /// Visits every item potentially visible to [frustum]: the bounded
  /// items whose world AABB intersects it, plus every always-visible
  /// item.
  ///
  /// Returns how many bounded items the BVH rejected without ever visiting
  /// them. Every pass culls against its own frustum, so the count is
  /// returned rather than recorded here; only the color pass charges it to
  /// the render stats.
  ///
  /// With [sourceItems], a batch of still meshes is visited as the items it
  /// stands in for, for a pass that picks what it draws by node.
  int cull(
    Frustum frustum,
    void Function(RenderItem) visit, {
    List<Plane> additionalPlanes = const [],
    bool sourceItems = false,
  }) {
    if (sourceItems && staticBatches.batches.isNotEmpty) {
      final each = visit;
      visit = (item) {
        final members = item.batchMembers;
        if (members == null) {
          each(item);
        } else {
          members.forEach(each);
        }
      };
    }
    // An item the user clip planes cut away whole is dropped here, for every
    // pass at once. One that opts out of the scene's planes stays.
    final clip = FrameClip.current;
    var clipped = 0;
    // The view's occluders hide whole groups of items, for the passes that
    // look out of that view.
    final held = occlusion;
    final occluders = held != null && !held.isEmpty && held.serves(frustum)
        ? held
        : null;
    final visited = _bvh.query(
      frustum,
      identical(clip, FrameClip.none) && !materialClipInUse
          ? visit
          : (item) {
              if (clip.clips(item.material) &&
                  clip.culls(item.material, item.worldBounds!)) {
                clipped++;
                return;
              }
              visit(item);
            },
      additionalPlanes: additionalPlanes,
      occlusion: occluders,
    );
    if (occluders != null) {
      OcclusionBuffer.lastCulled = _bvh.occlusionCulled;
      _occlusionAsked += _bvh.occlusionAsked;
      _occlusionHid += _bvh.occlusionCulled;
    }
    for (final item in _alwaysVisible) {
      visit(item);
    }
    return _bvh.itemCount - visited + clipped;
  }

  /// The smallest lower bound on planar view depth, along [forward] from
  /// [eye], over the items drawn into a perspective view (layers in
  /// [layerMask]) through [frustum], whose corner ray makes an angle with
  /// forward of cosine [cosHalfAngle]. A view can raise its near plane to
  /// this without clipping anything it draws.
  ///
  /// [nearest] is the item that set the bound, so a caller can name what
  /// pins the plane (an unbounded item, or one whose bounds hold the eye).
  ///
  /// The search stops as soon as the bound reaches [floor] (a depth below
  /// which the caller cannot use it), which keeps it cheap when something is
  /// close to the camera.
  ({double depth, RenderItem? nearest}) nearestVisibleDepth({
    required Frustum frustum,
    required Vector3 eye,
    required Vector3 forward,
    required double cosHalfAngle,
    int layerMask = kRenderLayerAll,
    List<Plane> additionalPlanes = const [],
    double floor = 0.0,
  }) {
    RenderItem? nearest;
    var best = double.infinity;
    for (final item in _alwaysVisible) {
      if (!item.drawsColor || (item.layers & layerMask) == 0) continue;
      final bound = item.depthLowerBound(
        frustum,
        eye,
        forward,
        cosHalfAngle,
        best,
        floor: floor,
      );
      if (bound < best) {
        best = bound;
        nearest = item;
        if (best <= floor) return (depth: best, nearest: nearest);
      }
    }
    best = _bvh.nearestBound(
      frustum,
      eye,
      forward,
      cosHalfAngle,
      (item, currentBest) {
        if (!item.drawsColor || (item.layers & layerMask) == 0) {
          return double.infinity;
        }
        final bound = item.depthLowerBound(
          frustum,
          eye,
          forward,
          cosHalfAngle,
          currentBest,
          floor: floor,
        );
        if (bound < currentBest) nearest = item;
        return bound;
      },
      additionalPlanes: additionalPlanes,
      best: best,
      floor: floor,
    );
    return (depth: best, nearest: nearest);
  }

  /// Collects material inputs requested by this view's frustum candidates.
  Set<RenderInput> collectMaterialInputs(
    Frustum frustum, {
    int layerMask = kRenderLayerAll,
    List<Plane> additionalPlanes = const [],
    bool includeOffscreen = false,
  }) {
    final inputs = <RenderInput>{};
    void collect(RenderItem item) {
      if (!item.drawsColor || (item.layers & layerMask) == 0) {
        return;
      }
      inputs.addAll(item.material.sceneInputs);
      final lod = item.lod;
      if (lod != null) {
        for (final level in lod.levels) {
          inputs.addAll(level.material.sceneInputs);
        }
      }
    }

    if (includeOffscreen) {
      for (final item in items) {
        collect(item);
      }
    } else {
      cull(frustum, collect, additionalPlanes: additionalPlanes);
    }
    return inputs;
  }

  /// Whether any registered item's material (or LOD level's) satisfies [test],
  /// visible or not.
  bool anyMaterial(bool Function(Material material) test) {
    for (final item in items) {
      if (test(item.material)) return true;
      final lod = item.lod;
      if (lod == null) continue;
      for (final level in lod.levels) {
        if (test(level.material)) return true;
      }
    }
    return false;
  }

  /// Collects material inputs without view-dependent culling.
  Set<RenderInput> collectAllMaterialInputs() {
    final inputs = <RenderInput>{};
    for (final item in items) {
      inputs.addAll(item.material.sceneInputs);
      final lod = item.lod;
      if (lod != null) {
        for (final level in lod.levels) {
          inputs.addAll(level.material.sceneInputs);
        }
      }
    }
    return inputs;
  }
}

extension on Aabb3 {
  double depthLowerBound(Vector3 eye, Vector3 forward, double cosHalfAngle) =>
      aabbDepthLowerBound(
        min.x,
        min.y,
        min.z,
        max.x,
        max.y,
        max.z,
        eye.x,
        eye.y,
        eye.z,
        forward.x,
        forward.y,
        forward.z,
        cosHalfAngle,
      );
}
