// Covers when a frame may draw with the lean lit entries: only while every
// feature they compile out is off, and never under the debug override.

import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_world_3d/src/light.dart'
    show
        debugDisableLeanLighting,
        leanLightingAllowed,
        lightingFeatureBitsOverride;
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:flutter_test/flutter_test.dart';

bool _allowed({
  bool irradianceField = false,
  int rectAreaLightCount = 0,
  bool environmentBlending = false,
  bool ambientOcclusion = false,
  int pointShadowTileCount = 0,
  Set<LightingFeature> compiledOut = const {},
}) => leanLightingAllowed(
  irradianceField: irradianceField,
  rectAreaLightCount: rectAreaLightCount,
  environmentBlending: environmentBlending,
  ambientOcclusion: ambientOcclusion,
  pointShadowTileCount: pointShadowTileCount,
  compiledOut: compiledOut,
);

void main() {
  test('a frame with none of the compiled-out features allows lean', () {
    expect(_allowed(), isTrue);
  });

  test('each compiled-out feature blocks lean', () {
    expect(_allowed(irradianceField: true), isFalse);
    expect(_allowed(rectAreaLightCount: 1), isFalse);
    expect(_allowed(environmentBlending: true), isFalse);
    expect(_allowed(ambientOcclusion: true), isFalse);
    expect(_allowed(pointShadowTileCount: 2), isFalse);
  });

  test('a feature compiled out of the full entries no longer blocks lean', () {
    expect(
      _allowed(
        irradianceField: true,
        compiledOut: {LightingFeature.irradianceField},
      ),
      isTrue,
    );
    expect(
      _allowed(
        irradianceField: true,
        ambientOcclusion: true,
        compiledOut: {LightingFeature.irradianceField},
      ),
      isFalse,
    );
  });

  test('the debug override forces the full entries', () {
    debugDisableLeanLighting = true;
    addTearDown(() => debugDisableLeanLighting = false);
    expect(_allowed(), isFalse);
  });

  test('a warm-up override forces a lighting feature set', () {
    addTearDown(() => lightingFeatureBitsOverride = null);
    lightingFeatureBitsOverride = 0;
    expect(_allowed(ambientOcclusion: true), isTrue);
    lightingFeatureBitsOverride = leanLightingFeatureBits;
    expect(_allowed(), isFalse);
    lightingFeatureBitsOverride = ShaderFeature3D.ambientOcclusion.bit;
    expect(_allowed(), isFalse);
  });
}
