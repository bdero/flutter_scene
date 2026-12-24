import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Matrix4;
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/geometry/geometry.dart' show VertexSpace;
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/material/material.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/render/render_scene.dart';

/// An engine [Component] that draws a [Mesh].
///
/// While the owning node is part of a live scene, a `MeshComponent`
/// registers one [RenderItem] per [MeshPrimitive] with the scene's flat
/// render layer, and refreshes those items each frame.
///
/// A node's [Node.mesh] getter and setter are a convenience over the
/// node's first `MeshComponent`.
/// {@category Scene graph}
class MeshComponent extends Component {
  /// Creates a component that draws [mesh].
  MeshComponent(this._mesh);

  Mesh _mesh;

  /// The mesh this component draws.
  ///
  /// Assigning a different mesh re-registers render items when its primitive
  /// geometry changes. Material-only changes retain the existing items.
  Mesh get mesh => _mesh;
  set mesh(Mesh value) {
    if (identical(_mesh, value)) return;
    if (isAttached) node.markPrePassDirty();
    if (_canRetainRenderItems(value)) {
      // The old mesh's primitives are no longer read by this node; the new
      // ones are, under the same conditions as at registration.
      if (isAttached) {
        for (final primitive in _mesh.primitives) {
          primitive.dropPrePassReader(node);
        }
      }
      _mesh = value;
      if (isAttached && _plain) {
        for (final primitive in _mesh.primitives) {
          primitive.notePrePassReader(node);
        }
      }
      _refreshRetainedMaterials();
      return;
    }
    _unregisterRenderItems();
    _mesh = value;
    _registerRenderItems();
    if (isAttached) node.markBoundsDirty();
  }

  bool _canRetainRenderItems(Mesh value) {
    if (_mesh.primitives.length != value.primitives.length) return false;
    for (var i = 0; i < value.primitives.length; i++) {
      if (!identical(
        _mesh.primitives[i].geometry,
        value.primitives[i].geometry,
      )) {
        return false;
      }
    }
    return true;
  }

  // A primitive's geometry and material (and the primitive list) cannot reach
  // the items drawing them, so the pre-pass compares them each walk; edits
  // reach a settled node through [PrePassEpoch].
  void _applyPrimitiveAssignments() {
    final primitives = _mesh.primitives;
    var itemsMatch = _renderItems.length == primitives.length;
    for (var i = 0; itemsMatch && i < primitives.length; i++) {
      itemsMatch = identical(_renderItems[i].geometry, primitives[i].geometry);
    }
    if (itemsMatch) {
      _refreshRetainedMaterials();
      return;
    }
    _unregisterRenderItems();
    _registerRenderItems();
    node.markBoundsDirty();
  }

  void _refreshRetainedMaterials() {
    if (_renderItems.length != _mesh.primitives.length) return;
    var staticShadowChanged = false;
    for (var i = 0; i < _renderItems.length; i++) {
      final item = _renderItems[i];
      final material = _mesh.primitives[i].material;
      if (identical(item.material, material)) continue;
      if (!setEquals(item.material.sceneInputs, material.sceneInputs)) {
        markMaterialSceneInputsChanged();
      }
      item.material = material;
      // Now, not at the next tick, so a capture before it never reaches a
      // material that cannot draw yet.
      item.visible = !material.drawsNothing;
      staticShadowChanged |= item.shadowStatic && item.castsShadows;
    }
    if (staticShadowChanged) {
      node.internalRenderScene?.markStaticShadowDirty();
    }
  }

  // One render item per mesh primitive. Empty while the component is not
  // mounted.
  static final Matrix4 _identity = Matrix4.identity();

  final List<RenderItem> _renderItems = [];
  late final bool _plain = runtimeType == MeshComponent;
  final List<int> _boundsVersions = [];
  int _worldTransformVersion = -1;

  /// The render items registered for this component's mesh primitives, empty
  /// while not mounted. Exposed so a subclass (the LOD component) can tag the
  /// items it just registered.
  @protected
  List<RenderItem> get renderItems => _renderItems;

  /// Morph weights the scene realizer recorded for this node instance
  /// (glTF `node.weights` overriding the mesh defaults), applied to the
  /// owning node when the component mounts.
  @internal
  List<double>? initialMorphWeights;

