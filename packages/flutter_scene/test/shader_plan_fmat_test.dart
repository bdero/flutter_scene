/// The plan for an app's or a package's own `.fmat` materials, one family of
/// variants for each definition.
library;

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
// ignore: implementation_imports
import 'package:scene3d/src/material/shader_features.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/shader_plan.dart';

const String _lit = '''
material {
  name: "Glow",
  shading_model: lit,
  features: [rim, pulse],
  parameters: [
    { name: "tint", type: vec4, default: [1.0, 0.5, 0.25, 1.0] },
    { name: "detail", type: sampler2D, hint: default_white },
  ],
}

fragment {
  void Surface(inout MaterialInputs material) {
    vec4 color = material_params.tint;
    if (feature_rim) {
      color.rgb *= texture(detail, GetUV0()).rgb;
    }
    if (feature_pulse) {
      color.rgb *= 0.5;
    }
    material.base_color = color;
  }
}
''';

const String _plain = '''
material {
  name: "Plain",
  shading_model: lit,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''';

const String _flat = '''
material {
  name: "Flat",
  shading_model: unlit,
  features: [stripes],
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = feature_stripes ? vec4(0.0) : vec4(1.0);
  }
}
''';

RecordedCall _define(String source, [Object? features = const <String>[]]) =>
    RecordedCall(
      library: 'package:scene3d/src/material/fmat_material.dart',
      scope: 'FmatMaterial',
      name: 'define',
      positional: [source],
      named: {'features': features},
    );

RecordedCall _load(Object? path, {Object? package}) => RecordedCall(
  library: 'package:scene3d/src/fmat/material_registry.dart',
  scope: null,
  name: 'loadFmatMaterial',
  positional: [path],
  named: {'package': ?package},
);

RecordedCall _entry(String entryPoint) => RecordedCall(
  library: 'package:scene3d/src/shader_variants/scene_entry_points.dart',
  scope: null,
  name: 'markSceneEntryPoint',
  positional: [entryPoint],
  named: const {},
);

// The app's bundle holds `shaders/*.fmat`, and the package `paint` ships
// `packages/paint/shaders/glow.fmat`.
BuiltMaterialSource? _locate(String path) {
  const sources = {
    'shaders/glow.fmat': _lit,
    'shaders/plain.fmat': _plain,
    'shaders/flat.fmat': _flat,
    'packages/paint/shaders/glow.fmat': _lit,
  };
  final text = sources[path];
  if (text == null) return null;
  final inPackage = path.startsWith('packages/paint/');
  return BuiltMaterialSource(
    text: text,
    package: inPackage ? 'paint' : 'app',
    path: inPackage ? path.substring('packages/paint/'.length) : path,
    bundle: 'materials',
    defines: const ['BUNDLE_WIDE'],
  );
}

ShaderPlan3D _plan(List<RecordedCall> calls) =>
    planShaders3D(calls, locateMaterial: _locate);

final int _occlusion = ShaderFeature3D.ambientOcclusion.bit;
final int _shadows = ShaderFeature3D.shadows.bit;
final int _cube = ShaderFeature3D.radianceCube.bit;

