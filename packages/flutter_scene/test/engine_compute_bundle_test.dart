// Builds flutter_scene's compute shader bundle for a WebGPU web build with
// this SDK's impellerc. A bundle that reflects storage buffers (Flutter 3.51
// and newer) gets a WGSL sidecar for every entry. An older one ships without a
// sidecar, which leaves compute off on WebGPU, instead of failing the build.
// The WebGPU backend reads that choice back from the generated index.
//
// ignore_for_file: implementation_imports
@TestOn('vm')
@Timeout(Duration(minutes: 10))
library;

import 'dart:convert';
import 'dart:io';

import 'package:data_assets/data_assets.dart';
import 'package:scene3d/src/fmat/target_shader_bundle.dart';
import 'package:scene3d/src/generated_assets/build_engine_assets.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene3d/src/generated_assets/tint_binary.dart';
import 'package:scene3d/src/generated_assets/wgsl_sidecar.dart';
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks/hooks.dart';

final Uri _engineRoot = Directory.current.absolute.uri.resolve('../scene3d/');

/// The data-asset-only input of a web build, opted into WGSL sidecars.
BuildInput _webGpuInput(Uri packageRoot, String tint) {
  final builder = BuildInputBuilder()
    ..setupShared(
      packageRoot: packageRoot,
      packageName: 'app',
      outputDirectoryShared: packageRoot.resolve('.dart_tool/hook/'),
      outputFile: packageRoot.resolve('.dart_tool/hook/output.json'),
      userDefines: PackageUserDefines(
        workspacePubspec: PackageUserDefinesSource(
          defines: {kWebGpuUserDefine: true, kTintUserDefine: tint},
          basePath: packageRoot,
        ),
      ),
    );
  DataAssetsExtension().setupBuildInput(builder);
  builder.config.setupBuild(linkingEnabled: false);
  builder.setupBuildInput();
  return builder.build();
}

/// The pinned translator, cached where the fmat corpus test caches it, or null
/// on a host with no prebuilt binary.
Future<String?> _tint() async {
  final override = Platform.environment[kTintEnv];
  if (override != null && override.isNotEmpty) return override;
  if (tintHostKey() case final host? when kTintBinaries.containsKey(host)) {
    return resolvePinnedTintBinary(
      Directory.current.uri.resolve('.dart_tool/flutter_scene_tint/'),
    );
  }
  return null;
}

void main() {
  late Directory temp;

  setUp(() {
    temp = Directory.systemTemp.createTempSync('fs_engine_compute');
    File.fromUri(temp.uri.resolve('pubspec.yaml')).writeAsStringSync(
      'name: app\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    // How the hook finds flutter_scene's shaders under flutter test.
    File.fromUri(temp.uri.resolve('.dart_tool/package_config.json'))
      ..createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'configVersion': 2,
          'packages': [
            {
              'name': 'scene3d',
              'rootUri': _engineRoot.toString(),
              'packageUri': 'lib/',
            },
          ],
        }),
      );
  });
  tearDown(() => temp.deleteSync(recursive: true));

  test('the compute bundle builds for WebGPU on any SDK', () async {
    final tint = await _tint();
    if (tint == null) {
      markTestSkipped('No prebuilt flutter_scene_tint for this host.');
      return;
    }
    final input = _webGpuInput(temp.uri, tint);
    final target = shaderBundleTargetKey(input);
    final root = temp.uri.resolve(generatedAssetsEntry);

    GeneratedAssetManifest manifest() => GeneratedAssetManifest.decode(
      File.fromUri(root.resolve(generatedManifestFileName)).readAsStringSync(),
    )!;

    await buildEngineComputeShaderBundle(
      buildInput: input,
      buildOutput: BuildOutputBuilder(),
    );

    final entry = manifest().find(
      GeneratedAssetFamily.shaderBundle,
      'compute',
      target: target,
    );
    expect(entry, isNotNull, reason: 'the bundle ships either way');
    final bundle = File.fromUri(root.resolve(entry!.file));
    final sidecar = File(wgslSidecarPathFor(bundle.path));
    final compiled = fb.ShaderBundle(bundle.readAsBytesSync());
    expect(
      compiled.shaders!.map((shader) => shader.name),
      containsAll([
        'CullInstances',
        'CullInstanceIds',
        'InstanceIdVertex',
        'ReduceInstanceDepth',
      ]),
    );
    final reflectsStorage = compiled.formatVersion >= 3;
    final sidecarEntry = manifest().find(
      GeneratedAssetFamily.wgsl,
      'compute',
      target: target,
    );
    if (reflectsStorage) {
      expect(sidecarEntry, isNotNull);
      final shaders =
          (jsonDecode(sidecar.readAsStringSync()) as Map)['shaders'] as Map;
      final sources =
          jsonDecode(
                File.fromUri(
                  _engineRoot.resolve('shaders/compute.shaderbundle.json'),
                ).readAsStringSync(),
              )
              as Map;
      expect(shaders.keys, unorderedEquals(sources.keys));
    } else {
      expect(sidecarEntry, isNull);
      expect(sidecar.existsSync(), isFalse);
    }

    // A rebuild with nothing changed is fresh, sidecar or not.
    final written = bundle.lastModifiedSync();
    await buildEngineComputeShaderBundle(
      buildInput: input,
      buildOutput: BuildOutputBuilder(),
    );
    expect(bundle.lastModifiedSync(), written);
  });

  group('WebGPU reads compute off the generated index', () {
    // flutter_scene's tree with the engine bundles [bundles] and the
    // sidecars [sidecars], all for the running target.
    GeneratedAssetIndex index({
      Set<String> bundles = const {'base', 'compute'},
      required Set<String> sidecars,
    }) {
      GeneratedAssetEntry entry(GeneratedAssetFamily family, String id) =>
          GeneratedAssetEntry(
            family: family,
            id: id,
            owner: 'scene3d',
            file: '${family.prefix}.$id.$currentShaderTarget',
            stamp: 'x',
            target: currentShaderTarget,
          );
      return GeneratedAssetIndex([
        GeneratedAssetSource(
          keyPrefix: 'packages/scene3d/$generatedAssetsEntry',
          manifest: GeneratedAssetManifest(
            package: 'scene3d',
            entries: [
              for (final id in bundles)
                entry(GeneratedAssetFamily.shaderBundle, id),
              for (final id in sidecars) entry(GeneratedAssetFamily.wgsl, id),
            ],
          ),
        ),
      ]);
    }

    test('on when every engine bundle has a sidecar', () {
      expect(
        engineComputeSidecarLeftOut(index(sidecars: {'base', 'compute'})),
        isFalse,
      );
    });

    test('off when only the compute sidecar was left out', () {
      expect(engineComputeSidecarLeftOut(index(sidecars: {'base'})), isTrue);
      expect(
        engineComputeSidecarLeftOut(
          index(bundles: {'base'}, sidecars: {'base'}),
        ),
        isTrue,
      );
    });

    test('up to the device when the build wrote no engine sidecars', () {
      expect(engineComputeSidecarLeftOut(index(sidecars: {})), isFalse);
      expect(engineComputeSidecarLeftOut(GeneratedAssetIndex.empty), isFalse);
    });
  });
}