  /// Clones the mesh wrapper, so each instance owns its primitives (and can be
  /// reskinned independently); the geometry and materials stay shared.
  ///
  /// A subclass has more state than its mesh, so it does not clone unless it
  /// overrides this.
  @override
  Component? cloneFor(Node cloneOwner) =>
      _plain ? MeshComponent(mesh.clone()) : null;

  @override
  void onMount() {
    _registerRenderItems();
    final weights = initialMorphWeights;
    if (weights != null && node.internalMorphWeights != null) {
      node.setMorphWeights(weights);
    }
  }

  @override
  void onUnmount() => _unregisterRenderItems();

  void _registerRenderItems() {
    if (!isMounted) return;
    final renderScene = node.internalRenderScene;
    if (renderScene == null) return;
    // New items hold nothing yet, so the next walk visits the node.
    node.markPrePassDirty();
    for (final primitive in _mesh.primitives) {
      final item =
          RenderItem(geometry: primitive.geometry, material: primitive.material)
            ..sourceNode = node
            ..drawSource = primitive;
      _renderItems.add(item);
      _boundsVersions.add(-1);
      renderScene.add(item);
    }
    onRenderItemsRegistered();
  }

  /// Called after this component registers its render items, on mount and on
  /// geometry-changing [mesh] assignments.
  ///
  /// Subclasses that decorate the registered items (the LOD component tags
  /// them with its selection) must do so here rather than in [onMount], or
  /// the decoration is lost when the items are rebuilt.
  @protected
  void onRenderItemsRegistered() {}

  /// Updates render items after a [MeshPrimitive.material] change.
  ///
  /// No-op while unmounted since mounting registers fresh items.
  @internal
  void refreshMaterials() {
    _refreshRetainedMaterials();
  }

  void _unregisterRenderItems() {
    // Guard on attachment, not mount state: [Component.unmount] clears
    // the mounted flag before invoking [onUnmount], so checking
    // isMounted here would skip removal during teardown and leave the
    // render items in the scene forever. The owning node's render scene
    // is still reachable until after every component has unmounted.
    if (isAttached) {
      final renderScene = node.internalRenderScene;
      if (renderScene != null) {
        for (final item in _renderItems) {
          renderScene.remove(item);
        }
      }
      for (final primitive in _mesh.primitives) {
        primitive.dropPrePassReader(node);
      }
    }
    _renderItems.clear();
    _boundsVersions.clear();
    _worldTransformVersion = -1;
  }

