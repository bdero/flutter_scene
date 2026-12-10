/// Runs the link-time variant build against a temporary app, with the real
/// shader compiler.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks/hooks.dart';
// ignore: implementation_imports
import 'package:scene_core/src/generated_assets/generated_assets.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/web/shader_bundle_generated.dart' as fb;
// ignore: implementation_imports
import 'package:scene_world_3d/src/generated_assets/generated_tree.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/link_variants.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';

void _write(Directory root, String path, String contents) => (File.fromUri(
  root.uri.resolve(path),
)..parent.createSync(recursive: true)).writeAsStringSync(contents);

// A usage report with a standard physically based definition and [entries].
String _report(List<String> entries) {
  final constants = [
    {'type': 'string', 'value': 'normal_map'},
    {
      'type': 'string',
      'value': 'packages/scene_world_3d/assets/materials/physically_based.fmat',
    },
    {
      'type': 'set',
      'value': [0],
    },
    for (final entry in entries) {'type': 'string', 'value': entry},
  ];
  return jsonEncode({
    'constants': constants,
    'definitions': [
      {
        'path': [
          {'kind': 'class', 'name': 'FmatMaterial'},
          {
            'disambiguators': ['static'],
            'kind': 'method',
            'name': 'define',
          },
        ],
        'uri': 'package:scene_world_3d/src/material/fmat_material.dart',
      },
      {
        'path': [
          {
            'disambiguators': ['static'],
            'kind': 'method',
            'name': 'markSceneEntryPoint',
          },
        ],
        'uri':
            'package:scene_world_3d/src/shader_variants/'
            'scene_entry_points.dart',
      },
    ],
    'loading_units': [
      {'name': '1'},
    ],
    'uses': {
      'static_calls': [
        {
          'definition_index': 0,
          'uses': [
            {
              'loading_unit_index': 0,
              'named': {'features': 2},
              'positional': [1],
              'type': 'with_arguments',
            },
          ],
        },
        if (entries.isNotEmpty)
          {
            'definition_index': 1,
            'uses': [
              for (var i = 0; i < entries.length; i++)
                {
                  'loading_unit_index': 0,
                  'positional': [3 + i],
                  'type': 'with_arguments',
                },
            ],
          },
      ],
    },
  });
}

