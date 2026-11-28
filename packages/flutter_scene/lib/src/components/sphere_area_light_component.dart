import 'package:vector_math/vector_math.dart';

import 'package:flutter_scene/src/components/component.dart';
import 'package:flutter_scene/src/light.dart';
import 'package:flutter_scene/src/node.dart';

/// Places a [SphereAreaLight] at the owning node's world translation.
/// {@category Scene graph}
class SphereAreaLightComponent extends Component {
  /// Creates a component that lights the scene with [light].
  SphereAreaLightComponent(this.light);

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
  Component? cloneFor(Node cloneOwner) => SphereAreaLightComponent(light);
}