  /// Refreshes this component's render items from the owning node's
  /// current world transform, skin, and cull state. Called once per frame
  /// by the scene pre-pass while the node is visible.
  ///
  /// Returns whether the items are settled: a repeat call with nothing
  /// changed would leave them as they are, so the pre-pass may skip the node.
  ///
  /// When [subframeFrame], [subframeSession] and [subframeSample] are given,
  /// the refresh serves a sub-frame scene sample: skinning uploads go to a
  /// per-sample texture, caches that describe the main frame stay untouched,
  /// and the caller restores the items afterwards.
  @internal
  bool refreshRenderItems({
    int? subframeFrame,
    int? subframeSession,
    int? subframeSample,
  }) {
    if (_renderItems.isEmpty) return true;
    final subframe =
        subframeFrame != null &&
        subframeSession != null &&
        subframeSample != null;
    _applyPrimitiveAssignments();
    // The debug view override is a plain per-frame copy; it never touches the
    // shadow or bounds state below, and the walk is skipped while no node
    // anywhere sets one.
    final debugView = Node.debugViewOverrideCount == 0
        ? null
        : node.effectiveDebugView;
    for (final item in _renderItems) {
      item.debugView = debugView;
    }
    final worldTransformVersion = node.worldTransformVersion;
    if (_staticStateUnchanged(worldTransformVersion)) {
      // A sub-frame sample of a still, unskinned node draws with the state
      // already on the item; the main frame's motion bookkeeping stays put.
      if (subframe) return true;
      var settled = true;
      // Likewise its primitive list, edited in place without a setter.
      if (_plain) {
        _mesh.markPrePassWatched();
        // A primitive flag only this node reads marks this node alone.
        for (final primitive in _mesh.primitives) {
          primitive.notePrePassReader(node);
        }
      }
      // Still since the last refresh, so last frame's motion is spent;
      // otherwise a node that stops keeps reporting its final step.
      for (final item in _renderItems) {
        // Settled items stop re-reading their geometry's bounds version, so
        // a bounds change must reach them through the pre-pass epoch. Only a
        // plain component's node can settle; subclasses (particles, trails)
        // rebuild their geometry every frame and are walked every frame.
        if (_plain) item.geometry.prePassWatched = true;
        if (item.material.drawsNothingCanChange) settled = false;
        if (!item.isMoving) continue;
        item.isMoving = false;
        item.previousWorldTransform.setFrom(item.worldTransform);
      }
      return settled;
    }
    final worldTransform = node.globalTransform;
    final transformChanged = worldTransformVersion != _worldTransformVersion;
    final windingFlipped = node.windingFlipped;

    // A skinned node computes its joint matrices once per frame. The texture
    // rides on the render items, not the geometry, so nodes sharing one
    // skinned geometry (clones) each draw with their own skeleton; the
    // render passes apply it to the geometry per draw. The upload waits for
    // the scene to commit to drawing the frame (RenderScene.flushJointUploads).
    final skin = node.skin;
    final renderScene = node.internalRenderScene;
    final jointsTexture = skin == null
        ? null
        : subframe
        ? skin.getSubframeJointsTexture(
            frame: subframeFrame,
            session: subframeSession,
            sample: subframeSample,
          )
        : skin.getJointsTexture();
    final jointsTextureWidth = skin?.getTextureWidth() ?? 0;
    if (skin != null && !subframe) renderScene?.pendingJointUploads.add(skin);

    final frustumCulled = node.frustumCulled;
    final layers = node.layers;
    final lightChannelMask = node.lightChannelMask;
    final highlightColor = node.highlightColor;
    for (var index = 0; index < _renderItems.length; index++) {
      final item = _renderItems[index];
      final primitive = _mesh.primitives[index];
      // The node's mode and the primitive's opt-out stay separate: the mode
      // decides the color gate, the opt-out only subtracts casting.
      final effectiveShadowMode = node.shadowCastingMode;
      final effectiveCastsShadows =
          primitive.castsShadow && effectiveShadowMode != ShadowCastingMode.off;
      // A material can declare itself draw-less for the frame (the shadow
      // catcher at zero intensity); its item then joins no pass at all.
      final visible = !item.material.drawsNothing;
      final skinAttached = skin != null && item.jointsTexture == null;
      final skinDetached = skin == null && item.jointsTexture != null;
      final skinChanged = skinAttached || skinDetached;
      final staticShadowChanged =
          (item.visible != visible ||
              item.shadowStatic != node.shadowStatic ||
              item.shadowCastingMode != effectiveShadowMode ||
              item.primitiveCastsShadow != primitive.castsShadow ||
              item.lightChannelMask != lightChannelMask ||
              transformChanged ||
              skinChanged) &&
          (item.shadowStatic || node.shadowStatic) &&
          (item.castsShadows || effectiveCastsShadows);
      item.visible = visible;
      item.primitiveVisible = primitive.visible;
      final frustumCulledChanged = item.frustumCulled != frustumCulled;
      item.frustumCulled = frustumCulled;
      item.layers = layers;
      item.renderOrder = node.renderOrder;
      item.lightChannelMask = lightChannelMask;
      final isMoving =
          transformChanged ||
          skinDetached ||
          (skin != null && jointsTexture != null);
      item.isMoving = isMoving;
      item.previousWorldTransform.setFrom(item.worldTransform);
      // World-space vertices draw without the node's transform.
      final worldSpace = item.geometry.vertexSpace == VertexSpace.world;
      final itemTransform = worldSpace ? _identity : worldTransform;
      final boundsVersion = item.geometry.localBoundsVersion;
      final geometryBoundsChanged = _boundsVersions[index] != boundsVersion;
      if (transformChanged || geometryBoundsChanged) {
        item.worldTransform.setFrom(itemTransform);
      }
      item.refreshWinding(!worldSpace && windingFlipped);
      item.shadowStatic = node.shadowStatic;
      item.shadowCastingMode = effectiveShadowMode;
      item.receivesShadows = node.receivesShadows;
      item.primitiveCastsShadow = primitive.castsShadow;
      item.highlightColor = highlightColor;
      if (skin != null) {
        item.previousJointsTexture = skin.getPreviousJointsTexture();
        item.jointsTexture = jointsTexture;
        item.jointsTextureWidth = jointsTextureWidth;
        item.skin = skin;
      } else if (skinDetached) {
        item.previousJointsTexture = null;
        item.jointsTexture = null;
        item.jointsTextureWidth = 0;
        item.skin = null;
        item.preSkinnedVertices = null;
        item.preSkinnedSource = null;
      }
      final morphWeights = node.internalMorphWeights;
      item.updateMorphWeights(morphWeights);
      // Grow the bounds before this frame culls against them.
      if (morphWeights != null) item.geometry.coverMorphWeights(morphWeights);
      if (transformChanged) item.geometry.coverWorldTransform(itemTransform);
      if (staticShadowChanged && !subframe) {
        renderScene?.markStaticShadowDirty();
      }

      _boundsVersions[index] = boundsVersion;
      final wasBounded = item.worldBounds != null;
      final boundsChanged =
          transformChanged || geometryBoundsChanged || skinChanged
          ? item.refreshWorldBounds()
          : false;
      final isBounded = item.worldBounds != null;

      // A toggled cull flag or a bounded/unbounded transition changes the
      // BVH membership and needs a rebuild; a plain move only needs a
      // refit.
      if (frustumCulledChanged || wasBounded != isBounded) {
        renderScene?.markBvhStructureDirty();
      } else if (boundsChanged && item.frustumCulled) {
        renderScene?.markBvhBoundsDirty();
      }
    }
    if (!subframe) _worldTransformVersion = worldTransformVersion;
    return false;
  }

