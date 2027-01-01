import 'package:meta/meta.dart' show RecordUse;
import 'package:scene_core/src/base/foundation.dart' show internal;
import 'package:scene3d/src/material/shader_features.dart';

/// A lighting feature a scene can turn on, for [SceneFeatures.define].
///
/// The names are the ones the `lighting_features` hook user-define takes,
/// and [shadows] for any light that casts.
/// {@category Rendering}
extension type const SceneFeature._(String name) implements Object {
  /// A point, spot or area light, or a directional light beyond the scene's
  /// first. [rectAreaLights], [pointShadows] and [spotShadows] each include
  /// it.
  static const punctualLights = SceneFeature._('punctualLights');

  /// A light that casts shadows. [pointShadows], [spotShadows],
  /// [pcssShadows], [varianceShadows], [shadowTransmission] and
  /// [cascadeBlending] each include it.
  static const shadows = SceneFeature._('shadows');

  /// A point light that casts shadows.
  static const pointShadows = SceneFeature._('pointShadows');

  /// A spot light that casts shadows.
  static const spotShadows = SceneFeature._('spotShadows');

  /// A directional light filtered with `DirectionalShadowFilter.pcss`.
  static const pcssShadows = SceneFeature._('pcssShadows');

  /// A directional light filtered with `DirectionalShadowFilter.vsm`.
  static const varianceShadows = SceneFeature._('varianceShadows');

  /// Colored shadows from translucent casters with a
  /// `shadowTransmissionColor`.
  static const shadowTransmission = SceneFeature._('shadowTransmission');

  /// A directional light with a `cascadeOverlap` above zero.
  static const cascadeBlending = SceneFeature._('cascadeBlending');

  /// Screen-space ambient occlusion, bounce light, or a directional light's
  /// contact shadows.
  static const ambientOcclusion = SceneFeature._('ambientOcclusion');

  /// Global illumination from an irradiance field.
  static const irradianceField = SceneFeature._('irradianceField');

  /// Rect and tube area lights.
  static const rectAreaLights = SceneFeature._('rectAreaLights');

  /// Two environments cross-faded, as between reflection probes.
  static const environmentBlending = SceneFeature._('environmentBlending');

  /// An environment or reflection probe with a parallax box.
  static const parallaxReflection = SceneFeature._('parallaxReflection');
}

/// The lighting features an app's scenes turn on, declared so the build can
/// compile lit shaders with exactly those.
///
/// With `shader_variants: exact`, the build works out which features an app
/// can reach from the lights and effects its code constructs. That is broad
/// where a feature is a value, not a call: any directional light could use
/// any shadow filter. A declaration says what the app does use, and the
/// build makes a shader variant for each declared set in place of the one it
/// would have inferred.
///
/// ```dart
/// final outdoors = SceneFeatures.define(const {
///   SceneFeature.shadows,
///   SceneFeature.ambientOcclusion,
/// });
///
/// scene.features = outdoors;
/// ```
///
/// Write the set as a `const` literal and keep the result in a top-level or
/// static `final` that a scene is given, so the build can read it. Declare
/// one for each kind of scene the app shows. A frame that uses a feature its
/// scene did not declare still draws correctly, with a broader shader, and a
/// debug build says so.
/// {@category Rendering}
final class SceneFeatures {
  SceneFeatures._(this.features);

  /// Declares [features] as one set of lighting features the app's scenes
  /// draw with. Assign the result to `Scene.features`.
  @RecordUse()
  static SceneFeatures define(Set<SceneFeature> features) =>
      SceneFeatures._(Set.unmodifiable(features));

  /// The declared features.
  final Set<SceneFeature> features;

  /// The first-lane [ShaderFeature3D] bits a frame of a scene with these
  /// features may need.
  @internal
  late final int bits = sceneFeatureBits([
    for (final feature in features) feature.name,
  ]);

  @override
  String toString() =>
      'SceneFeatures(${[for (final f in features) f.name].join(', ')})';
}

/// The first-lane [ShaderFeature3D] bits of the scene features [names], as
/// [SceneFeature] spells them. A feature that is a kind of shadow includes
/// [ShaderFeature3D.shadows]. A name this build does not know is skipped.
@internal
int sceneFeatureBits(Iterable<String> names) {
  var bits = 0;
  for (final name in names) {
    for (final feature in ShaderFeature3D.values) {
      if (feature.name == name) bits |= feature.bit;
    }
  }
  final casting = shadowPathFeatureBits | ShaderFeature3D.pointShadows.bit;
  if (bits & casting != 0) bits |= ShaderFeature3D.shadows.bit;
  // These run inside the loop over the punctual lights.
  final punctual =
      ShaderFeature3D.rectAreaLights.bit |
      ShaderFeature3D.pointShadows.bit |
      ShaderFeature3D.spotShadows.bit;
  if (bits & punctual != 0) bits |= ShaderFeature3D.punctualLights.bit;
  // What an app declares is lighting. The rest of a key is not its to say.
  return bits & (lightingFeatureBitsMask | ShaderFeature3D.shadows.bit);
}
