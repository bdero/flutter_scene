// Checks that picking a material's fragment shader by feature key gives the
// entry the twin-by-twin rules it replaced gave, for every draw state and for
// bundles built with and without the optional twins.

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart'
    show debugViewsEntrySuffix;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene3d/src/canvas/canvas_shader_features.dart';
import 'package:scene3d/src/generated_assets/lighting_features.dart';
import 'package:scene3d/src/light.dart'
    show
        DirectionalShadowFilter,
        debugDisableLeanLighting,
        frameLightingShaderFeatureBits,
        lightingShaderFeatureBits,
        lightingFeatureBitsOverride;
import 'package:scene3d/src/material/shader_features.dart';

/// One draw's state, as the rules read it.
final class _Draw {
  _Draw({
    required this.text,
    required this.cube,
    required this.shadowMap,
    required this.debugViews,
    required this.features,
    required this.parallaxBox,
    required this.compiledOut,
  });

  final bool text;
  final bool cube;
  final bool shadowMap;
  final bool debugViews;

  /// The frame's lighting features out of the five a frame decides.
  final Set<LightingFeature> features;
  final bool parallaxBox;
  final Set<LightingFeature> compiledOut;

  bool uses(LightingFeature feature) => features.contains(feature);

  @override
  String toString() =>
      'text=$text cube=$cube shadowMap=$shadowMap debug=$debugViews '
      'features=${[for (final f in features) f.key]} box=$parallaxBox '
      'compiledOut=${[for (final f in compiledOut) f.key]} '
      'bits=$lightingFeatureBitsOverride forceFull=$debugDisableLeanLighting';
}

const _frameFeatures = [
  LightingFeature.irradianceField,
  LightingFeature.rectAreaLights,
  LightingFeature.environmentBlending,
  LightingFeature.ambientOcclusion,
  LightingFeature.pointShadows,
];

Iterable<_Draw> _draws() sync* {
  const featureSets = <Set<LightingFeature>>[
    {},
    {LightingFeature.irradianceField},
    {LightingFeature.rectAreaLights},
    {LightingFeature.environmentBlending},
    {LightingFeature.ambientOcclusion},
    {LightingFeature.pointShadows},
    {LightingFeature.cascadeBlending},
    {LightingFeature.ambientOcclusion, LightingFeature.pointShadows},
  ];
  const compiledOutSets = <Set<LightingFeature>>[
    {},
    {LightingFeature.ambientOcclusion},
    {LightingFeature.parallaxReflection},
    {
      LightingFeature.irradianceField,
      LightingFeature.rectAreaLights,
      LightingFeature.environmentBlending,
      LightingFeature.parallaxReflection,
      LightingFeature.ambientOcclusion,
      LightingFeature.pointShadows,
      LightingFeature.cascadeBlending,
    },
  ];
  for (final text in [false, true]) {
    for (final cube in [false, true]) {
      for (final shadowMap in [false, true]) {
        for (final debugViews in [false, true]) {
          for (final features in featureSets) {
            for (final parallaxBox in [false, true]) {
              for (final compiledOut in compiledOutSets) {
                yield _Draw(
                  text: text,
                  cube: cube,
                  shadowMap: shadowMap,
                  debugViews: debugViews,
                  features: features,
                  parallaxBox: parallaxBox,
                  compiledOut: compiledOut,
                );
              }
            }
          }
        }
      }
    }
  }
}

/// Whether the rules before the key allowed a draw the lean entries.
bool _oldAllowsLean(_Draw draw) {
  bool on(LightingFeature feature) =>
      draw.uses(feature) && !draw.compiledOut.contains(feature);
  // A part of shadow sampling, so a draw with no atlas blends no cascades, and
  // no warm-up override speaks for it.
  if (draw.shadowMap && on(LightingFeature.cascadeBlending)) return false;
  final override = lightingFeatureBitsOverride;
  if (override != null) return override == 0;
  if (debugDisableLeanLighting) return false;
  if (_frameFeatures.any(on)) return false;
  return !draw.parallaxBox ||
      draw.compiledOut.contains(LightingFeature.parallaxReflection);
}

