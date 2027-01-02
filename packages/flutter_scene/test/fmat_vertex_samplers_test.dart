@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

// Compiles a material with a `stage: vertex` sampler through impellerc for
// every backend, so the generated vertex variants stay valid GLSL and keep the
// sampler the runtime binds.

import 'dart:convert';
import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
import 'package:flutter_test/flutter_test.dart';

const _backends = ['--opengl-es', '--metal-desktop', '--vulkan'];

const _source = '''
material {
  name: "Baked",
  parameters: [
    { type: float, name: frame, default: 0.0 },
    { type: sampler2d, name: positions, stage: vertex },
  ],
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    ivec2 texel = ivec2(gl_VertexIndex, int(material_params.frame));
    vec3 p = texelFetch(positions, texel, 0).xyz;
    vertex.world_position = (vertex.model_transform * vec4(p, 1.0)).xyz;
  }
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
    PrepareMaterial(material);
  }
}
''';

void main() {
  test('vertex variants compile and keep the sampler on every backend', () async {
    final impellerc = await findImpellerC();
    final temp = Directory.systemTemp.createTempSync('vertex_samplers');
    try {
      final variants = emitVertexGlsl(parseFmat(_source));
      expect(variants, hasLength(4));
      for (final variant in variants.entries) {
        for (final backend in _backends) {
          final entry = '${variant.key}${backend.replaceAll('-', '_')}';
          final input = File.fromUri(temp.uri.resolve('$entry.vert'))
            ..writeAsStringSync(variant.value);
          final reflection = File.fromUri(temp.uri.resolve('$entry.json'));
          final result = await Process.run(impellerc.toFilePath(), [
            backend,
            '--input-type=vert',
            '--input=${input.path}',
            '--sl=${temp.uri.resolve('$entry.out').toFilePath()}',
            '--spirv=${temp.uri.resolve('$entry.spirv').toFilePath()}',
            '--reflection-json=${reflection.path}',
            '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
            '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
            if (backend == '--opengl-es') '--gles-language-version=300',
          ]);
          expect(
            result.exitCode,
            0,
            reason: '$entry\n${result.stdout}\n${result.stderr}',
          );
          final json =
              jsonDecode(reflection.readAsStringSync()) as Map<String, Object?>;
          final images = (json['sampled_images']! as List)
              .map((e) => (e as Map)['name'])
              .toList();
          expect(images, contains('positions'), reason: entry);
        }
      }
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
