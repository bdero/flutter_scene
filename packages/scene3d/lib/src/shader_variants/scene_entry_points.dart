import 'package:meta/meta.dart' show RecordUse;
import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene3d/src/material/shader_features.dart';

/// The places an app turns a scene shader feature on.
///
/// The build reads which of these an app can reach, and leaves the features
/// behind the others out of the shaders it builds for that app.
@internal
abstract final class SceneEntryPoint {
  static const directionalLight = 'directional_light';
  static const pointLight = 'point_light';
  static const spotLight = 'spot_light';
  static const areaLight = 'area_light';
  static const hemisphereLight = 'hemisphere_light';
  static const ambientOcclusion = 'ambient_occlusion';
  static const globalIllumination = 'global_illumination';
  static const fog = 'fog';
  static const environmentSettings = 'environment_settings';
  static const reflectionProbe = 'reflection_probe';
  static const parallaxBox = 'parallax_box';
  static const debugViews = 'debug_views';

  static const List<String> values = [
    directionalLight,
    pointLight,
    spotLight,
    areaLight,
    hemisphereLight,
    ambientOcclusion,
    globalIllumination,
    fog,
    environmentSettings,
    reflectionProbe,
    parallaxBox,
    debugViews,
  ];
}

/// Tells the build that the caller, an entry point in [SceneEntryPoint], is
/// reachable in this app.
///
/// Does nothing at run time. Call it only from what an app calls to turn the
/// feature on, never from code the engine runs for every app or for content
/// read from a file, which would report the feature for apps that never use
/// it.
@RecordUse()
@internal
void markSceneEntryPoint(String entryPoint) {}

/// The shader features a scene may need when an app can reach [entryPoints].
///
/// Broad on purpose: a light an app constructs may or may not cast shadows,
/// and environment settings may switch any effect on.
// TODO(shader-variants-scene-features): add punctual lights, fog and the
// directional light here when they become shader features.
@internal
Set<ShaderFeature3D> sceneFeaturesReachableFrom(Iterable<String> entryPoints) {
  final features = <ShaderFeature3D>{};
  for (final entryPoint in entryPoints) {
    switch (entryPoint) {
      case SceneEntryPoint.directionalLight:
        // Its contact shadows ride the screen-space occlusion texture. Its
        // filter, its cascade overlap and the casters' tint are values, so any
        // may be in use.
        features
          ..add(ShaderFeature3D.shadows)
          ..add(ShaderFeature3D.ambientOcclusion)
          ..add(ShaderFeature3D.pcssShadows)
          ..add(ShaderFeature3D.varianceShadows)
          ..add(ShaderFeature3D.cascadeBlending)
          ..add(ShaderFeature3D.shadowTransmission)
          // A directional light past the first shades in the punctual loop.
          ..add(ShaderFeature3D.punctualLights);
      case SceneEntryPoint.pointLight:
        features
          ..add(ShaderFeature3D.punctualLights)
          ..add(ShaderFeature3D.shadows)
          ..add(ShaderFeature3D.pointShadows);
      case SceneEntryPoint.spotLight:
        features
          ..add(ShaderFeature3D.punctualLights)
          ..add(ShaderFeature3D.shadows)
          ..add(ShaderFeature3D.spotShadows);
      case SceneEntryPoint.areaLight:
        features
          ..add(ShaderFeature3D.punctualLights)
          ..add(ShaderFeature3D.rectAreaLights);
      case SceneEntryPoint.ambientOcclusion:
        features.add(ShaderFeature3D.ambientOcclusion);
      case SceneEntryPoint.globalIllumination:
        features.add(ShaderFeature3D.irradianceField);
      case SceneEntryPoint.environmentSettings:
        features
          ..add(ShaderFeature3D.ambientOcclusion)
          ..add(ShaderFeature3D.irradianceField)
          ..add(ShaderFeature3D.environmentBlending);
      case SceneEntryPoint.reflectionProbe:
        features
          ..add(ShaderFeature3D.environmentBlending)
          ..add(ShaderFeature3D.parallaxReflection);
      case SceneEntryPoint.parallaxBox:
        features.add(ShaderFeature3D.parallaxReflection);
      case SceneEntryPoint.debugViews:
        features.add(ShaderFeature3D.debugViews);
    }
  }
  return features;
}
