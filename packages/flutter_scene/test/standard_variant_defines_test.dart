// Checks that the standard lit entries the build writes by hand are what the
// feature registry's defines give, so one can replace the other.
@TestOn('vm')
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_gpu_shaders/build.dart';
import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:scene_world_3d/src/material/shader_features.dart';

const _wrappers = <String, String>{
  'StandardFragment': 'flutter_scene_standard.frag',
  'StandardCubeFragment': 'flutter_scene_standard_cube.frag',
  'StandardNoShadowFragment': 'flutter_scene_standard_no_shadow.frag',
  'StandardNoShadowCubeFragment': 'flutter_scene_standard_no_shadow_cube.frag',
  'StandardLeanFragment': 'flutter_scene_standard_lean.frag',
  'StandardLeanCubeFragment': 'flutter_scene_standard_lean_cube.frag',
  'StandardLeanNoShadowFragment': 'flutter_scene_standard_lean_no_shadow.frag',
  'StandardLeanNoShadowCubeFragment':
      'flutter_scene_standard_lean_no_shadow_cube.frag',
  'StandardLightmapFragment': 'flutter_scene_standard_lightmap.frag',
  'StandardLightmapCubeFragment': 'flutter_scene_standard_lightmap_cube.frag',
  'StandardLightmapNoShadowFragment':
      'flutter_scene_standard_lightmap_no_shadow.frag',
  'StandardLightmapNoShadowCubeFragment':
      'flutter_scene_standard_lightmap_no_shadow_cube.frag',
  'StandardLightmapLeanFragment': 'flutter_scene_standard_lean_lightmap.frag',
  'StandardLightmapLeanCubeFragment':
      'flutter_scene_standard_lean_lightmap_cube.frag',
  'StandardLightmapLeanNoShadowFragment':
      'flutter_scene_standard_lean_lightmap_no_shadow.frag',
  'StandardLightmapLeanNoShadowCubeFragment':
      'flutter_scene_standard_lean_lightmap_no_shadow_cube.frag',
  'StandardParallaxFragment': 'flutter_scene_standard_parallax.frag',
  'StandardParallaxCubeFragment': 'flutter_scene_standard_parallax_cube.frag',
  'StandardParallaxNoShadowFragment':
      'flutter_scene_standard_parallax_no_shadow.frag',
  'StandardParallaxNoShadowCubeFragment':
      'flutter_scene_standard_parallax_no_shadow_cube.frag',
  'StandardParallaxLeanFragment': 'flutter_scene_standard_parallax_lean.frag',
  'StandardParallaxLeanCubeFragment':
      'flutter_scene_standard_parallax_lean_cube.frag',
  'StandardParallaxLeanNoShadowFragment':
      'flutter_scene_standard_parallax_lean_no_shadow.frag',
  'StandardParallaxLeanNoShadowCubeFragment':
      'flutter_scene_standard_parallax_lean_no_shadow_cube.frag',
  'StandardTextFragment': 'flutter_scene_standard_text.frag',
  'StandardTextCubeFragment': 'flutter_scene_standard_text_cube.frag',
  'StandardTextNoShadowFragment': 'flutter_scene_standard_text_no_shadow.frag',
  'StandardTextNoShadowCubeFragment':
      'flutter_scene_standard_text_no_shadow_cube.frag',
};

bool _sameBytes(List<int> a, List<int> b) {
  if (a.length != b.length) return false;
  for (var i = 0; i < a.length; i++) {
    if (a[i] != b[i]) return false;
  }
  return true;
}

void main() {
  test(
    'each standard entry compiles to the same SPIR-V from its key\'s defines',
    () async {
      final shaders = Directory.current.uri.resolve('shaders/');
      final variants = {
        for (final (prefix, material) in [
          ('Standard', 0),
          ('StandardLightmap', ShaderFeature3D.lightmap.bit),
          ('StandardParallax', ShaderFeature3D.parallaxOcclusion.bit),
        ])
          for (final variant in standardFragmentVariants(prefix, material))
            variant.name: variant.features,
      };
      expect(variants.keys.toSet(), _wrappers.keys.toSet());

      final impellerc = await findImpellerC();
      final temp = Directory.systemTemp.createTempSync('standard_equivalence');
      final names = variants.keys.toList();
      final cores = Platform.numberOfProcessors;
      final chunk = (names.length / cores).ceil().clamp(1, names.length);
      final results = <String, (fb.Shader, fb.Shader)>{};
      await Future.wait([
        for (var start = 0; start < names.length; start += chunk)
          () async {
            final dir = Directory.fromUri(temp.uri.resolve('$start/'))
              ..createSync();
            final manifest = <String, Object?>{};
            final part = names.sublist(
              start,
              (start + chunk).clamp(0, names.length),
            );
            for (final name in part) {
              final defines = standardVariantDefines(variants[name]!);
              File.fromUri(
                dir.uri.resolve('${name}_generated.frag'),
              ).writeAsStringSync(
                '${[for (final d in defines) '#define $d\n'].join()}'
                '#include <flutter_scene_standard.frag>\n',
              );
              File.fromUri(
                dir.uri.resolve('${name}_wrapper.frag'),
              ).writeAsStringSync('#include <${_wrappers[name]}>\n');
              manifest['${name}_generated'] = {
                'type': 'fragment',
                'file': '${name}_generated.frag',
              };
              manifest['${name}_wrapper'] = {
                'type': 'fragment',
                'file': '${name}_wrapper.frag',
              };
            }
            final out = dir.uri.resolve('out.shaderbundle');
            final result = await Process.run(
              impellerc.toFilePath(),
              shaderBundleImpellercArguments(
                outputBundleFilePath: out,
                manifestJson: jsonEncode(manifest),
                manifestDirectory: dir.uri,
                shaderLibDirectory: impellerc.resolve('./shader_lib'),
                includeDirectories: [shaders],
                glesLanguageVersion: 300,
              ),
              workingDirectory: dir.path,
            );
            expect(result.exitCode, 0, reason: '${result.stderr}');
            final bundle = fb.ShaderBundle(File.fromUri(out).readAsBytesSync());
            final byName = {for (final s in bundle.shaders!) s.name!: s};
            for (final name in part) {
              results[name] = (
                byName['${name}_generated']!,
                byName['${name}_wrapper']!,
              );
            }
          }(),
      ]);
      temp.deleteSync(recursive: true);

      // The SPIR-V is the comparison. The OpenGL ES and Metal sources made
      // from it differ in the numbers of their temporaries, which shift with
      // the count of included files, and in names taken from the file's.
      final differing = <String>[
        for (final MapEntry(key: name, value: (generated, wrapper))
            in results.entries)
          if (!_sameBytes(generated.vulkan!.shader!, wrapper.vulkan!.shader!))
            name,
      ];
      expect(differing, isEmpty);
    },
  );
}
