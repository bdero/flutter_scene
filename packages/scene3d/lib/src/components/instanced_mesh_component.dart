import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart' show Matrix4;
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/components/component.dart';
import 'package:scene3d/src/geometry/geometry.dart' show VertexSpace;
import 'package:scene3d/src/light.dart' show ShadowCastingMode;
import 'package:scene3d/src/instanced_mesh.dart';
import 'package:scene3d/src/render/render_scene.dart';

/// An engine [Component] that draws an [InstancedMesh].
///
/// While the owning node is part of a live scene, this component
/// registers a single [RenderItem] for the whole instanced mesh and
/// refreshes it each frame. The render passes draw every instance from
/// that one item.
/// {@category Scene graph}
class InstancedMeshComponent extends Component {
  static final Matrix4 _identity = Matrix4.identity();

  /// Creates a component that draws [instancedMesh].
  InstancedMeshComponent(this.instancedMesh);

  /// The instanced mesh this component draws.
  final InstancedMesh instancedMesh;

  RenderItem? _renderItem;
  int _worldTransformVersion = -1;
  int _instanceRevision = -1;
  int _geometryBoundsVersion = -1;

  @override
  void onMount() {
    final renderScene = node.internalRenderScene;
    if (renderScene == null) return;
    final item =
        RenderItem(
            geometry: instancedMesh.geometry,
            material: instancedMesh.material,
          )
          ..sourceNode = node
          ..drawSource = instancedMesh;
    _renderItem = item;
    renderScene.add(item);
  }

  @override
  void onUnmount() {
    final item = _renderItem;
    if (item != null) {
      node.internalRenderScene?.remove(item);
      _renderItem = null;
      _worldTransformVersion = -1;
      _instanceRevision = -1;
      _geometryBoundsVersion = -1;
    }
  }

  /// Refreshes this component's render item from the owning node's
  /// transform and cull state and the current instance list. Called once
  /// per frame by the scene pre-pass while the node is visible.
  ///
  /// A [subframe] refresh leaves the main frame's cached versions alone so
  /// the next frame still sees the main pose as the previous one.
  @internal
  void refreshRenderItem({bool subframe = false}) {
    final item = _renderItem;
    if (item == null) return;
    item.debugView = Node.debugViewOverrideCount == 0
        ? null
        : node.effectiveDebugView;
    // A material can declare itself draw-less for the frame (the shadow
    // catcher at zero intensity); its item then joins no pass at all.
    final visible = !item.material.drawsNothing;
    final frustumCulled = node.frustumCulled;
    final lightChannelMask = node.lightChannelMask;
    final worldTransformVersion = node.worldTransformVersion;
    final instanceRevision = instancedMesh.revision;
    final geometryBoundsVersion = instancedMesh.geometry.localBoundsVersion;
    if (node.shadowStatic &&
        worldTransformVersion == _worldTransformVersion &&
        instanceRevision == _instanceRevision &&
        geometryBoundsVersion == _geometryBoundsVersion &&
        item.visible == visible &&
        item.frustumCulled == frustumCulled &&
        item.layers == node.layers &&
        item.shadowStatic == node.shadowStatic &&
        item.shadowCastingMode == node.shadowCastingMode &&
        item.receivesShadows == node.receivesShadows &&
        item.lightChannelMask == lightChannelMask) {
      return;
    }
    final frustumCulledChanged = item.frustumCulled != frustumCulled;
    item.frustumCulled = frustumCulled;
    item.layers = node.layers;
    item.renderOrder = node.renderOrder;
    final worldTransform = node.globalTransform;
    final boundsChangedByInput =
        worldTransformVersion != _worldTransformVersion ||
        instanceRevision != _instanceRevision ||
        geometryBoundsVersion != _geometryBoundsVersion;
    final staticShadowChanged =
        (item.visible != visible ||
            item.shadowStatic != node.shadowStatic ||
            item.shadowCastingMode != node.shadowCastingMode ||
            item.lightChannelMask != lightChannelMask ||
            boundsChangedByInput) &&
        (item.shadowStatic || node.shadowStatic) &&
        (item.castsShadows || node.shadowCastingMode != ShadowCastingMode.off);
    item.visible = visible;
    // World-space vertices draw without the node's transform, so instance
    // transforms place them directly.
    final worldSpace = instancedMesh.geometry.vertexSpace == VertexSpace.world;
    if (worldTransformVersion != _worldTransformVersion ||
        geometryBoundsVersion != _geometryBoundsVersion) {
      item.worldTransform.setFrom(worldSpace ? _identity : worldTransform);
    }
    item.refreshWinding(!worldSpace && node.windingFlipped);
    item.shadowStatic = node.shadowStatic;
    item.shadowCastingMode = node.shadowCastingMode;
    item.receivesShadows = node.receivesShadows;
    item.lightChannelMask = lightChannelMask;
    item.instanceTransforms = instancedMesh.instances;
    item.instanceRevision = instanceRevision;
    item.instanceColors = instancedMesh.colors;
    item.instanceAttributeData = instancedMesh.instanceAttributeData;
    item.instanceAttributeFloats = instancedMesh.instanceAttributeFloats;
    item.instanceWindingFlipped = instancedMesh.windingFlipped;
    item.cullInstances = instancedMesh.cullInstances;
    item.sortTransparentInstances = instancedMesh.sortTransparentInstances;
    if (staticShadowChanged && !subframe) {
      node.internalRenderScene?.markStaticShadowDirty();
    }
    if (instanceRevision != _instanceRevision ||
        geometryBoundsVersion != _geometryBoundsVersion) {
      item.instanceBounds = instancedMesh.aggregateBounds;
    }
    if (boundsChangedByInput) {
      final onlyInstancesChanged =
          worldTransformVersion == _worldTransformVersion &&
          geometryBoundsVersion == _geometryBoundsVersion &&
          instanceRevision != _instanceRevision;
      final dirtyRanges = onlyInstancesChanged
          ? instancedMesh.dirtyRangesSince(_instanceRevision)
          : null;
      item.refreshInstanceData(dirtyRanges: dirtyRanges);
    }

    final wasBounded = item.worldBounds != null;
    final boundsChanged = boundsChangedByInput
        ? item.refreshWorldBounds()
        : false;
    final isBounded = item.worldBounds != null;

    // A toggled cull flag or a bounded/unbounded transition changes the
    // BVH membership and needs a rebuild; a plain move only needs a
    // refit.
    final renderScene = node.internalRenderScene;
    if (frustumCulledChanged || wasBounded != isBounded) {
      renderScene?.markBvhStructureDirty();
    } else if (boundsChanged && item.frustumCulled) {
      renderScene?.markBvhBoundsDirty();
    }
    if (!subframe) {
      _worldTransformVersion = worldTransformVersion;
      _instanceRevision = instanceRevision;
      _geometryBoundsVersion = geometryBoundsVersion;
    }
  }

  /// Keeps this component's render item out of the render passes. Called
  /// by the scene pre-pass while the owning node is hidden.
  @internal
  void hideRenderItem({bool subframe = false}) {
    final item = _renderItem;
    if (item == null) return;
    if (item.visible && item.shadowStatic && item.castsShadows && !subframe) {
      node.internalRenderScene?.markStaticShadowDirty();
    }
    item.visible = false;
  }
}