void main() {
  test('a definition gets its own family, with its features compiled in and '
      'the lighting the app can reach', () {
    final plan = _plan([
      _define('shaders/glow.fmat', const ['rim']),
      _entry(SceneEntryPoint.ambientOcclusion),
    ]);
    expect(plan.notes, isEmpty);
    expect(
      [for (final v in plan.variants) (v.entry, v.family, v.features.lane0)],
      // A lit material samples the environment, so each has a twin for the
      // cube layout.
      [
        ('Glow_d0_${_hex(_occlusion)}', 'app/shaders/glow[rim]', _occlusion),
        (
          'Glow_d0_${_hex(_occlusion | _cube)}',
          'app/shaders/glow[rim]',
          _occlusion | _cube,
        ),
      ],
    );
    final variant = plan.variants.first;
    expect(variant.beside, 'materials');
    expect(variant.besidePackage, 'app');
    expect(variant.defines, contains('BUNDLE_WIDE'));
    expect(variant.source, contains('#define BUNDLE_WIDE'));
    expect(variant.source, contains('#define feature_rim true'));
    expect(variant.source, contains('#define feature_pulse false'));
    expect(variant.bound, ['MaterialParams', 'detail']);
    expect(variant.toIndexEntry().toJson(), {
      'entry': variant.entry,
      'family': 'app/shaders/glow[rim]',
      'features': ['ambientOcclusion'],
      'beside': 'materials',
      'beside_package': 'app',
    });
  });

  test('a reachable light adds a variant that samples the shadow atlas', () {
    final plan = _plan([
      _define('shaders/glow.fmat', const ['pulse', 'rim']),
      _entry(SceneEntryPoint.directionalLight),
    ]);
    expect(
      {for (final v in plan.variants) v.family},
      {'app/shaders/glow[pulse,rim]'},
    );
    expect(plan.variants.any((v) => v.features.lane0 & _shadows != 0), isTrue);
    expect(plan.variants.any((v) => v.features.lane0 & _shadows == 0), isTrue);
  });

  test('two definitions of one material are two families', () {
    final plan = _plan([
      _define('shaders/glow.fmat', const ['rim']),
      _define('shaders/glow.fmat'),
      _define('shaders/glow.fmat', const ['rim']),
    ]);
    expect(
      [for (final v in plan.variants) (v.entry, v.family)],
      [
        ('Glow_d0_00000000', 'app/shaders/glow[rim]'),
        ('Glow_d0_${_hex(_cube)}', 'app/shaders/glow[rim]'),
        ('Glow_d1_00000000', 'app/shaders/glow[]'),
        ('Glow_d1_${_hex(_cube)}', 'app/shaders/glow[]'),
      ],
    );
  });

  test('a material loaded by its path is planned with none of its features, '
      'in the package the call names', () {
    final plan = _plan([
      _load('shaders/glow'),
      _load('shaders/glow.fmat', package: 'paint'),
    ]);
    expect(plan.notes, isEmpty);
    expect(
      [for (final d in plan.definitions) d.source],
      ['shaders/glow.fmat', 'packages/paint/shaders/glow.fmat'],
    );
    expect(
      {for (final v in plan.variants) (v.family, v.besidePackage)},
      {('app/shaders/glow[]', 'app'), ('paint/shaders/glow[]', 'paint')},
    );
    expect(plan.variants.first.source, contains('#define feature_rim false'));
  });

  test('a definition may name its source without the extension', () {
    final plan = _plan([
      _define('shaders/glow', const ['rim']),
    ]);
    expect(plan.notes, isEmpty);
    expect(
      {for (final v in plan.variants) v.family},
      {'app/shaders/glow[rim]'},
    );
  });

  test('a material with no features and nothing to leave out gets none', () {
    // With no light and no effect reachable the one lit entry still carries
    // them all, so a variant is built.
    expect(
      [
        for (final v in _plan([_define('shaders/plain.fmat')]).variants)
          v.features.lane0,
      ],
      [0, _cube],
    );
    // With every one reachable the entry that samples the shadow atlas is
    // the generic one already, and only the one without it is built, and one
    // that samples the atlas and blends no cascades.
    final all = _plan([
      _define('shaders/plain.fmat'),
      for (final entry in SceneEntryPoint.values) _entry(entry),
    ]);
    expect(all.variants, isNotEmpty);
    final blending = ShaderFeature3D.cascadeBlending.bit;
    expect(all.variants.every((v) => v.features.lane0 & blending == 0), isTrue);
  });

  test('an unlit material is built once for each definition', () {
    final plan = _plan([
      _define('shaders/flat.fmat', const ['stripes']),
      _entry(SceneEntryPoint.directionalLight),
      _entry(SceneEntryPoint.ambientOcclusion),
    ]);
    expect(
      [for (final v in plan.variants) (v.family, v.features.lane0)],
      [('app/shaders/flat[stripes]', 0)],
    );
    expect(
      plan.variants.single.source,
      contains('#define feature_stripes true'),
    );
  });

  test('what the build cannot plan is noted and gets no variants', () {
    final plan = _plan([
      _define('shaders/glow.fmat', const ['rimm']),
      _define('shaders/glow.fmat', notConstant),
      _define('shaders/missing.fmat'),
      _load(notConstant),
    ]);
    expect(plan.variants, isEmpty);
    expect(plan.notes, [
      contains('path made at run time'),
      contains('names rimm, which the material does not declare'),
      contains('features built at run time'),
      contains('cannot read shaders/missing.fmat'),
    ]);
  });
}

String _hex(int bits) => bits.toRadixString(16).padLeft(8, '0');
