@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/build_materials.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';

const _fiber = '''
material {
  name: "TestFiber",
  shading_model: physical,
  fiber_lighting: true,
  alpha_to_coverage: true,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.35, 0.22, 0.12, GetUV0().x);
    material.fiber_cross_section = GetUV0().x * 2.0 - 1.0;
    material.fiber_transmission = 0.75;
  }
}
''';

void main() {
  test('fiber lighting is opt-in and requires a physical surface', () {
    expect(compileFmat(_fiber).material.fiberLighting, isTrue);
    final plain = compileFmat('''
material { name: "PlainFiber" }
fragment { void Surface(inout MaterialInputs material) {} }
''');
    expect(plain.material.fiberLighting, isFalse);
    expect(plain.glsl, isNot(contains('material_fiber_lighting.glsl')));

    final invalid = [
      _fiber.replaceFirst('true', '1'),
      _fiber.replaceFirst('physical', 'unlit'),
      _fiber.replaceFirst('physical', 'lit'),
      _fiber.replaceFirst('fragment {', '''fragment {
LightTerms Light(MaterialInputs material, LightContext light) {}
'''),
      _fiber.replaceFirst('fragment {', '''fragment {
highp vec4 Composite(MaterialInputs material, LightingResult result) {}
'''),
    ];
    for (final source in invalid) {
      expect(() => compileFmat(source), throwsA(isA<FmatException>()));
    }
  });

  test('fiber color and cutout variants compile', () async {
    final impellerc = await findImpellerC();
    final shaders = Directory('../scene_world_3d/shaders').absolute.path;
    final variants = emitFragmentShaderVariants(
      compileFmat(_fiber),
      generateShadowVariant: true,
    );
    final temp = Directory.systemTemp.createTempSync('fmat_fiber');
    addTearDown(() => temp.deleteSync(recursive: true));

    for (final entry in variants.entries) {
      final depth = DepthSurfaceKind.values.any(
        (kind) => entry.key.endsWith(kind.suffix),
      );
      expect(entry.value, contains('#define FLUTTER_SCENE_FIBER_LIGHTING'));
      expect(
        entry.value.contains('#include <material_fiber_lighting.glsl>'),
        !depth,
      );
      expect(entry.value.contains('#define FLUTTER_SCENE_HOOK_LIGHT'), !depth);
      expect(
        entry.value.contains('#define FLUTTER_SCENE_HOOK_COMPOSITE'),
        !depth,
      );
      final input = File('${temp.path}/${entry.key}.frag')
        ..writeAsStringSync(entry.value);
      for (final backend in ['opengl-es', 'metal-desktop', 'vulkan']) {
        final output = '${temp.path}/${entry.key}_$backend';
        final result = await Process.run(impellerc.toFilePath(), [
          '--$backend',
          '--input-type=frag',
          '--input=${input.path}',
          '--sl=$output.out',
          '--spirv=$output.spirv',
          '--reflection-json=$output.json',
          '--include=$shaders',
          '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
          if (backend == 'opengl-es') '--gles-language-version=300',
        ]);
        expect(
          result.exitCode,
          0,
          reason: '${entry.key} $backend\n${result.stdout}\n${result.stderr}',
        );
      }
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