/// The entry the rules before the key picked for a material on the engine's
/// lit entries named [prefix], out of the entries [has] says the bundle
/// holds.
String _oldStandard(String prefix, _Draw draw, bool Function(String) has) {
  String? existing(String name) => has(name) ? name : null;
  final cubeName = existing('${prefix}CubeFragment');
  final noShadowName = existing('${prefix}NoShadowFragment');
  final noShadowCubeName = existing('${prefix}NoShadowCubeFragment');
  final cube = draw.cube && cubeName != null;
  final noShadow =
      !draw.shadowMap && (cube ? noShadowCubeName : noShadowName) != null;
  final leanAvailable =
      has('${prefix}LeanFragment') &&
      has('${prefix}LeanCubeFragment') &&
      has('${prefix}LeanNoShadowFragment') &&
      has('${prefix}LeanNoShadowCubeFragment');
  final String name;
  if (draw.text) {
    name = cube
        ? (noShadow
              ? 'StandardTextNoShadowCubeFragment'
              : 'StandardTextCubeFragment')
        : (noShadow ? 'StandardTextNoShadowFragment' : 'StandardTextFragment');
  } else if (leanAvailable && _oldAllowsLean(draw)) {
    name = cube
        ? (noShadow
              ? '${prefix}LeanNoShadowCubeFragment'
              : '${prefix}LeanCubeFragment')
        : (noShadow
              ? '${prefix}LeanNoShadowFragment'
              : '${prefix}LeanFragment');
  } else if (cube) {
    name = noShadow ? noShadowCubeName! : cubeName;
  } else {
    name = noShadow ? noShadowName! : '${prefix}Fragment';
  }
  final twin = '$name$debugViewsEntrySuffix';
  return draw.debugViews && has(twin) ? twin : name;
}

int _lightingBits(_Draw draw) => lightingShaderFeatureBits(
  frame: frameLightingShaderFeatureBits(
    irradianceField: draw.uses(LightingFeature.irradianceField),
    rectAreaLightCount: draw.uses(LightingFeature.rectAreaLights) ? 2 : 0,
    environmentBlending: draw.uses(LightingFeature.environmentBlending),
    ambientOcclusion: draw.uses(LightingFeature.ambientOcclusion),
    pointShadowTileCount: draw.uses(LightingFeature.pointShadows) ? 6 : 0,
    cascadeBlending: draw.uses(LightingFeature.cascadeBlending),
    compiledOut: draw.compiledOut,
  ),
  parallaxBox: draw.parallaxBox,
  compiledOut: draw.compiledOut,
);

String _resolve(ShaderVariantSet set, _Draw draw, {int material = 0}) => set
    .resolveLanes(
      neededShaderFeatureBits(
        material: material,
        shadows: draw.shadowMap,
        radianceCube: draw.cube,
        debugViews: draw.debugViews,
        text: draw.text && set.relevant.has(ShaderFeature3D.text),
        lighting: _lightingBits(draw),
      ),
      0,
    )
    .name;

/// The variants of [all] a bundle holding the entries [has] accepts carries.
ShaderVariantSet _available(
  List<ShaderVariant> all,
  bool Function(String) has,
) => ShaderVariantSet(shaderFeatures3D, [
  for (final variant in all)
    if (has(variant.name)) ShaderVariant(variant.name, variant.features),
]);

/// Runs [body] under each way the lean tier can be forced, and unforced.
void _underEachOverride(void Function() body) {
  addTearDown(() {
    lightingFeatureBitsOverride = null;
    debugDisableLeanLighting = false;
  });
  for (final tier in [null, 0, leanLightingFeatureBits]) {
    for (final forceFull in [false, true]) {
      lightingFeatureBitsOverride = tier;
      debugDisableLeanLighting = forceFull;
      body();
    }
  }
  lightingFeatureBitsOverride = null;
  debugDisableLeanLighting = false;
}

