import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/light.dart';
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';

/// Places a [SphereAreaLight] at the owning node's world translation.
/// {@category Scene graph}
class SphereAreaLightComponent extends Component {
  /// Creates a component that lights the scene with [light].
  SphereAreaLightComponent(this.light) {
    markSceneEntryPoint(SceneEntryPoint.areaLight);
  }

  /// The unnamed constructor for content the engine reads from a file or
  /// copies, which does not tell the build the app turns this on.
  @internal
  SphereAreaLightComponent.unmarked(this.light);

  /// The spherical area light this component contributes.
  SphereAreaLight light;

  @override
  void onMount() {
    node.internalRenderScene?.addSphereAreaLight(this);
  }

  @override
  void onUnmount() {
    if (isAttached) {
      node.internalRenderScene?.removeSphereAreaLight(this);
    }
  }

  /// Sphere center in world space.
  Vector3 get worldPosition => node.globalTransform.getTranslation();

  @override
  Component? cloneFor(Node cloneOwner) =>
      SphereAreaLightComponent.unmarked(light);
}
