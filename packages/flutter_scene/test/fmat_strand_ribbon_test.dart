@TestOn('vm')
library;

import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/build_materials.dart';

const strandMaterial = '''
material {
  name: "TestStrands",
  shading_model: physical,
  fiber_lighting: true,
  strand_ribbons: true,
  alpha_to_coverage: true,
  culling: none,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(vec3(.4), GetStrandCoverage());
    material.fiber_use_cylinder = true;
    material.strand_stochastic_coverage = GetUV0().y > 0.5;
    material.fiber_absorption = vec3(.2, .4, .6);
  }
}
''';

void main() {
  test('invalid groom streams fail before allocating GPU buffers', () {
    final points = Float32List.fromList([0, 0, 0, 0, 1, 0]);
    final widths = Float32List.fromList([.02, 0]);
    final offsets = Uint32List.fromList([0, 2]);
    expect(
      () => StrandGeometry.fromArrays(
        offsets: Uint32List.fromList([0, 1, 2]),
        positions: points,
        radii: widths,
      ),
      throwsArgumentError,
    );
    expect(
      () => StrandGeometry.fromArrays(
        offsets: offsets,
        positions: points,
        radii: Float32List.fromList([.02, -.1]),
      ),
      throwsArgumentError,
    );
    expect(
      () => StrandGeometry.fromArrays(
        offsets: offsets,
        positions: points,
        radii: widths,
        jointIndices: Uint16List(8),
      ),
      throwsArgumentError,
    );
  });

  test('LOD thresholds must increase while density decreases', () {
    expect(
      () => StrandGeometry.fromArrays(
        offsets: Uint32List.fromList([0, 2]),
        positions: Float32List.fromList([0, 0, 0, 0, 1, 0]),
        radii: Float32List.fromList([.02, 0]),
        lod: const [
          StrandLod(distance: 10, fraction: .4),
          StrandLod(distance: 12, fraction: .8),
        ],
      ),
      throwsArgumentError,
    );
  });

  test('strand materials emit full vertex paths without a user hook', () {
    final compiled = compileFmat(strandMaterial);
    expect(compiled.material.strandRibbons, isTrue);
    expect(compiled.vertexGlsl, isNotEmpty);
    for (final shader in compiled.vertexGlsl.values) {
      expect(shader, contains('#include <strand_ribbon.glsl>'));
    }
    expect(compiled.glsl, contains('#define FLUTTER_SCENE_STRAND_RIBBONS'));
  });

  test('strand shaders compile on Metal', () async {
    final compiled = compileFmat(strandMaterial);
    final impellerc = await findImpellerC();
    final engine = Directory('../scene_world_3d/shaders').absolute.path;
    final temp = Directory.systemTemp.createTempSync('fmat_strands');
    addTearDown(() => temp.deleteSync(recursive: true));
    final inputs = [
      for (final entry in compiled.vertexGlsl.entries)
        File('${temp.path}/${entry.key}.vert')..writeAsStringSync(entry.value),
      for (final entry in emitFragmentShaderVariants(
        compiled,
        generateShadowVariant: true,
      ).entries)
        File('${temp.path}/${entry.key}.frag')..writeAsStringSync(entry.value),
      File('$engine/flutter_scene_strand_velocity_rigid.vert'),
      File('$engine/flutter_scene_strand_velocity_skinned.vert'),
    ];
    for (final (index, input) in inputs.indexed) {
      final kind = input.path.endsWith('.vert') ? 'vert' : 'frag';
      final output = '${temp.path}/out_$index';
      final result = await Process.run(impellerc.toFilePath(), [
        '--metal-desktop',
        '--input-type=$kind',
        '--input=${input.path}',
        '--sl=$output.out',
        '--spirv=$output.spirv',
        '--reflection-json=$output.json',
        '--include=$engine',
        '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
      ]);
      expect(result.exitCode, 0, reason: '${input.path}\n${result.stderr}');
    }
  }, timeout: const Timeout(Duration(minutes: 3)));
}
