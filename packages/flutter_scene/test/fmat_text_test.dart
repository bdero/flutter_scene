@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/build_materials.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
import 'package:flutter_test/flutter_test.dart';

const _lit = '''
material {
  name: "Sign",
  shading_model: lit,
  alpha_to_coverage: true,
  text: true,
  parameters: [
    { type: sampler2D, name: pattern },
  ],
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = texture(pattern, GetUV0()) * GetVertexColor();
#ifdef FLUTTER_SCENE_TEXT
    material.emissive = vec3(0.1);
#endif
  }
}
''';

const _unlit = '''
material { name: "Flat", shading_model: unlit, text: true }
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = GetVertexColor();
  }
}
''';

Matcher _throwsFmat(String message) => throwsA(
  isA<FmatException>().having((e) => e.message, 'message', contains(message)),
);

// Bundle builds define the target macro per entry; a direct compile must
// pass it.
const _backends = {
  '--opengl-es': 'IMPELLER_TARGET_OPENGLES',
  '--metal-desktop': 'IMPELLER_TARGET_METAL',
  '--vulkan': 'IMPELLER_TARGET_VULKAN',
};

void main() {
  test('a text material ships a text entry per radiance layout', () {
    final compiled = compileFmat(_lit, fileName: 'sign.fmat');
    expect(compiled.material.text, isTrue);
    expect(buildSidecar(compiled.material)['text'], 'SignText');
    final variants = emitFragmentShaderVariants(
      compiled,
      generateShadowVariant: false,
    );
    expect(
      variants.keys,
      containsAll(['Sign', 'SignCube', 'SignText', 'SignTextCube']),
    );
    for (final entry in ['SignText', 'SignTextCube']) {
      final glsl = variants[entry]!;
      expect(glsl, contains('#define FLUTTER_SCENE_TEXT'));
      expect(glsl, contains('#define FLUTTER_SCENE_SKIP_SSAO'));
      expect(glsl, contains('#include <text.glsl>'));
      // Coverage is taken before Surface() can branch, and the cutout's
      // alpha to coverage gives way to it.
      expect(
        glsl.indexOf('TextBegin()'),
        lessThan(glsl.indexOf('  Surface(material);')),
      );
      expect(glsl, contains('TextFinish(frag_color, text_coverage)'));
      expect(glsl, isNot(contains('ApplyAlphaToCoverage')));
    }
    // The plain entries are unchanged.
    expect(variants['Sign'], isNot(contains('#define FLUTTER_SCENE_TEXT')));
    expect(variants['Sign'], contains('ApplyAlphaToCoverage'));
  });

  test('text entries take the shadow axis but not the lightmap', () {
    final compiled = compileFmat(_lit, fileName: 'sign.fmat');
    final variants = emitFragmentShaderVariants(
      compiled,
      generateShadowVariant: true,
      generateLightmapVariant: true,
    );
    final text = variants.keys.where((k) => k.startsWith('SignText')).toSet();
    expect(text, {
      'SignText',
      'SignTextShadow',
      'SignTextCube',
      'SignTextShadowCube',
    });
    expect(variants['SignText'], contains('FLUTTER_SCENE_SKIP_SHADOWS'));
    expect(variants['SignTextShadow'], isNot(contains('SKIP_SHADOWS')));
  });

  test('text needs a surface material the text vertex stage can feed', () {
    expect(
      () => parseFmat('''
material { name: "X", text: 1 }
fragment { void Surface(inout MaterialInputs material) {} }
'''),
      _throwsFmat('`text` must be a boolean'),
    );
    expect(
      () => parseFmat('''
material { name: "X", shading_model: shadowCatcher, text: true }
fragment { void Surface(inout MaterialInputs material) {} }
'''),
      _throwsFmat('`text` needs a surface material'),
    );
    expect(
      () => parseFmat('''
material {
  name: "X",
  text: true,
  varyings: [{ type: float, name: wave }],
}
vertex { void Vertex(inout VertexInputs vertex) { v_wave = 1.0; } }
fragment { void Surface(inout MaterialInputs material) {} }
'''),
      _throwsFmat('cannot declare a `vertex` block'),
    );
  });

  test('text entries compile on every backend', () async {
    final impellerc = await findImpellerC();
    final temp = Directory.systemTemp.createTempSync('fmat_text');
    try {
      final sources = <String, String>{};
      for (final source in [_lit, _unlit]) {
        final compiled = compileFmat(source, fileName: 'text.fmat');
        final variants = emitFragmentShaderVariants(
          compiled,
          generateShadowVariant: false,
        );
        variants.forEach((entry, glsl) {
          if (entry.contains('Text')) sources[entry] = glsl;
        });
      }
      expect(sources.keys, containsAll(['SignText', 'FlatText']));
      for (final MapEntry(key: entry, value: source) in sources.entries) {
        for (final MapEntry(key: backend, value: define) in _backends.entries) {
          final name = '$entry${backend.replaceAll('-', '_')}';
          final input = File.fromUri(temp.uri.resolve('$name.frag'))
            ..writeAsStringSync(source);
          final result = await Process.run(impellerc.toFilePath(), [
            backend,
            '--input-type=frag',
            '--input=${input.path}',
            '--sl=${temp.uri.resolve('$name.out').toFilePath()}',
            '--spirv=${temp.uri.resolve('$name.spirv').toFilePath()}',
            '--define=$define',
            '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
            '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
            if (backend == '--opengl-es') '--gles-language-version=300',
          ]);
          expect(
            result.exitCode,
            0,
            reason: '$name\n${result.stdout}\n${result.stderr}',
          );
        }
      }
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
