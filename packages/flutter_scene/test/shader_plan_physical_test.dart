/// The plan for the physical shaders, which are built from `.fmat` sources
/// the plan reads.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/material_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/engine_sources.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/fmat_variants.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/shader_plan.dart';

RecordedCall _define(List<String> features) => RecordedCall(
  library: 'package:scene_world_3d/src/material/fmat_material.dart',
  scope: 'FmatMaterial',
  name: 'define',
  positional: const [physicallyBasedSourcePath],
  named: {'features': features},
);

RecordedCall _entry(String entryPoint) => RecordedCall(
  library: 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart',
  scope: null,
  name: 'markSceneEntryPoint',
  positional: [entryPoint],
  named: const {},
);

// The engine's own sources, by the path the plan asks for.
String? _read(String path) {
  const prefix = 'packages/scene_world_3d/';
  if (!path.startsWith(prefix)) return null;
  final file = File('../scene_world_3d/${path.substring(prefix.length)}');
  return file.existsSync() ? file.readAsStringSync() : null;
}

ShaderPlan3D _plan(
  List<RecordedCall> calls, {
  Set<LightingFeature> compiledOutLighting = const {},
  Set<MaterialFeature> compiledOutMaterial = const {},
  bool debugViews = false,
}) => planShaders3D(
  calls,
  compiledOutLighting: compiledOutLighting,
  compiledOutMaterial: compiledOutMaterial,
  debugViews: debugViews,
  readMaterial: _read,
);

final int _occlusion = ShaderFeature3D.ambientOcclusion.bit;
final int _cube = ShaderFeature3D.radianceCube.bit;
final int _shadows = ShaderFeature3D.shadows.bit;

// The parts of shadow sampling a directional light may use, which a variant
// that samples the atlas for one carries.
final int _sun =
    ShaderFeature3D.pcssShadows.bit |
    ShaderFeature3D.varianceShadows.bit |
    ShaderFeature3D.shadowTransmission.bit;

// The loop over the punctual lights, which a second directional light
// shades in, so a directional light reaches it.
final int _punctual = ShaderFeature3D.punctualLights.bit;

