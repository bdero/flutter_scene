import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_key.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/fragment_variants.dart'
    show isGenericVariantFallback;
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/engine_sources.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/shader_plan.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';

RecordedCall _define(Object? source, {Object? features = const <String>[]}) =>
    RecordedCall(
      library: 'package:scene_world_3d/src/material/fmat_material.dart',
      scope: 'FmatMaterial',
      name: 'define',
      positional: [source],
      named: {'features': features},
    );

RecordedCall _entry(Object? entryPoint) => RecordedCall(
  library: 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart',
  scope: null,
  name: 'markSceneEntryPoint',
  positional: [entryPoint],
  named: const {},
);

RecordedCall _load(String? scope, String name, Object? path) => RecordedCall(
  library: 'package:scene_world_3d/src/node.dart',
  scope: scope,
  name: name,
  positional: [path],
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
      ],
    );
  });

  test('an app with no scene feature needs nothing beyond the lean '
      'variants', () {
    final plan = planShaders3D([_standard]);
    expect(plan.sceneFeatures, isEmpty);
    expect(plan.variants, isEmpty);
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
    expect(plan.sceneFeatures, {
      ShaderFeature3D.shadows,
      ShaderFeature3D.ambientOcclusion,
    });
    // With and without shadows, for both radiance layouts.
    expect(plan.variants, hasLength(4));
    expect({for (final v in plan.variants) v.family}, {'Standard'});
    expect({for (final v in plan.variants) v.entry}, hasLength(4));

    final shadowed = plan.variants.firstWhere(
      (v) =>
          v.features.has(ShaderFeature3D.shadows) &&
          !v.features.has(ShaderFeature3D.radianceCube),
    );
    expect(shadowed.defines, [
      'FLUTTER_SCENE_NO_IRRADIANCE_FIELD',
      'FLUTTER_SCENE_NO_RECT_AREA_LIGHTS',
      'FLUTTER_SCENE_NO_ENVIRONMENT_BLEND',
      'FLUTTER_SCENE_NO_PARALLAX_REFLECTION',
      'FLUTTER_SCENE_NO_POINT_SHADOWS',
    ]);
    expect(
      shadowed.source,
      '#define FLUTTER_SCENE_NO_IRRADIANCE_FIELD\n'
      '#define FLUTTER_SCENE_NO_RECT_AREA_LIGHTS\n'
      '#define FLUTTER_SCENE_NO_ENVIRONMENT_BLEND\n'
      '#define FLUTTER_SCENE_NO_PARALLAX_REFLECTION\n'
      '#define FLUTTER_SCENE_NO_POINT_SHADOWS\n'
      '#include <flutter_scene_standard.frag>\n',
    );
    final cubeUnshadowed = plan.variants.firstWhere(
      (v) =>
          !v.features.has(ShaderFeature3D.shadows) &&
          v.features.has(ShaderFeature3D.radianceCube),
    );
    expect(cubeUnshadowed.defines, contains('FLUTTER_SCENE_RADIANCE_CUBE'));
    expect(cubeUnshadowed.defines, contains('FLUTTER_SCENE_SKIP_SHADOWS'));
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
    // Shadows only, which the generic variants already split on.
    expect(plan.variants, isEmpty);
  });

  test('a compiled-out feature no key names is defined out of every '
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
    // which point the full generic variants are the exact ones.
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
    expect(loads.variants, isEmpty);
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

    // The frame the plan foresaw.
    final planned = set.resolveLanes(shadows | occlusion, 0);
    expect(planned.name, startsWith('Standard_'));
    expect(planned.features, ShaderKey.lanes(shadows | occlusion, 0));
    expect(set.resolveLanes(occlusion, 0).name, startsWith('Standard_'));

    // Nothing on, which the lean variants draw with less.
    expect(set.resolveLanes(shadows, 0).name, 'StandardLeanFragment');
    expect(set.resolveLanes(0, 0).name, 'StandardLeanNoShadowFragment');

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
        need: ShaderKey.lanes(shadows, 0),
        drawn: set.resolveLanes(shadows, 0).features,
        relevant: set.relevant,
      ),
      isFalse,
    );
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
    expect(ShaderVariantIndex.decode('not json'), isNull);
    expect(ShaderVariantIndex.decode('{"schema": 99}'), isNull);
  });
}
