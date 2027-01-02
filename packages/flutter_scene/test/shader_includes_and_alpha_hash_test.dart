@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

// Compiles .fmat materials exercising surface_gradient.glsl, triplanar.glsl,
// and alpha_hash.glsl across OpenGL ES 3.0, Metal, and Vulkan via impellerc.

import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/build_materials.dart'
    show frameworkShaderFilesForTesting;
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat_emitter.dart'
    show materialHasDepthSurface;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

const _backends = ['--opengl-es', '--metal-desktop', '--vulkan'];

const _triplanarAndGradientFmat = '''
material {
  name: "TriplanarRock",
  shading_model: lit,
  parameters: [
    { type: sampler2d, name: albedo_tex, hint: default_white },
    { type: sampler2d, name: normal_tex, hint: default_normal },
    { type: float, name: tile_scale, default: 1.0 },
    { type: float, name: sharpness, default: 4.0 },
  ],
}
fragment {
  #include <triplanar.glsl>

  void Surface(inout MaterialInputs material) {
    vec3 pos = GetWorldPosition();
    vec3 n = GetWorldNormal();
    vec4 tex = SampleTriplanar(
        albedo_tex, pos, n, material_params.tile_scale,
        material_params.sharpness);
    vec3 perturbed = SampleTriplanarNormal(
        normal_tex, pos, n, material_params.tile_scale,
        material_params.sharpness, 1.0);
    vec3 height_grad = SurfaceGradientFromHeight(perturbed, pos, tex.r);
    material.base_color = vec4(tex.rgb, 1.0);
    material.normal = ResolveSurfaceGradient(perturbed, height_grad, 0.25);
    PrepareMaterial(material);
  }
}
''';

const _alphaHashFmat = '''
material {
  name: "HashedFoliage",
  shading_model: lit,
  blending: opaque,
  alpha_hash: true,
  parameters: [
    { type: float, name: opacity, default: 0.5 },
  ],
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.3, 0.7, 0.2, material_params.opacity);
    PrepareMaterial(material);
  }
}
''';

void main() {
  test(
    'surface_gradient, triplanar, and alpha_hash compile on all backends',
    () async {
      final impellerc = await findImpellerC();
      final temp = Directory.systemTemp.createTempSync('shader_includes');
      try {
        final triParsed = parseFmat(_triplanarAndGradientFmat);
        final hashParsed = parseFmat(_alphaHashFmat);
        expect(hashParsed.alphaHash, isTrue);
        expect(materialHasDepthSurface(hashParsed), isTrue);

        final sources = <String, String>{
          'triplanar_lit': emitFragmentGlsl(triParsed),
          'alpha_hash_lit': emitFragmentGlsl(hashParsed),
          'alpha_hash_depth': emitFragmentGlsl(
            hashParsed,
            depthSurface: DepthSurfaceKind.linearDepth,
          ),
          'alpha_hash_shadow': emitFragmentGlsl(
            hashParsed,
            depthSurface: DepthSurfaceKind.shadow,
          ),
        };

        expect(sources['alpha_hash_lit'], contains('ApplyAlphaHash('));
        expect(sources['alpha_hash_shadow'], contains('ApplyAlphaHash('));

        for (final entry in sources.entries) {
          for (final backend in _backends) {
            final tag = '${entry.key}${backend.replaceAll('-', '_')}';
            final input = File.fromUri(temp.uri.resolve('$tag.frag'))
              ..writeAsStringSync(entry.value);
            final result = await Process.run(impellerc.toFilePath(), [
              backend,
              '--input-type=frag',
              '--input=${input.path}',
              '--sl=${temp.uri.resolve('$tag.out').toFilePath()}',
              '--spirv=${temp.uri.resolve('$tag.spirv').toFilePath()}',
              '--reflection-json=${temp.uri.resolve('$tag.json').toFilePath()}',
              '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
              '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
              if (backend == '--opengl-es') '--gles-language-version=300',
            ]);
            expect(
              result.exitCode,
              0,
              reason: '$tag\n${result.stdout}\n${result.stderr}',
            );
          }
        }
      } finally {
        temp.deleteSync(recursive: true);
      }
    },
  );

  test(
    'fmat rejects alpha_hash with non-opaque blending or alpha_to_coverage',
    () {
      expect(
        () => parseFmat('''
material { name: "Bad", blending: alpha, alpha_hash: true }
fragment { void Surface(inout MaterialInputs material) { PrepareMaterial(material); } }
'''),
        throwsA(isA<FmatException>()),
      );
      expect(
        () => parseFmat('''
material { name: "Both", blending: opaque, alpha_hash: true, alpha_to_coverage: true }
fragment { void Surface(inout MaterialInputs material) { PrepareMaterial(material); } }
'''),
        throwsA(isA<FmatException>()),
      );
    },
  );

  test('AlphaMode.hash stays in the opaque depth-masked pass', () {
    final pbr = PhysicallyBasedMaterial()
      ..alphaMode = AlphaMode.hash
      ..baseColorFactor = Vector4(1, 1, 1, 0.4);
    expect(pbr.isOpaque(), isTrue);
    expect(pbr.depthAlphaMasked, isTrue);

    final unlit = UnlitMaterial()
      ..alphaMode = AlphaMode.hash
      ..baseColorFactor = Vector4(1, 1, 1, 0.4);
    expect(unlit.isOpaque(), isTrue);
    expect(unlit.depthAlphaMasked, isTrue);
  });

  test(
    'every included framework .glsl shader is listed in _frameworkShaderFiles',
    () {
      final listed = frameworkShaderFilesForTesting.toSet();
      final includePattern = RegExp(r'#include\s*<([a-zA-Z0-9_]+\.glsl)>');
      final shaderFiles = Directory('shaders')
          .listSync()
          .whereType<File>()
          .where(
            (f) =>
                f.path.endsWith('.glsl') ||
                f.path.endsWith('.frag') ||
                f.path.endsWith('.vert'),
          );
      final existingGlsl = Directory('shaders')
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .where((name) => name.endsWith('.glsl'))
          .toSet();
      final included = <String>{};
      for (final file in shaderFiles) {
        for (final match in includePattern.allMatches(
          file.readAsStringSync(),
        )) {
          final name = match.group(1)!;
          if (existingGlsl.contains(name)) {
            included.add(name);
          }
        }
      }
      final emitterSrc = File(
        'lib/src/fmat/fmat_emitter.dart',
      ).readAsStringSync();
      for (final match in includePattern.allMatches(emitterSrc)) {
        final name = match.group(1)!;
        if (existingGlsl.contains(name)) {
          included.add(name);
        }
      }
      final missing = included.difference(listed).toList()..sort();
      expect(
        missing,
        isEmpty,
        reason:
            'Missing from _frameworkShaderFiles in build_materials.dart: $missing',
      );
    },
  );
}
