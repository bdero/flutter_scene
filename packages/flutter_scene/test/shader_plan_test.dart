import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_key.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/lighting_features.dart';
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene3d/src/material/fragment_variants.dart'
    show isGenericVariantFallback;
// ignore: implementation_imports
import 'package:scene3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene3d/src/scene_features.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/engine_sources.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/shader_plan.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/variant_index.dart';

RecordedCall _define(Object? source, {Object? features = const <String>[]}) =>
    RecordedCall(
      library: 'package:scene3d/src/material/fmat_material.dart',
      scope: 'FmatMaterial',
      name: 'define',
      positional: [source],
      named: {'features': features},
    );

RecordedCall _entry(Object? entryPoint) => RecordedCall(
  library: 'package:scene3d/src/shader_variants/scene_entry_points.dart',
  scope: null,
  name: 'markSceneEntryPoint',
  positional: [entryPoint],
  named: const {},
);

RecordedCall _load(String? scope, String name, Object? path) => RecordedCall(
  library: 'package:scene3d/src/node.dart',
  scope: scope,
  name: name,
  positional: [path],
  named: const {},
);

RecordedCall _declare(Object? features) => RecordedCall(
  library: 'package:scene3d/src/scene_features.dart',
  scope: 'SceneFeatures',
  name: 'define',
  positional: [features],
  named: const {},
);

final _standard = _define(
  physicallyBasedSourcePath,
  features: const ['normal_map'],
);

