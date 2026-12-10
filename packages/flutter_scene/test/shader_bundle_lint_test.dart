// The bundle writer uses 64-bit accessors a browser lacks.
@TestOn('vm')
library;

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/shader_bundle_lint.dart';

// A bundle with one fragment entry named Glow whose Vulkan and OpenGL ES
// reflections declare [blocks] and [samplers], each at its own binding.
fb.ShaderBundle _bundle(List<String> blocks, List<String> samplers) {
  fb.BackendShaderObjectBuilder backend() => fb.BackendShaderObjectBuilder(
    stage: fb.ShaderStage.kFragment,
    entrypoint: 'main',
    uniformStructs: [
      for (final (i, name) in blocks.indexed)
        fb.ShaderUniformStructObjectBuilder(name: name, binding: i + 1),
    ],
    uniformTextures: [
      for (final (i, name) in samplers.indexed)
        fb.ShaderUniformTextureObjectBuilder(
          name: name,
          binding: blocks.length + i + 1,
        ),
    ],
    shader: const [],
  );
  return fb.ShaderBundle(
    fb.ShaderBundleObjectBuilder(
      formatVersion: 2,
      shaders: [
        fb.ShaderObjectBuilder(
          name: 'Glow',
          vulkan: backend(),
          openglEs: backend(),
        ),
      ],
    ).toBytes('IPSB'),
  );
}

void main() {
  test('an entry that declares everything it is bound has no problem', () {
    expect(
      lintShaderBundle(
        _bundle(['MaterialParams'], ['detail']),
        const {},
        const {
          'Glow': ['MaterialParams', 'detail'],
        },
      ),
      isEmpty,
    );
    // An entry nothing is said about is not checked.
    expect(
      lintShaderBundle(_bundle(const [], const []), const {}, const {
        'Other': ['MaterialParams'],
      }),
      isEmpty,
    );
  });

  test('a bound resource the compiled entry lacks is a problem', () {
    final problems = lintShaderBundle(
      _bundle(['MaterialParams'], ['detail']),
      const {},
      const {
        'Glow': ['MaterialParams', 'detail', 'CanvasMaterialInfo'],
      },
    );
    expect(problems.keys, ['Glow']);
    expect(problems['Glow']!.single, contains('(CanvasMaterialInfo)'));
  });

  test('a bound resource the compiler renamed is named as such', () {
    final problems = lintShaderBundle(
      _bundle(const [], ['_noise']),
      const {},
      const {
        'Glow': ['noise'],
      },
    );
    expect(
      problems['Glow']!.single,
      contains('noise, which the compiler renamed _noise'),
    );
  });
}