void main() {
  const families = {
    'Standard': null,
    'StandardLightmap': ShaderFeature3D.lightmap,
    'StandardParallax': ShaderFeature3D.parallaxOcclusion,
  };

  // What a build can leave out of a bundle.
  final bundles = <String, bool Function(String)>{
    'every twin': (_) => true,
    'no debug view twins': (name) => !name.endsWith(debugViewsEntrySuffix),
    'no lean twins': (name) => !name.contains('Lean'),
    'no lean or debug view twins': (name) =>
        !name.contains('Lean') && !name.endsWith(debugViewsEntrySuffix),
  };

  for (final MapEntry(key: prefix, value: feature) in families.entries) {
    for (final MapEntry(key: bundle, value: has) in bundles.entries) {
      test('$prefix entries, $bundle', () {
        final material = feature?.bit ?? 0;
        final set = _available(
          withDebugViewTwins(standardFragmentVariants(prefix, material)),
          has,
        );
        var checked = 0;
        _underEachOverride(() {
          for (final draw in _draws()) {
            expect(
              _resolve(set, draw, material: material),
              _oldStandard(prefix, draw, has),
              reason: '$draw',
            );
            checked++;
          }
        });
        expect(checked, greaterThan(5000));
      });
    }
  }

  test('every standard variant is a valid, distinct key', () {
    for (final MapEntry(key: prefix, value: feature) in families.entries) {
      final variants = withDebugViewTwins(
        standardFragmentVariants(prefix, feature?.bit ?? 0),
      );
      // Throws on a repeated or invalid key.
      final set = ShaderVariantSet(shaderFeatures3D, variants);
      expect(set.variants, hasLength(24));
      expect({for (final variant in set.variants) variant.name}, hasLength(24));
    }
  });

  group('a material with its own shaders', () {
    // The slots a `.fmat` material fills, by the features each carries.
    final shadows = ShaderFeature3D.shadows.bit;
    final cube = ShaderFeature3D.radianceCube.bit;
    final text = ShaderFeature3D.text.bit;
    final slots = <String, int>{
      'main': 0,
      'shadow': shadows,
      'cube': cube,
      'cubeShadow': cube | shadows,
      'text': text,
      'textShadow': text | shadows,
      'textCube': text | cube,
      'textCubeShadow': text | cube | shadows,
    };

    // The rules before the key, over the slots a material filled.
    String old(_Draw draw, Set<String> filled) {
      String? slot(String name) => filled.contains(name) ? name : null;
      final usesCube = draw.cube && filled.contains('cube');
      if (draw.text && filled.contains('text')) {
        if (usesCube) {
          return draw.shadowMap
              ? (slot('textCubeShadow') ?? 'textCube')
              : 'textCube';
        }
        return draw.shadowMap ? (slot('textShadow') ?? 'text') : 'text';
      }
      if (usesCube) {
        return draw.shadowMap ? (slot('cubeShadow') ?? 'cube') : 'cube';
      }
      return draw.shadowMap ? (slot('shadow') ?? 'main') : 'main';
    }

    // Every combination of filled slots the loaders produce: a cube twin of
    // text whenever both exist, and shadow twins only beside their base.
    Iterable<Set<String>> fills() sync* {
      for (final hasShadow in [false, true]) {
        for (final hasCube in [false, true]) {
          for (final hasCubeShadow in [false, true]) {
            for (final hasText in [false, true]) {
              for (final hasTextShadow in [false, true]) {
                for (final hasTextCubeShadow in [false, true]) {
                  if (hasCubeShadow && !hasCube) continue;
                  if (hasTextShadow && !hasText) continue;
                  if (hasTextCubeShadow && !(hasText && hasCube)) continue;
                  yield {
                    'main',
                    if (hasShadow) 'shadow',
                    if (hasCube) 'cube',
                    if (hasCubeShadow) 'cubeShadow',
                    if (hasText) 'text',
                    if (hasTextShadow) 'textShadow',
                    if (hasText && hasCube) 'textCube',
                    if (hasTextCubeShadow) 'textCubeShadow',
                  };
                }
              }
            }
          }
        }
      }
    }

    test('draws with the slot the old rules picked', () {
      var checked = 0;
      for (final filled in fills()) {
        final set = ShaderVariantSet(shaderFeatures3D, [
          for (final name in filled)
            ShaderVariant(name, ShaderKey.lanes(slots[name]!, 0)),
        ]);
        for (final draw in _draws()) {
          expect(_resolve(set, draw), old(draw, filled), reason: '$draw');
          checked++;
        }
      }
      expect(checked, greaterThan(5000));
    });
  });

  test('an entry with no twins serves every draw', () {
    final set = ShaderVariantSet(shaderFeatures3D, [
      ShaderVariant('UnlitFragment', ShaderKey.empty),
      ShaderVariant(
        'UnlitTextFragment',
        ShaderKey.of(const [ShaderFeature3D.text]),
      ),
    ]);
    for (final draw in _draws()) {
      expect(
        _resolve(set, draw),
        draw.text ? 'UnlitTextFragment' : 'UnlitFragment',
        reason: '$draw',
      );
    }
  });

  test('the canvas quad shader is picked by output space and cutout', () {
    final set = ShaderVariantSet(
      canvasShaderFeatures,
      canvasQuadColorVariants(),
    );
    String pick({required bool sceneReferred, required bool cutout}) => set
        .resolveLanes(
          (sceneReferred ? CanvasShaderFeature.sceneReferred.bit : 0) |
              (cutout ? CanvasShaderFeature.cutout.bit : 0),
          0,
        )
        .name;
    expect(pick(sceneReferred: false, cutout: false), 'CanvasQuadFragment');
    expect(pick(sceneReferred: true, cutout: false), 'CanvasQuadSceneFragment');
    expect(
      pick(sceneReferred: false, cutout: true),
      'CanvasQuadCutoutFragment',
    );
    expect(
      pick(sceneReferred: true, cutout: true),
      'CanvasQuadSceneCutoutFragment',
    );
  });
  test('a frame needs a part of shadow sampling only while it samples the '
      'atlas for it', () {
    int frame({
      int spots = 0,
      DirectionalShadowFilter? filter,
      bool tint = false,
      bool blending = false,
      Set<LightingFeature> off = const {},
    }) => frameLightingShaderFeatureBits(
      irradianceField: false,
      rectAreaLightCount: 0,
      environmentBlending: false,
      ambientOcclusion: false,
      pointShadowTileCount: 0,
      spotShadowCount: spots,
      sunFilter: filter,
      coloredShadowTransmission: tint,
      cascadeBlending: blending,
      compiledOut: off,
    );
    final spot = ShaderFeature3D.spotShadows.bit;
    final pcss = ShaderFeature3D.pcssShadows.bit;
    expect(frame(), 0);
    expect(frame(spots: 2), spot);
    // The filters every variant that samples the atlas has.
    for (final filter in [
      DirectionalShadowFilter.rotatedPoisson,
      DirectionalShadowFilter.fixedPcf,
      DirectionalShadowFilter.bilinearPcf,
    ]) {
      expect(frame(filter: filter), 0, reason: filter.name);
    }
    expect(frame(filter: DirectionalShadowFilter.pcss), pcss);
    expect(
      frame(filter: DirectionalShadowFilter.vsm),
      ShaderFeature3D.varianceShadows.bit,
    );
    expect(frame(tint: true), ShaderFeature3D.shadowTransmission.bit);
    expect(frame(blending: true), ShaderFeature3D.cascadeBlending.bit);
    // A light in the punctual data, shadowed or not.
    expect(
      frameLightingShaderFeatureBits(
        irradianceField: false,
        rectAreaLightCount: 0,
        environmentBlending: false,
        ambientOcclusion: false,
        pointShadowTileCount: 0,
        punctualLightCount: 3,
      ),
      ShaderFeature3D.punctualLights.bit,
    );
    // Compiled out of every variant, so none is asked for it.
    expect(frame(spots: 2, off: {LightingFeature.spotShadows}), 0);

    int need({required bool shadows}) => neededShaderFeatureBits(
      material: 0,
      shadows: shadows,
      radianceCube: false,
      debugViews: false,
      text: false,
      lighting: frame(spots: 2, filter: DirectionalShadowFilter.pcss),
    );
    expect(need(shadows: true), ShaderFeature3D.shadows.bit | spot | pcss);
    // A draw with no atlas bound runs none of its sampling.
    expect(need(shadows: false), 0);

    // Every generic variant that samples the atlas has every part, but for a
    // lean one, which blends no cascades, and one that does not has none. All
    // of them loop over the punctual lights.
    for (final variant in standardFragmentVariants('Standard', 0)) {
      final bits = variant.features.lane0;
      expect(
        variant.features.has(ShaderFeature3D.punctualLights),
        isTrue,
        reason: variant.name,
      );
      expect(
        bits & shadowPathFeatureBits,
        variant.features.has(ShaderFeature3D.shadows)
            ? shadowPathFeatureBits &
                  (variant.name.contains('Lean')
                      ? ~ShaderFeature3D.cascadeBlending.bit
                      : -1)
            : 0,
        reason: variant.name,
      );
    }
  });
}
