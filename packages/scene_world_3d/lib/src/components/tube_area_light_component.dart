import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/light.dart';
import 'package:scene_world_3d/src/node.dart';

/// Places a [TubeAreaLight] in the scene, centered at the owning node's world
/// translation and extending along the node's local X axis.
/// {@category Scene graph}
class TubeAreaLightComponent extends Component {
  /// Creates a component that lights the scene with [light].
  TubeAreaLightComponent(this.light);

  /// The tube area light this component contributes.
  TubeAreaLight light;

  @override
  void onMount() {
    node.internalRenderScene?.addTubeAreaLight(this);
  }

  @override
  void onUnmount() {
    if (isAttached) {
      node.internalRenderScene?.removeTubeAreaLight(this);
    }
  }

  /// Tube midpoint in world space.
  Vector3 get worldPosition => node.globalTransform.getTranslation();

  /// Unit world-space axis along the tube (rotated local +X).
  Vector3 get worldAxis =>
      (node.globalTransform.getRotation() * Vector3(1, 0, 0))..normalize();

  /// First endpoint of the tube segment in world space.
  Vector3 get worldStart => worldPosition - worldAxis * (light.length * 0.5);

  /// Second endpoint of the tube segment in world space.
  Vector3 get worldEnd => worldPosition + worldAxis * (light.length * 0.5);

  @override
  Component? cloneFor(Node cloneOwner) => TubeAreaLightComponent(light);
}