void main() {
  late Directory engine;
  late Directory app;
  late Directory build;

  setUp(() {
    engine = Directory.systemTemp.createTempSync('fs_link_engine');
    app = Directory.systemTemp.createTempSync('fs_link_app');
    build = Directory.systemTemp.createTempSync('fs_link_build');
    _write(
      app,
      'pubspec.yaml',
      'name: app\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    // A hook `flutter test` runs in process has no package resolver, so the
    // engine's shaders are found through the package config.
    _write(
      engine,
      '.dart_tool/package_config.json',
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'scene_world_3d',
            'rootUri': Directory.current.absolute.uri
                .resolve('../scene_world_3d/')
                .toString(),
            'packageUri': 'lib/',
          },
        ],
      }),
    );
    // The generic bundle the build hook would have left in the engine's tree.
    _write(
      engine,
      'pubspec.yaml',
      'name: scene_world_3d\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    final tree = GeneratedAssetTree.open(engine.uri, 'scene_world_3d');
    final base = tree.fileUri(
      GeneratedAssetFamily.shaderBundle,
      nameId: 'base',
      extension: '.shaderbundle',
      target: 'metalDesktop',
    );
    File.fromUri(base)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('generic');
    tree
      ..recordFile(
        family: GeneratedAssetFamily.shaderBundle,
        id: 'base',
        uri: base,
        stamp: 'generic one',
        target: 'metalDesktop',
      )
      ..save();
  });

  tearDown(() {
    for (final directory in [engine, app, build]) {
      directory.deleteSync(recursive: true);
    }
  });

  LinkInput input(Object? mode, List<String> entries) {
    _write(build, 'recorded_uses.json', _report(entries));
    final builder = LinkInputBuilder()
      ..setupShared(
        packageRoot: engine.uri,
        packageName: 'scene_world_3d',
        outputDirectoryShared: build.uri.resolve('shared/'),
        outputFile: build.uri.resolve('output.json'),
        userDefines: PackageUserDefines(
          workspacePubspec: PackageUserDefinesSource(
            defines: {'shader_variants': ?mode},
            basePath: app.uri,
          ),
        ),
      )
      ..setupLink(
        assets: const [],
        assetsFromLinking: const [],
        recordedUsesFile: build.uri.resolve('recorded_uses.json'),
      );
    CodeAssetExtension(
      targetArchitecture: Architecture.arm64,
      targetOS: OS.macOS,
      linkModePreference: LinkModePreference.dynamic,
      macOS: MacOSCodeConfig(targetVersion: 13),
    ).setupLinkInput(builder);
    return builder.build();
  }

  GeneratedAssetManifest manifest() => GeneratedAssetManifest.decode(
    File.fromUri(
      app.uri.resolve('$generatedAssetsDirectory/$generatedManifestFileName'),
    ).readAsStringSync(),
  )!;

  List<GeneratedAssetEntry> variantEntries() => [
    for (final entry in manifest().entries)
      if (entry.id == shaderVariantsId) entry,
  ];

  File fileOf(GeneratedAssetEntry entry) =>
      File.fromUri(app.uri.resolve('$generatedAssetsDirectory/${entry.file}'));

  test('an app that does not ask for variants gets none', () async {
    await linkShaderVariants(
      input: input(null, const ['directional_light']),
      output: LinkOutputBuilder(),
    );
    expect(
      Directory.fromUri(
        app.uri.resolve('$generatedAssetsDirectory/'),
      ).existsSync(),
      isFalse,
    );
  });

  test('an unknown setting fails the build', () async {
    await expectLater(
      linkShaderVariants(
        input: input('exhaustive', const []),
        output: LinkOutputBuilder(),
      ),
      throwsArgumentError,
    );
  });

  test(
    'exact builds the planned variants into the app and records them',
    () async {
      final output = LinkOutputBuilder();
      await linkShaderVariants(
        input: input('exact', const ['directional_light']),
        output: output,
      );
      final entries = variantEntries();
      expect(
        {for (final entry in entries) entry.family},
        {
          GeneratedAssetFamily.shaderBundle,
          GeneratedAssetFamily.shaderVariants,
        },
      );
      expect(entries.every((e) => e.owner == 'scene_world_3d'), isTrue);
      expect(entries.every((e) => e.target == 'metalDesktop'), isTrue);

      final index = ShaderVariantIndex.decode(
        fileOf(
          entries.firstWhere(
            (e) => e.family == GeneratedAssetFamily.shaderVariants,
          ),
        ).readAsStringSync(),
      )!;
      // The stamp the tree recorded for the generic bundle.
      expect(
        index.genericStamp,
        GeneratedAssetManifest.decode(
          File.fromUri(
            engine.uri.resolve(
              '$generatedAssetsDirectory/$generatedManifestFileName',
            ),
          ).readAsStringSync(),
        )!.entries.single.stamp,
      );
      expect(
        [for (final v in index.variants) v.entry],
        [
          'Standard_00000420',
          'Standard_00000430',
          'Standard_00000400',
          'Standard_00000410',
        ],
      );

      // Every variant is in the bundle, compiled for this target alone.
      final shaders = fb.ShaderBundle(
        fileOf(
          entries.firstWhere(
            (e) => e.family == GeneratedAssetFamily.shaderBundle,
          ),
        ).readAsBytesSync(),
      ).shaders!;
      expect(
        {for (final shader in shaders) shader.name},
        {for (final v in index.variants) v.entry},
      );
      for (final shader in shaders) {
        expect(shader.metalDesktop, isNotNull);
        expect(shader.metalIos, isNull);
        expect(shader.openglEs, isNull);
        expect(shader.vulkan, isNull);
      }

      // Its outputs are inputs, so a deleted one reruns the hook.
      final dependencies = output.json['dependencies'] as List;
      for (final entry in entries) {
        expect(dependencies, contains(fileOf(entry).uri.toFilePath()));
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('a second run with the same plan compiles nothing, a smaller plan '
      'replaces the bundle, and generic clears it', () async {
    await linkShaderVariants(
      input: input('exact', const ['directional_light']),
      output: LinkOutputBuilder(),
    );
    final bundle = fileOf(
      variantEntries().firstWhere(
        (e) => e.family == GeneratedAssetFamily.shaderBundle,
      ),
    );
    final built = bundle.lastModifiedSync();
    final size = bundle.lengthSync();

    // The other architecture of the same build.
    await linkShaderVariants(
      input: input('exact', const ['directional_light']),
      output: LinkOutputBuilder(),
    );
    expect(bundle.lastModifiedSync(), built);

    // No light, so nothing samples the shadow atlas, and half the variants.
    await linkShaderVariants(
      input: input('exact', const ['ambient_occlusion']),
      output: LinkOutputBuilder(),
    );
    final index = ShaderVariantIndex.decode(
      fileOf(
        variantEntries().firstWhere(
          (e) => e.family == GeneratedAssetFamily.shaderVariants,
        ),
      ).readAsStringSync(),
    )!;
    expect(index.variants, hasLength(2));
    expect(bundle.lengthSync(), lessThan(size));

    // The generic variants already fit an app with no scene feature.
    await linkShaderVariants(
      input: input('exact', const []),
      output: LinkOutputBuilder(),
    );
    expect(variantEntries(), isEmpty);
    expect(bundle.existsSync(), isFalse);

    await linkShaderVariants(
      input: input('exact', const ['ambient_occlusion']),
      output: LinkOutputBuilder(),
    );
    expect(variantEntries(), hasLength(2));
    await linkShaderVariants(
      input: input('generic', const ['ambient_occlusion']),
      output: LinkOutputBuilder(),
    );
    expect(variantEntries(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
