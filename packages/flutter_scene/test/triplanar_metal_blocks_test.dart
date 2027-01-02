// A triplanar entry reads no slot by UVs, so a backend whose compiler drops
// an unread block leaves the texture transforms out of it, and binding them
// there throws. The material binds that block behind a check and every
// other one without asking, so this pins that it is the only one to go.
@TestOn('vm')
@Timeout(Duration(minutes: 5))
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_gpu_shaders/build.dart'
    show shaderBundleImpellercArguments;
import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/build_engine_assets.dart'
    show engineGlesLanguageVersion;
// ignore: implementation_imports
import 'package:scene_3d/src/generated_assets/standard_entries.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as bundle;

import 'support/engine_manifest.dart';
import 'support/engine_root_io.dart';

void main() async {
  Uri? impellerc;
  try {
    impellerc = await findImpellerC();
  } catch (_) {
    impellerc = null;
  }

  test(
    'on Metal a triplanar lit entry loses only the texture transforms',
    () async {
      enterEngineRoot();
      final temp = Directory.systemTemp.createTempSync('triplanar_blocks');
      addTearDown(() => temp.deleteSync(recursive: true));
      // Each triplanar lit entry beside the plain entry of the same variant.
      final triplanarEntries = standardManifestEntries('triplanar');
      final plainEntries = standardManifestEntries('base');
      final pairs = {
        for (final name in triplanarEntries.keys)
          name: name.replaceFirst('Triplanar', ''),
      };
      final manifest = <String, Object?>{
        for (final MapEntry(key: triplanar, value: plain) in pairs.entries) ...{
          triplanar: {
            'type': 'fragment',
            'file': engineEntryFile(
              triplanar,
              triplanarEntries[triplanar]! as Map,
              temp,
            ),
          },
          plain: {
            'type': 'fragment',
            'file': engineEntryFile(plain, plainEntries[plain]! as Map, temp),
          },
        },
      };
      final output = File.fromUri(temp.uri.resolve('out.shaderbundle'));
      final shaders = Directory('shaders').absolute.uri;
      final run = await Process.run(
        impellerc!.toFilePath(),
        shaderBundleImpellercArguments(
          outputBundleFilePath: output.uri,
          manifestJson: jsonEncode(manifest),
          manifestDirectory: temp.uri,
          shaderLibDirectory: impellerc.resolve('./shader_lib/'),
          includeDirectories: [shaders],
          glesLanguageVersion: engineGlesLanguageVersion,
        ),
        workingDirectory: temp.path,
      );
      expect(run.exitCode, 0, reason: '${run.stdout}${run.stderr}');
      final compiled = {
        for (final shader
            in bundle.ShaderBundle(output.readAsBytesSync()).shaders ??
                const <bundle.Shader>[])
          shader.name!: shader,
      };
      // The compiler keeps a block or sampler it dropped in the listing,
      // with this in place of its binding, and the engine leaves those out.
      const optimizedOut = 0xFFFFFFFF;
      Set<String> blocks(bundle.BackendShader shader) => {
        for (final block in shader.uniformStructs ?? const [])
          if (block.extRes0 != optimizedOut) block.name!,
      };
      Set<String> textures(bundle.BackendShader shader) => {
        for (final texture in shader.uniformTextures ?? const [])
          if (texture.extRes0 != optimizedOut) texture.name!,
      };
      expect(pairs, hasLength(8));
      for (final (backend, of)
          in <(String, bundle.BackendShader? Function(bundle.Shader))>[
            ('Metal desktop', (s) => s.metalDesktop),
            ('Metal iOS', (s) => s.metalIos),
          ]) {
        for (final MapEntry(key: triplanar, value: plain) in pairs.entries) {
          final a = of(compiled[plain]!)!, b = of(compiled[triplanar]!)!;
          expect(blocks(a).difference(blocks(b)), {
            'TextureTransforms',
          }, reason: '$backend blocks $triplanar lost');
          expect(blocks(b).difference(blocks(a)), {
            'TriplanarInfo',
          }, reason: '$backend blocks $triplanar gained');
          expect(textures(b), textures(a), reason: '$backend $triplanar');
        }
      }
    },
    skip: impellerc == null ? 'impellerc not found in the SDK cache' : false,
  );
}
