// Covers how the sun's shadow sampling reacts to features compiled out of the
// lit shaders: a compiled-out filter falls back to the default one, and
// colored shadow transmission turns off without its shader path.

import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_world_3d/src/light.dart'
    show
        DirectionalShadowFilter,
        effectiveDirectionalShadowCascadeCount,
        effectiveDirectionalShadowFilter,
        usesColoredShadowTransmission;
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('every filter draws as itself when nothing is compiled out', () {
    for (final filter in DirectionalShadowFilter.values) {
      expect(effectiveDirectionalShadowFilter(filter, const {}), filter);
    }
  });

  test('a compiled-out filter falls back to the default filter', () {
    expect(
      effectiveDirectionalShadowFilter(DirectionalShadowFilter.pcss, {
        LightingFeature.pcssShadows,
      }),
      DirectionalShadowFilter.rotatedPoisson,
    );
    expect(
      effectiveDirectionalShadowFilter(DirectionalShadowFilter.vsm, {
        LightingFeature.varianceShadows,
      }),
      DirectionalShadowFilter.rotatedPoisson,
    );
    // The other filters keep their sampling.
    for (final filter in [
      DirectionalShadowFilter.rotatedPoisson,
      DirectionalShadowFilter.fixedPcf,
      DirectionalShadowFilter.bilinearPcf,
    ]) {
      expect(
        effectiveDirectionalShadowFilter(filter, {
          LightingFeature.pcssShadows,
          LightingFeature.varianceShadows,
        }),
        filter,
      );
    }
  });

  test('only the bilinear PCF kernel falls back without bilinear_shadows', () {
    for (final filter in DirectionalShadowFilter.values) {
      expect(
        effectiveDirectionalShadowFilter(filter, {
          LightingFeature.bilinearShadows,
        }),
        filter == DirectionalShadowFilter.bilinearPcf
            ? DirectionalShadowFilter.rotatedPoisson
            : filter,
      );
    }
  });

  test('the cascade count is clamped, and one without cascade selection', () {
    for (final (asked, drawn) in [(0, 1), (1, 1), (3, 3), (4, 4), (9, 4)]) {
      expect(effectiveDirectionalShadowCascadeCount(asked, const {}), drawn);
      expect(
        effectiveDirectionalShadowCascadeCount(asked, {
          LightingFeature.shadowCascades,
        }),
        1,
      );
    }
  });

  test('colored transmission needs colored casters, a non-VSM filter and '
      'its shader path', () {
    bool uses({
      bool casters = true,
      DirectionalShadowFilter filter = DirectionalShadowFilter.bilinearPcf,
      Set<LightingFeature> compiledOut = const {},
    }) => usesColoredShadowTransmission(
      hasColoredCasters: casters,
      filter: filter,
      compiledOut: compiledOut,
    );
    expect(uses(), isTrue);
    expect(uses(casters: false), isFalse);
    expect(uses(filter: DirectionalShadowFilter.vsm), isFalse);
    expect(uses(compiledOut: {LightingFeature.shadowTransmission}), isFalse);
    // VSM compiled out falls back to a filter that carries transmission.
    expect(
      uses(
        filter: DirectionalShadowFilter.vsm,
        compiledOut: {LightingFeature.varianceShadows},
      ),
      isTrue,
    );
  });
}