void main() {
  test('the engine sources the plan names are the materials own', () {
    expect(PhysicallyBasedMaterial.source.path, physicallyBasedSourcePath);
    expect(UnlitMaterial.source.path, unlitSourcePath);
    expect(ShadowCatcherMaterial.source.path, shadowCatcherSourcePath);
    // The plan spells these feature names itself.
    expect(PhysicallyBasedFeature.lightmap.name, 'lightmap');
    expect(PhysicallyBasedFeature.parallaxOcclusion.name, 'parallax_occlusion');
    expect(
      [for (final f in PhysicallyBasedFeature.values) f.name],
      [
        'normal_map',
        'specular_map',
        'clearcoat',
        'sheen',
        'transmission',
        'diffuse_transmission',
        'iridescence',
        'anisotropy',
        'lightmap',
        'parallax_occlusion',
        'triplanar',
      ],
    );
  });

  test('an app with no light gets the lean shader without the loop over '
      'punctual lights', () {
    final plan = planShaders3D([_standard]);
    expect(plan.sceneFeatures, isEmpty);
    // Nothing casts, so only the variants that sample no shadow atlas, for
    // both radiance layouts.
    expect(
      [for (final variant in plan.variants) variant.entry],
      ['Standard_00000000', 'Standard_00000010'],
    );
    expect(
      plan.variants.first.defines,
      containsAll([
        'FLUTTER_SCENE_SKIP_SHADOWS',
        'FLUTTER_SCENE_NO_PUNCTUAL_LIGHTS',
        'FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION',
      ]),
    );
    expect(plan.notes, isEmpty);
    expect(plan.definitions.single.features, ['normal_map']);
  });

  test('a directional light alone builds the standard shader with the one '
      'lean feature it can use', () {
    final plan = planShaders3D([
      _standard,
      _entry(SceneEntryPoint.directionalLight),
    ]);
    expect(plan.entryPoints, [SceneEntryPoint.directionalLight]);
    // Its filter and its casters' tint are values, so every sun path of
    // shadow sampling may be in use. Spot shadows are not.
    expect(plan.sceneFeatures, {
      ShaderFeature3D.shadows,
      ShaderFeature3D.ambientOcclusion,
      ShaderFeature3D.pcssShadows,
      ShaderFeature3D.varianceShadows,
      ShaderFeature3D.shadowTransmission,
      ShaderFeature3D.cascadeBlending,
      // A second directional light would shade in the punctual loop.
      ShaderFeature3D.punctualLights,
    });
    // Without shadows, with them, and with them and cross-faded cascades, for
    // both radiance layouts.
    expect(plan.variants, hasLength(6));
    expect({for (final v in plan.variants) v.family}, {'Standard'});
    expect({for (final v in plan.variants) v.entry}, hasLength(6));

    final shadowed = plan.variants.firstWhere(
      (v) =>
          v.features.has(ShaderFeature3D.shadows) &&
          !v.features.has(ShaderFeature3D.cascadeBlending) &&
          !v.features.has(ShaderFeature3D.radianceCube),
    );
    final blending = plan.variants.firstWhere(
      (v) =>
          v.features.has(ShaderFeature3D.cascadeBlending) &&
          !v.features.has(ShaderFeature3D.radianceCube),
    );
    expect(blending.features.has(ShaderFeature3D.shadows), isTrue);
    expect(shadowed.defines, [
      ...blending.defines,
      'FLUTTER_SCENE_NO_CASCADE_BLENDING',
    ]);
    expect(shadowed.defines, [
      'FLUTTER_SCENE_NO_IRRADIANCE_FIELD',
      'FLUTTER_SCENE_NO_RECT_AREA_LIGHTS',
      'FLUTTER_SCENE_NO_ENVIRONMENT_BLEND',
      'FLUTTER_SCENE_NO_PARALLAX_REFLECTION',
      'FLUTTER_SCENE_NO_POINT_SHADOWS',
      'FLUTTER_SCENE_NO_SPOT_SHADOWS',
      'FLUTTER_SCENE_NO_CASCADE_BLENDING',
    ]);
    expect(
      shadowed.source,
      '#define FLUTTER_SCENE_NO_IRRADIANCE_FIELD\n'
      '#define FLUTTER_SCENE_NO_RECT_AREA_LIGHTS\n'
      '#define FLUTTER_SCENE_NO_ENVIRONMENT_BLEND\n'
      '#define FLUTTER_SCENE_NO_PARALLAX_REFLECTION\n'
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n'
      '#define FLUTTER_SCENE_NO_SPOT_SHADOWS\n'
      '#define FLUTTER_SCENE_NO_CASCADE_BLENDING\n'
      '#include <flutter_scene_standard.frag>\n',
    );
    final cubeUnshadowed = plan.variants.firstWhere(
      (v) =>
          !v.features.has(ShaderFeature3D.shadows) &&
          v.features.has(ShaderFeature3D.radianceCube),
    );
    expect(cubeUnshadowed.defines, contains('FLUTTER_SCENE_RADIANCE_CUBE'));
    expect(cubeUnshadowed.defines, contains('FLUTTER_SCENE_SKIP_SHADOWS'));
    // With no atlas to sample there is no part of sampling it to leave out.
    expect(
      cubeUnshadowed.defines,
      isNot(contains('FLUTTER_SCENE_NO_SPOT_SHADOWS')),
    );
    expect(cubeUnshadowed.features.lane0 & shadowPathFeatureBits, 0);
  });

  test('each family a definition can draw with gets its variants', () {
    final plan = planShaders3D([
      _standard,
      _define(
        physicallyBasedSourcePath,
        features: const ['normal_map', 'lightmap'],
      ),
      _define(
        physicallyBasedSourcePath,
        features: const ['normal_map', 'parallax_occlusion'],
      ),
      // Draws with the physical shaders, which are planned from their own
      // sources (shader_plan_physical_test.dart).
      _define(physicallyBasedSourcePath, features: const ['clearcoat']),
      _define(unlitSourcePath),
      _entry(SceneEntryPoint.ambientOcclusion),
    ]);
    expect(
      {for (final v in plan.variants) v.family},
      {'Standard', 'StandardLightmap', 'StandardParallax'},
    );
    // No light, so nothing samples the shadow atlas.
    expect(plan.variants, hasLength(6));
    expect(
      plan.variants.every((v) => !v.features.has(ShaderFeature3D.shadows)),
      isTrue,
    );
    expect(
      plan.variants
          .where((v) => v.family == 'StandardLightmap')
          .every((v) => v.defines.contains('FLUTTER_SCENE_LIGHTMAP')),
      isTrue,
    );

    final withoutParallax = planShaders3D(
      [
        _define(
          physicallyBasedSourcePath,
          features: const ['parallax_occlusion'],
        ),
        _entry(SceneEntryPoint.ambientOcclusion),
      ],
      compiledOutMaterial: {MaterialFeature.parallaxOcclusion},
    );
    expect({for (final v in withoutParallax.variants) v.family}, {'Standard'});
  });

  test('a feature the build compiled out is never planned', () {
    final plan = planShaders3D(
      [_standard, _entry(SceneEntryPoint.directionalLight)],
      compiledOutLighting: {LightingFeature.ambientOcclusion},
    );
    // Cascade blending is the one lean feature left, so only the variants that
    // sample the shadow atlas differ from the generic ones, in leaving out
    // spot shadows. They come with the blending and without it.
    expect(plan.variants, hasLength(4));
    for (final variant in plan.variants) {
      expect(variant.features.has(ShaderFeature3D.shadows), isTrue);
      expect(variant.features.has(ShaderFeature3D.ambientOcclusion), isFalse);
      expect(variant.features.has(ShaderFeature3D.spotShadows), isFalse);
      expect(variant.features.has(ShaderFeature3D.pcssShadows), isTrue);
      expect(
        variant.defines,
        containsAll([
          LightingFeature.ambientOcclusion.define,
          LightingFeature.spotShadows.define,
        ]),
      );
    }

    // With every sun path compiled out too, and no spot light, the generic
    // variants are what is left.
    final bare = planShaders3D(
      [_standard, _entry(SceneEntryPoint.directionalLight)],
      compiledOutLighting: {
        LightingFeature.ambientOcclusion,
        LightingFeature.spotShadows,
        LightingFeature.cascadeBlending,
      },
    );
    expect(bare.variants, isEmpty);
  });

  test('a compiled-out part of shadow sampling is defined out of every '
      'variant', () {
    final plan = planShaders3D(
      [_standard, _entry(SceneEntryPoint.ambientOcclusion)],
      compiledOutLighting: {
        LightingFeature.spotShadows,
        LightingFeature.shadowTransmission,
      },
    );
    expect(plan.variants, isNotEmpty);
    for (final variant in plan.variants) {
      expect(
        variant.defines,
        containsAll([
          LightingFeature.spotShadows.define,
          LightingFeature.shadowTransmission.define,
        ]),
      );
      expect(
        variant.defines,
        isNot(contains(LightingFeature.pcssShadows.define)),
      );
    }
  });

  test('what the build cannot see widens the plan and is noted', () {
    final dynamicDefinition = planShaders3D([
      _define(physicallyBasedSourcePath, features: notConstant),
      _entry(SceneEntryPoint.ambientOcclusion),
    ]);
    expect(dynamicDefinition.definitions.single.features, isNull);
    // It may draw with the physical shaders too, whose sources this plan
    // was given no way to read.
    expect(dynamicDefinition.notes, hasLength(2));
    expect(dynamicDefinition.notes.last, contains(physicalOpaqueSourcePath));
    expect(
      {for (final v in dynamicDefinition.variants) v.family},
      {'Standard', 'StandardLightmap', 'StandardParallax'},
    );

    final unreadMarker = planShaders3D([_standard, _entry(notConstant)]);
    expect(unreadMarker.entryPoints, SceneEntryPoint.values.toList()..sort());

    // Every feature a file could hold counts until the build reads files, at
    // which point the full generic variants are the exact ones, but for a
    // shadowed one that blends no cascades.
    final loads = planShaders3D([
      _standard,
      _load(null, 'loadScene', 'assets/car.glb'),
      _load('Node', 'fromGlbBytes', notConstant),
    ]);
    expect(
      [for (final load in loads.loads) (load.function, load.path)],
      [('loadScene', 'assets/car.glb'), ('Node.fromGlbBytes', null)],
    );
    expect(loads.notes, hasLength(2));
    final blending = ShaderFeature3D.cascadeBlending.bit;
    expect(loads.variants, isNotEmpty);
    for (final variant in loads.variants) {
      expect(
        variant.features.lane0 & lightingFeatureBitsMask,
        lightingFeatureBitsMask & ~blending,
      );
    }
  });

  test('beside the generic variants, a planned one draws what it was built '
      'for and never a draw it does not cover', () {
    final plan = planShaders3D([
      _standard,
      _entry(SceneEntryPoint.directionalLight),
    ]);
    final set = ShaderVariantSet(shaderFeatures3D, [
      ...standardFragmentVariants('Standard', 0),
      for (final variant in plan.variants)
        ShaderVariant(variant.entry, variant.features),
    ]);
    final shadows = ShaderFeature3D.shadows.bit;
    final occlusion = ShaderFeature3D.ambientOcclusion.bit;

    // The frame the plan foresaw. The variant carries the sun's shadow
    // paths, any of which the light may use, and not spot shadows.
    final sun =
        ShaderFeature3D.pcssShadows.bit |
        ShaderFeature3D.varianceShadows.bit |
        ShaderFeature3D.shadowTransmission.bit;
    final punctual = ShaderFeature3D.punctualLights.bit;
    final planned = set.resolveLanes(shadows | occlusion, 0);
    expect(planned.name, startsWith('Standard_'));
    expect(
      planned.features,
      ShaderKey.lanes(shadows | occlusion | sun | punctual, 0),
    );
    expect(set.resolveLanes(occlusion, 0).name, startsWith('Standard_'));
    expect(
      set
          .resolveLanes(
            shadows | occlusion | ShaderFeature3D.pcssShadows.bit,
            0,
          )
          .name,
      planned.name,
    );

    // Nothing on, which the lean variants draw with no more.
    expect(set.resolveLanes(shadows, 0).name, 'StandardLeanFragment');
    expect(set.resolveLanes(0, 0).name, 'StandardLeanNoShadowFragment');

    // A spot light's shadow, which the plan did not foresee and only the
    // generic variants sample.
    expect(
      set.resolveLanes(shadows | ShaderFeature3D.spotShadows.bit, 0).name,
      'StandardLeanFragment',
    );

    // A feature the plan did not foresee, which only the full variants carry.
    final unforeseen = shadows | ShaderFeature3D.irradianceField.bit;
    final full = set.resolveLanes(unforeseen, 0);
    expect(full.name, 'StandardFragment');

    // That one is a fallback, and a lean variant that fits its draw is not.
    expect(
      isGenericVariantFallback(
        need: ShaderKey.lanes(unforeseen, 0),
        drawn: full.features,
        relevant: set.relevant,
      ),
      isTrue,
    );
    expect(
      isGenericVariantFallback(
        need: ShaderKey.lanes(punctual, 0),
        drawn: set.resolveLanes(punctual, 0).features,
        relevant: set.relevant,
      ),
      isFalse,
    );
  });

  group('declared scene features', () {
    test('are what the variants are built for, in place of everything the '
        'app can reach', () {
      final plan = planShaders3D([
        _standard,
        _entry(SceneEntryPoint.directionalLight),
        _entry(SceneEntryPoint.spotLight),
        _declare(const ['shadows', 'ambientOcclusion']),
      ]);
      expect(plan.notes, isEmpty);
      expect(plan.declaredSceneFeatures, [
        ['shadows', 'ambientOcclusion'],
      ]);
      // A sun with the default filter: no spot shadows, soft filters or
      // tint, though the app can reach all of them. A frame of this scene
      // with nothing casting draws with the same shader, so none is built
      // without shadows.
      expect(
        [for (final variant in plan.variants) variant.entry],
        ['Standard_00000420', 'Standard_00000430'],
      );
      expect(
        plan.variants.first.defines,
        containsAll([
          LightingFeature.spotShadows.define,
          LightingFeature.pcssShadows.define,
          LightingFeature.varianceShadows.define,
          LightingFeature.shadowTransmission.define,
          LightingFeature.pointShadows.define,
        ]),
      );
    });

    test('get a variant each, and a set listed twice is built once', () {
      final plan = planShaders3D([
        _standard,
        _declare(const ['shadows', 'ambientOcclusion']),
        _declare(const ['pcssShadows', 'ambientOcclusion']),
        _declare(const ['ambientOcclusion', 'shadows']),
      ]);
      final pcss = ShaderFeature3D.pcssShadows.bit;
      expect(
        {
          for (final variant in plan.variants)
            if (!variant.features.has(ShaderFeature3D.radianceCube))
              variant.features.lane0,
        },
        {
          // Each set's variant, which samples the atlas. A soft filter is a
          // kind of shadow.
          ShaderFeature3D.shadows.bit | ShaderFeature3D.ambientOcclusion.bit,
          ShaderFeature3D.shadows.bit |
              ShaderFeature3D.ambientOcclusion.bit |
              pcss,
        },
      );
      expect(plan.variants, hasLength(4));
    });

    test('that cast build no variant without shadows unless a set without '
        'them is declared too', () {
      List<int> keys(List<List<String>> sets) => [
        for (final variant in planShaders3D([
          _standard,
          for (final set in sets) _declare(set),
        ]).variants)
          if (!variant.features.has(ShaderFeature3D.radianceCube))
            variant.features.lane0,
      ];
      final shadowed =
          ShaderFeature3D.shadows.bit | ShaderFeature3D.ambientOcclusion.bit;
      expect(
        keys(const [
          ['shadows', 'ambientOcclusion'],
        ]),
        [shadowed],
      );
      expect(
        keys(const [
          ['shadows', 'ambientOcclusion'],
          ['ambientOcclusion'],
        ]),
        unorderedEquals([shadowed, ShaderFeature3D.ambientOcclusion.bit]),
      );
    });

    test('leave out what the build compiled out, and a set equal to a '
        'generic variant adds nothing', () {
      final plan = planShaders3D(
        [
          _standard,
          _declare(const ['shadows', 'ambientOcclusion', 'spotShadows']),
        ],
        compiledOutLighting: {
          LightingFeature.ambientOcclusion,
          LightingFeature.pcssShadows,
          LightingFeature.varianceShadows,
          LightingFeature.shadowTransmission,
        },
      );
      // Spot shadows are every shadow path this build has left, and none of
      // the six, which is the lean generic variant.
      expect(plan.variants, isEmpty);
    });

    test('built at run time are noted and not used', () {
      final plan = planShaders3D([
        _standard,
        _entry(SceneEntryPoint.ambientOcclusion),
        _declare(const ['shadows']),
        _declare(notConstant),
      ]);
      expect(plan.notes.single, contains('SceneFeatures.define'));
      expect(plan.declaredSceneFeatures, isEmpty);
      // What the app can reach: ambient occlusion and no shadows.
      expect(
        {for (final variant in plan.variants) variant.features.lane0},
        {
          ShaderFeature3D.ambientOcclusion.bit,
          ShaderFeature3D.ambientOcclusion.bit |
              ShaderFeature3D.radianceCube.bit,
        },
      );
    });

    test('map to the features a frame may need', () {
      final declared = SceneFeatures.define(const {
        SceneFeature.spotShadows,
        SceneFeature.irradianceField,
      });
      expect(
        declared.bits,
        // A spot light's shadow is a shadow, cast by a punctual light.
        ShaderFeature3D.shadows.bit |
            ShaderFeature3D.spotShadows.bit |
            ShaderFeature3D.punctualLights.bit |
            ShaderFeature3D.irradianceField.bit,
      );
      expect(SceneFeatures.define(const {}).bits, 0);
      // Only lighting is an app's to declare.
      expect(sceneFeatureBits(const ['text', 'radianceCube', 'nonsense']), 0);
    });
  });

  test('the index round-trips and rejects what it does not know', () {
    final plan = planShaders3D([
      _standard,
      _entry(SceneEntryPoint.directionalLight),
    ]);
    final index = ShaderVariantIndex(
      genericStamp: 'abc',
      variants: [for (final variant in plan.variants) variant.toIndexEntry()],
    );
    final decoded = ShaderVariantIndex.decode(index.encode())!;
    expect(decoded.genericStamp, 'abc');
    expect(
      [for (final v in decoded.variants) v.entry],
      [for (final v in plan.variants) v.entry],
    );
    expect(decoded.variants.first.features, contains('ambientOcclusion'));
    // What the build could not cover travels with the index, and an index
    // with nothing to say carries no such key.
    expect(decoded.attention, isEmpty);
    expect(index.encode(), isNot(contains('attention')));
    final flagged = ShaderVariantIndex(
      genericStamp: 'abc',
      variants: const [],
      attention: const ['loadScene is called with a path made at run time.'],
      leftOut: const {
        'Glow_d0_00000420': ['takes a derivative after an early return'],
      },
    );
    final read = ShaderVariantIndex.decode(flagged.encode())!;
    expect(read.attention, [
      'loadScene is called with a path made at run time.',
    ]);
    expect(read.leftOut, {
      'Glow_d0_00000420': ['takes a derivative after an early return'],
    });
    expect(decoded.leftOut, isEmpty);
    expect(ShaderVariantIndex.decode('not json'), isNull);
    expect(ShaderVariantIndex.decode('{"schema": 99}'), isNull);
  });
}