void main() {
  test('an extension draws with the opaque physical shader, built for the '
      'lighting the app can reach', () {
    final plan = _plan([
      _define(const ['normal_map', 'clearcoat']),
      _entry(SceneEntryPoint.ambientOcclusion),
    ]);
    expect(plan.notes, isEmpty);
    expect({for (final v in plan.variants) v.family}, {'PhysicalOpaque'});
    expect(
      {for (final v in plan.variants) v.entry: v.features.lane0},
      {
        'PhysicalOpaque_00000400': _occlusion,
        'PhysicalOpaque_00000410': _occlusion | _cube,
      },
    );
    for (final variant in plan.variants) {
      expect(variant.beside, physicalMaterialBundleId);
      expect(variant.defines, contains('FLUTTER_SCENE_NO_IRRADIANCE_FIELD'));
      expect(
        variant.defines,
        isNot(contains('FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION')),
      );
      expect(variant.defines, contains('FLUTTER_SCENE_SKIP_SHADOWS'));
      expect(
        variant.source,
        contains('#define FLUTTER_SCENE_PHYSICAL_MATERIAL'),
      );
      for (final define in variant.defines) {
        expect(variant.source, contains('#define $define\n'));
      }
      expect(variant.toIndexEntry().beside, physicalMaterialBundleId);
    }
  });

  test('the physical shaders have no lean generic variants, so an app that '
      'reaches no lighting feature still gets its own', () {
    final plan = _plan([
      _define(const ['sheen']),
    ]);
    expect(
      {for (final v in plan.variants) v.entry: v.features.lane0},
      {'PhysicalOpaque_00000000': 0, 'PhysicalOpaque_00000010': _cube},
    );
    // The standard shader's lean variants still loop over the punctual
    // lights, which an app with no light leaves out.
    final standard = _plan([
      _define(const ['normal_map']),
    ]);
    expect(
      [for (final v in standard.variants) v.entry],
      ['Standard_00000000', 'Standard_00000010'],
    );
  });

  test('an app that reaches every lighting feature draws with the generic '
      'ones', () {
    final plan = _plan([
      _define(const ['clearcoat']),
      for (final entryPoint in SceneEntryPoint.values) _entry(entryPoint),
    ]);
    expect(plan.variants.where((v) => v.beside != null), isEmpty);
  });

  test('a light adds the variants that sample the shadow atlas', () {
    final plan = _plan([
      _define(const ['clearcoat']),
      _entry(SceneEntryPoint.directionalLight),
    ]);
    expect(
      {for (final v in plan.variants) v.features.lane0},
      {
        _occlusion | _punctual,
        _occlusion | _punctual | _cube,
        _occlusion | _punctual | _shadows | _sun,
        _occlusion | _punctual | _shadows | _sun | _cube,
      },
    );
    final shadowed = plan.variants.firstWhere(
      (v) => v.features.lane0 == (_occlusion | _punctual | _shadows | _sun),
    );
    expect(shadowed.defines, isNot(contains('FLUTTER_SCENE_SKIP_SHADOWS')));
    // Spot shadows are left out, and the sun's paths stay.
    expect(shadowed.defines, contains(LightingFeature.spotShadows.define));
    expect(
      shadowed.defines,
      isNot(contains(LightingFeature.pcssShadows.define)),
    );
  });

  test('a lightmap and parallax occlusion each add a family', () {
    final plan = _plan([
      _define(const ['clearcoat', 'lightmap', 'parallax_occlusion']),
    ]);
    expect(
      {for (final v in plan.variants) v.family},
      {'PhysicalOpaque', 'PhysicalOpaqueLightmap', 'PhysicalOpaqueParallax'},
    );
    final lightmapped = plan.variants.firstWhere(
      (v) => v.family == 'PhysicalOpaqueLightmap',
    );
    expect(lightmapped.features.has(ShaderFeature3D.lightmap), isTrue);
    expect(lightmapped.defines, contains('FLUTTER_SCENE_LIGHTMAP'));
    final marched = plan.variants.firstWhere(
      (v) => v.family == 'PhysicalOpaqueParallax',
    );
    expect(marched.defines, contains('FLUTTER_SCENE_PARALLAX_OCCLUSION'));

    final withoutParallax = _plan(
      [
        _define(const ['clearcoat', 'parallax_occlusion']),
      ],
      compiledOutMaterial: {MaterialFeature.parallaxOcclusion},
    );
    expect(
      {for (final v in withoutParallax.variants) v.family},
      {'PhysicalOpaque'},
    );
  });

  test('transmission draws with its own shader while the value is set, and '
      'with the standard one otherwise', () {
    final plan = _plan([
      _define(const ['normal_map', 'transmission']),
      _entry(SceneEntryPoint.globalIllumination),
    ]);
    expect(
      {for (final v in plan.variants) v.family},
      {'Standard', 'PhysicalTransmission'},
    );
    for (final variant in plan.variants.where(
      (v) => v.family == 'PhysicalTransmission',
    )) {
      expect(variant.features.has(ShaderFeature3D.transmission), isTrue);
      expect(variant.features.has(ShaderFeature3D.irradianceField), isTrue);
      // It refracts the filtered scene color and never samples occlusion,
      // so nothing is defined out for it.
      expect(
        variant.defines,
        isNot(contains('FLUTTER_SCENE_NO_SCREEN_SPACE_OCCLUSION')),
      );
    }
  });

  test('the build settings every entry of the bundle shares reach the '
      'variants', () {
    final plan = _plan(
      [
        _define(const ['clearcoat']),
        _entry(SceneEntryPoint.ambientOcclusion),
      ],
      compiledOutLighting: {
        LightingFeature.ambientOcclusion,
        LightingFeature.spotShadows,
      },
      debugViews: true,
    );
    expect(plan.variants, isNotEmpty);
    for (final variant in plan.variants) {
      expect(variant.features.lane0 & _occlusion, 0);
      expect(
        variant.defines,
        containsAll([
          'FLUTTER_SCENE_DEBUG_VIEWS',
          LightingFeature.ambientOcclusion.define,
          LightingFeature.spotShadows.define,
        ]),
      );
      expect(variant.defines.toSet(), hasLength(variant.defines.length));
    }
  });

  test('a source the build cannot read is noted and plans nothing', () {
    final plan = planShaders3D([
      _define(const ['clearcoat']),
    ]);
    expect(plan.variants, isEmpty);
    expect(plan.notes.single, contains(physicalOpaqueSourcePath));
  });

  test('beside the generic entries, a draw resolves to the planned variant '
      'it fits and to a generic one otherwise', () {
    final document = compileFmat(_read(physicalOpaqueSourcePath)!).material;
    final plan = _plan([
      _define(const ['clearcoat']),
      _entry(SceneEntryPoint.directionalLight),
    ]);
    final set = ShaderVariantSet(shaderFeatures3D, [
      ...fmatFragmentVariants(document, shadowTwins: true, textTwin: true),
      for (final variant in plan.variants)
        ShaderVariant(variant.entry, variant.features),
    ]);
    expect(set.resolveLanes(0, 0).name, 'PhysicalOpaque_00020400');
    expect(
      set.resolveLanes(_occlusion | _shadows | _cube, 0).name,
      'PhysicalOpaque_0003c430',
    );
    // A spot light's shadow, which the plan did not foresee either.
    expect(
      set
          .resolveLanes(
            _occlusion | _shadows | ShaderFeature3D.spotShadows.bit,
            0,
          )
          .name,
      'PhysicalOpaqueShadow',
    );
    // The plan did not foresee an irradiance field.
    expect(
      set.resolveLanes(ShaderFeature3D.irradianceField.bit | _shadows, 0).name,
      'PhysicalOpaqueShadow',
    );
    // Glyph quads draw with the generic text entries.
    expect(
      set.resolveLanes(ShaderFeature3D.text.bit | _shadows, 0).name,
      'PhysicalOpaqueTextShadow',
    );
  });
}
