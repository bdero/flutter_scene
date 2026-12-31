import 'package:scene3d/src/geometry/primitives.dart';
import 'package:scene3d/src/light.dart';
import 'package:scene3d/src/material/shadow_catcher_material.dart';
import 'package:scene3d/src/mesh.dart';
import 'package:scene3d/src/node.dart';
import 'package:scene3d/src/scene.dart';
import 'package:vector_math/vector_math.dart' show Aabb3, Matrix4, Vector3;

import 'package:flutter_scene/src/widgets/model_viewer/model_framing.dart';

/// The size and placement of a viewer's ground shadow, every length a
/// multiple of the model's radius so a tiny model and a huge one shade alike.
// TODO(model-viewer): Tune the softness, intensity, bias and cascade count
// against renders of small, large, flat and tall models. The values scale
// the engine's defaults by the radius and have not been checked on a GPU.
class GroundShadowLayout {
  GroundShadowLayout(Aabb3 bounds, ModelFraming framing)
    : planeCenter = Vector3(
        framing.center.x,
        // A hair under the model, clear of faces lying on its bounds.
        bounds.min.y - framing.radius * 2e-3,
        framing.center.z,
      ),
      planeSize = framing.radius * 6.0,
      fadeStart = framing.radius * 1.5,
      fadeEnd = framing.radius * 3.0,
      catcherSoftness = framing.radius * 0.12,
      shadowMaxDistance = framing.maxDistance + framing.radius * 4.0,
      shadowBias = framing.radius * 0.02,
      shadowFadeRange = framing.radius;

  /// The direction the shadow light travels, steeply down so the shadow
  /// stays under the model.
  static final Vector3 lightDirection = Vector3(-0.35, -1.0, -0.3).normalized();

  /// The darkness of the shadow at its center.
  static const double intensity = 0.6;

  /// The center of the plane, level with the bottom of the bounds.
  final Vector3 planeCenter;

  /// The width and depth of the plane.
  final double planeSize;

  /// The radii between which the shadow fades to nothing, so the plane has
  /// no visible edge.
  final double fadeStart;
  final double fadeEnd;

  /// The penumbra radius of the shadow on the plane.
  final double catcherSoftness;

  /// How far from the eye the light's shadow reaches, past the farthest zoom.
  final double shadowMaxDistance;

  /// The light's depth and normal bias.
  final double shadowBias;

  /// The width of the fade at the shadow distance.
  final double shadowFadeRange;
}

/// A shadow catcher plane under the model and the light that casts onto it.
///
/// The light has no intensity, so it adds the shadow and leaves the model's
/// own shading to the environment.
class GroundShadow {
  GroundShadow(this.layout)
    : light = DirectionalLight(
        direction: GroundShadowLayout.lightDirection.clone(),
        intensity: 0.0,
        castsShadow: true,
        shadowCascadeCount: 2,
        shadowMaxDistance: layout.shadowMaxDistance,
        shadowDepthBias: layout.shadowBias,
        shadowNormalBias: layout.shadowBias,
        shadowFadeRange: layout.shadowFadeRange,
        shadowSoftness: layout.catcherSoftness * 0.5,
      ),
      plane = Node(name: 'ModelViewer ground shadow') {
    plane
      ..mesh = Mesh(
        PlaneGeometry(width: layout.planeSize, depth: layout.planeSize),
        ShadowCatcherMaterial(
          shadowIntensity: GroundShadowLayout.intensity,
          aoStrength: 0.0,
          softness: layout.catcherSoftness,
          fadeStart: layout.fadeStart,
          fadeEnd: layout.fadeEnd,
        ),
      )
      ..shadowCastingMode = ShadowCastingMode.off
      ..localTransform = Matrix4.translation(layout.planeCenter);
  }

  final GroundShadowLayout layout;
  final DirectionalLight light;
  final Node plane;

  DirectionalLight? _previousLight;

  void attach(Scene scene) {
    _previousLight = scene.directionalLight;
    scene.directionalLight = light;
    scene.add(plane);
  }

  void detach(Scene scene) {
    scene.remove(plane);
    if (identical(scene.directionalLight, light)) {
      scene.directionalLight = _previousLight;
    }
  }
}
