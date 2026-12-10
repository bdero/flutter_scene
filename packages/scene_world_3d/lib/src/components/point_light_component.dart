import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/light.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';

/// An engine [Component] that places a [PointLight] in the scene.
///
/// While the owning node is part of a live scene, the component registers its
/// light with the scene's render layer so the renderer can find it, and
/// unregisters it when the node leaves the scene.
///
/// The light's world position is the owning node's world-space translation,
/// so moving the node moves the light.
/// {@category Scene graph}
class PointLightComponent extends Component {
  /// Creates a component that lights the scene with [light].
  PointLightComponent(this.light) {
    markSceneEntryPoint(SceneEntryPoint.pointLight);
  }

  /// The unnamed constructor for content the engine reads from a file or
  /// copies, which does not tell the build the app turns this on.
  @internal
  PointLightComponent.unmarked(this.light);

  /// The light this component contributes.
  PointLight light;

  @override
  void onMount() {
    node.internalRenderScene?.addPointLight(this);
  }

  @override
  void onUnmount() {
    // Guard on attachment, not mount state: Component.unmount clears the
    // mounted flag before invoking onUnmount, and the owning node's render
    // scene is still reachable during teardown (mirrors MeshComponent).
    if (isAttached) {
      node.internalRenderScene?.removePointLight(this);
    }
  }

  /// The light's world-space position: the owning node's world-space
  /// translation.
  Vector3 get worldPosition => node.globalTransform.getTranslation();

  /// Clones carry the light, sharing the light object like other clone
  /// payloads (geometry, materials).
  @override
  Component? cloneFor(Node cloneOwner) => PointLightComponent.unmarked(light);
}
