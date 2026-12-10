import 'package:scene_core/src/base/foundation.dart';
import 'package:vector_math/vector_math.dart';

import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/light.dart';
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';

/// A [Component] that places a [HemisphereLight] in the scene graph.
///
/// The owning node's world `+Y` axis aims the sky hemisphere unless
/// [useLightDirection] is true, in which case [light]'s own `direction` is
/// used directly.
/// {@category Lighting and environment}
class HemisphereLightComponent extends Component {
  /// Creates a hemisphere light component wrapping [light].
  HemisphereLightComponent(this.light, {this.useLightDirection = false}) {
    markSceneEntryPoint(SceneEntryPoint.hemisphereLight);
  }

  /// The hemisphere light settings.
  final HemisphereLight light;

  /// When true, uses [HemisphereLight.direction] instead of the node's world
  /// `+Y` axis.
  bool useLightDirection;

  /// Skyward axis in world space.
  @internal
  Vector3 get worldDirection {
    if (useLightDirection || !isAttached) {
      return light.direction.length2 > 1e-12
          ? light.direction.normalized()
          : Vector3(0.0, 1.0, 0.0);
    }
    final m = node.globalTransform.storage;
    final up = Vector3(m[4], m[5], m[6]);
    return up.length2 > 1e-12 ? up.normalized() : Vector3(0.0, 1.0, 0.0);
  }

  @override
  void onMount() {
    node.internalRenderScene?.addHemisphereLightComponent(this);
  }

  @override
  void onUnmount() {
    if (isAttached) {
      node.internalRenderScene?.removeHemisphereLightComponent(this);
    }
  }
}
