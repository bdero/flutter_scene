import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_feature.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';

void main() {
  test('every scene shader feature an app can turn on has an entry point', () {
    final reachable = sceneFeaturesReachableFrom(SceneEntryPoint.values);
    for (final feature in ShaderFeature3D.values) {
      if (feature.group != ShaderFeatureGroup.scene) continue;
      // The backend picks the radiance layout, not the app.
      if (feature == ShaderFeature3D.radianceCube) continue;
      expect(reachable, contains(feature), reason: feature.name);
    }
  });

  test('an entry point reaches only what it can turn on', () {
    expect(sceneFeaturesReachableFrom(const []), isEmpty);
    // Each shades in the loop over the punctual lights.
    expect(sceneFeaturesReachableFrom(const [SceneEntryPoint.spotLight]), {
      ShaderFeature3D.punctualLights,
      ShaderFeature3D.shadows,
      ShaderFeature3D.spotShadows,
    });
    // A point light casts through its own tiles, with no spot or sun path.
    expect(sceneFeaturesReachableFrom(const [SceneEntryPoint.pointLight]), {
      ShaderFeature3D.punctualLights,
      ShaderFeature3D.shadows,
      ShaderFeature3D.pointShadows,
    });
    expect(sceneFeaturesReachableFrom(const [SceneEntryPoint.areaLight]), {
      ShaderFeature3D.punctualLights,
      ShaderFeature3D.rectAreaLights,
    });
    // An effect with no light reaches no loop.
    expect(
      sceneFeaturesReachableFrom(const [SceneEntryPoint.ambientOcclusion]),
      {ShaderFeature3D.ambientOcclusion},
    );
    // Entry points with no shader feature yet, and names from a newer build.
    expect(
      sceneFeaturesReachableFrom(const [
        SceneEntryPoint.fog,
        SceneEntryPoint.hemisphereLight,
        'not_an_entry_point',
      ]),
      isEmpty,
    );
  });

  test('settings the engine applies itself still switch the effects', () {
    final settings = AmbientOcclusionSettings()..setEnabledUnmarked(true);
    expect(settings.enabled, isTrue);
    settings.enabled = false;
    expect(settings.enabled, isFalse);
    expect((Fog()..setEnabledUnmarked(true)).enabled, isTrue);
    expect(
      (GlobalIlluminationSettings()..setEnabledUnmarked(true)).enabled,
      isTrue,
    );
  });

  test('unlit and shadow catcher materials draw with their standard '
      'definition unless given one', () {
    expect(UnlitMaterial().definition, same(UnlitMaterial.standard));
    expect(UnlitMaterial.standard.source, UnlitMaterial.source);
    expect(UnlitMaterial.standard.features, isEmpty);
    expect(
      () => UnlitMaterial(
        definition: FmatMaterial.define(
          const FmatSource<UnlitFeature>('shaders/other.fmat'),
        ),
      ),
      throwsArgumentError,
    );
    expect(
      ShadowCatcherMaterial().definition,
      same(ShadowCatcherMaterial.standard),
    );
    expect(
      () => ShadowCatcherMaterial(
        definition: FmatMaterial.define(
          const FmatSource<ShadowCatcherFeature>('shaders/other.fmat'),
        ),
      ),
      throwsArgumentError,
    );
  });
}
