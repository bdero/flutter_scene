// A translucent `.fmat` that defines `vec3 ShadowTransmission()` ships an
// entry that writes it into a light's transmission tile.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
// ignore: implementation_imports
import 'package:scene3d/src/fmat/depth_surface_fallback.dart';
// ignore: implementation_imports
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:flutter_test/flutter_test.dart';

const _water = '''
material {
  name: "Water",
  shading_model: lit,
  blending: alpha,
  engine_inputs: [scene_color],
  parameters: [
    { type: vec4, name: tint, default: [0.3, 0.7, 0.9, 0.5] },
  ],
}

fragment {
  float Ridge(highp vec2 p) {
    return abs(sin(p.x * 6.0) * sin(p.y * 6.0));
  }

  vec3 Behind() {
    return GetSceneColor(vec2(0.0));
  }

  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(Behind(), material_params.tint.a);
  }

  vec3 ShadowTransmission() {
    return material_params.tint.rgb * (0.4 + 2.0 * Ridge(GetWorldPosition().xz));
  }
}
''';

void main() {
  test('the hook adds a sidecar entry and a bundle entry', () {
    final compiled = compileFmat(_water, fileName: 'water.fmat');
    expect(materialHasShadowTransmission(compiled.material), isTrue);
    expect(
      buildSidecar(compiled.material)['shadow_transmission'],
      'WaterShadowTransmission',
    );
    expect(
      emitFragmentShaderVariants(compiled, generateShadowVariant: true).keys,
      contains('WaterShadowTransmission'),
    );
  });

  test('a material without the hook, or an opaque one, adds neither', () {
    for (final source in [
      _water.replaceFirst('vec3 ShadowTransmission()', 'vec3 Other()'),
      _water
          .replaceFirst('blending: alpha,', 'blending: opaque,')
          .replaceFirst('engine_inputs: [scene_color],', '')
          .replaceFirst('GetSceneColor(vec2(0.0))', 'vec3(0.0)'),
      // Only a commented-out hook.
      _water.replaceFirst(
        'vec3 ShadowTransmission()',
        '// vec3 ShadowTransmission()\n  vec3 Other()',
      ),
    ]) {
      final compiled = compileFmat(source, fileName: 'water.fmat');
      expect(materialHasShadowTransmission(compiled.material), isFalse);
      expect(
        buildSidecar(compiled.material).containsKey('shadow_transmission'),
        isFalse,
      );
      expect(
        emitFragmentShaderVariants(
          compiled,
          generateShadowVariant: true,
        ).keys.where((entry) => entry.endsWith('ShadowTransmission')),
        isEmpty,
      );
    }
  });

  test('the entry keeps only what the hook reaches', () {
    final compiled = compileFmat(_water, fileName: 'water.fmat');
    final source = emitFragmentGlsl(
      compiled.material,
      shadowTransmission: true,
    );
    expect(source, contains('vec3 ShadowTransmission()'));
    expect(source, contains('float Ridge('));
    expect(
      source,
      contains(
        'frag_color = vec4(max(ShadowTransmission(), vec3(0.0)), '
        'gl_FragCoord.z);',
      ),
    );
    // Surface() and its helper read the scene, which a light's view lacks.
    expect(source, isNot(contains('void Surface(')));
    expect(source, isNot(contains('vec3 Behind()')));
    expect(source, isNot(contains('GetSceneColor(')));
    expect(source, isNot(contains('#define FLUTTER_SCENE_SCENE_COLOR')));
    expect(source, isNot(contains('scene_opaque_color')));
    // The color entry keeps the surface and drops the hook, with the helper
    // only the hook calls.
    final color = emitFragmentGlsl(compiled.material);
    expect(color, contains('#define FLUTTER_SCENE_SCENE_COLOR'));
    expect(color, contains('void Surface('));
    expect(color, contains('vec3 Behind()'));
    expect(color, isNot(contains('vec3 ShadowTransmission()')));
    expect(color, isNot(contains('float Ridge(')));
  });

  test('a helper the surface shares with the hook stays in both', () {
    final shared = _water.replaceFirst(
      'material.base_color = vec4(Behind(), material_params.tint.a);',
      'material.base_color = vec4(Behind() * Ridge(GetUV0()), 1.0);',
    );
    final compiled = compileFmat(shared, fileName: 'water.fmat');
    expect(emitFragmentGlsl(compiled.material), contains('float Ridge('));
    expect(
      emitFragmentGlsl(compiled.material, shadowTransmission: true),
      contains('float Ridge('),
    );
  });

  test('a sidecar drops the entry alone', () {
    final sidecar = {
      'name': 'Water',
      'shadow_transmission': 'WaterShadowTransmission',
      'depth_surface': {'shadow': 'WaterShadowSurface'},
    };
    final without = withoutShadowTransmission(sidecar);
    expect(without.containsKey('shadow_transmission'), isFalse);
    expect(without['depth_surface'], {'shadow': 'WaterShadowSurface'});
  });

  // The corpus test builds the same entry into a full bundle for every
  // backend, with the lint and the WGSL sidecar.
  test('the entry compiles for a lit and an unlit material', () async {
    final impellerc = await findImpellerC();
    final temp = Directory.systemTemp.createTempSync('shadow_transmission');
    try {
      final unlit = _water
          .replaceFirst('shading_model: lit,', 'shading_model: unlit,')
          .replaceFirst('engine_inputs: [scene_color],', '')
          .replaceFirst('GetSceneColor(vec2(0.0))', 'vec3(0.0)');
      for (final (label, source) in [('lit', _water), ('unlit', unlit)]) {
        final compiled = compileFmat(source, fileName: 'water.fmat');
        final input = File.fromUri(temp.uri.resolve('$label.frag'))
          ..writeAsStringSync(
            emitFragmentGlsl(compiled.material, shadowTransmission: true),
          );
        final result = await Process.run(impellerc.toFilePath(), [
          '--metal-desktop',
          '--input-type=frag',
          '--input=${input.path}',
          '--sl=${temp.uri.resolve('$label.metal').toFilePath()}',
          '--spirv=${temp.uri.resolve('$label.spirv').toFilePath()}',
          '--define=IMPELLER_TARGET_METAL',
          '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
          '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
        ]);
        expect(
          result.exitCode,
          0,
          reason: '$label\n${result.stdout}\n${result.stderr}',
        );
      }
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