  // Whether every item already holds what a refresh would give it.
  bool _staticStateUnchanged(int worldTransformVersion) {
    var unchanged =
        node.skin == null &&
        node.internalMorphWeights == null &&
        worldTransformVersion == _worldTransformVersion;
    for (var index = 0; unchanged && index < _renderItems.length; index++) {
      final item = _renderItems[index];
      final primitive = _mesh.primitives[index];
      unchanged =
          item.jointsTexture == null &&
          item.morphWeights == null &&
          item.visible == !item.material.drawsNothing &&
          item.primitiveVisible == primitive.visible &&
          item.frustumCulled == node.frustumCulled &&
          item.layers == node.layers &&
          item.renderOrder == node.renderOrder &&
          item.lightChannelMask == node.lightChannelMask &&
          item.shadowStatic == node.shadowStatic &&
          item.shadowCastingMode == node.shadowCastingMode &&
          item.receivesShadows == node.receivesShadows &&
          item.primitiveCastsShadow == primitive.castsShadow &&
          identical(item.highlightColor, node.highlightColor) &&
          _boundsVersions[index] == item.geometry.localBoundsVersion;
    }
    return unchanged;
  }

  /// Whether the pre-pass would leave this component's items as they are,
  /// with the node shown or hidden as [visible] says. Debug builds ask this
  /// of every node the pre-pass skips.
  @internal
  bool debugItemsCurrent(bool visible) {
    if (_renderItems.isEmpty) return true;
    if (!visible) return _renderItems.every((item) => !item.visible);
    final primitives = _mesh.primitives;
    if (_renderItems.length != primitives.length) return false;
    for (var index = 0; index < _renderItems.length; index++) {
      final item = _renderItems[index];
      final primitive = primitives[index];
      if (!identical(item.geometry, primitive.geometry) ||
          !identical(item.material, primitive.material) ||
          item.debugView != null ||
          item.isMoving) {
        return false;
      }
    }
    return _staticStateUnchanged(node.worldTransformVersion);
  }

  /// Keeps this component's render items out of the render passes.
  /// Called by the scene pre-pass while the owning node is hidden.
  @internal
  void hideRenderItems({bool subframe = false}) {
    // A hidden node still owns its items: a primitive flag marks it alone.
    // A sub-frame sample leaves the main frame's pre-pass bookkeeping alone.
    if (!subframe && _plain) {
      for (final primitive in _mesh.primitives) {
        primitive.notePrePassReader(node);
      }
    }
    for (final item in _renderItems) {
      if (item.visible && item.shadowStatic && item.castsShadows && !subframe) {
        node.internalRenderScene?.markStaticShadowDirty();
      }
      item.visible = false;
    }
  }
}
