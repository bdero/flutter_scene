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
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/generated_tree.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/link_variants.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/plan_report.dart';
// ignore: implementation_imports
import 'package:scene3d/src/shader_variants/variant_index.dart';

void _write(Directory root, String path, String contents) => (File.fromUri(
  root.uri.resolve(path),
)..parent.createSync(recursive: true)).writeAsStringSync(contents);

// A usage report with a definition of [source] listing [features] and the
// entry points [entries].
String _report(
  List<String> entries, {
  List<String> features = const ['normal_map'],
  String source = 'packages/scene3d/assets/materials/physically_based.fmat',
}) {
  final constants = [
    {'type': 'string', 'value': source},
    for (final feature in features) {'type': 'string', 'value': feature},
    {
      'type': 'set',
      'value': [for (var i = 0; i < features.length; i++) 1 + i],
    },
    for (final entry in entries) {'type': 'string', 'value': entry},
  ];
  final firstEntry = features.length + 2;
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
        'uri': 'package:scene3d/src/material/fmat_material.dart',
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
            'package:scene3d/src/shader_variants/'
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
              'named': {'features': features.length + 1},
              'positional': [0],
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
                  'positional': [firstEntry + i],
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
            'name': 'scene3d',
            'rootUri': Directory.current.absolute.uri
                .resolve('../scene3d/')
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
      'name: scene3d\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    final tree = GeneratedAssetTree.open(engine.uri, 'scene3d');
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
      // And the one a web build would have.
      ..recordFile(
        family: GeneratedAssetFamily.shaderBundle,
        id: 'base',
        uri: base,
        stamp: 'generic one',
        target: 'openglEs',
      )
      ..save();
  });

  tearDown(() {
    for (final directory in [engine, app, build]) {
      directory.deleteSync(recursive: true);
    }
  });

  LinkInput input(
    Object? mode,
    List<String> entries, {
    List<String> features = const ['normal_map'],
    String? source,
    Uri? shared,
    Map<String, Object> defines = const {},
    bool web = false,
  }) {
    _write(
      build,
      'recorded_uses.json',
      source == null
          ? _report(entries, features: features)
          : _report(entries, features: features, source: source),
    );
    final builder = LinkInputBuilder()
      ..setupShared(
        packageRoot: engine.uri,
        packageName: 'scene3d',
        outputDirectoryShared: shared ?? build.uri.resolve('shared/'),
        outputFile: build.uri.resolve('output.json'),
        userDefines: PackageUserDefines(
          workspacePubspec: PackageUserDefinesSource(
            defines: {'shader_variants': ?mode, ...defines},
            basePath: app.uri,
          ),
        ),
      )
      ..setupLink(
        assets: const [],
        assetsFromLinking: const [],
        recordedUsesFile: build.uri.resolve('recorded_uses.json'),
      );
    // A web build has no code assets, and so names no target OS.
    if (web) return builder.build();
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

  group('with no setting', () {
    // Where a build of the app keeps its hooks' shared outputs.
    Uri underApp() => (Directory.fromUri(
      app.uri.resolve('.dart_tool/hooks_runner/shared/scene3d/link/x/'),
    )..createSync(recursive: true)).uri;

    test('an app set up to ship generated assets gets variants', () async {
      await linkShaderVariants(
        input: input(null, const ['directional_light'], shared: underApp()),
        output: LinkOutputBuilder(),
      );
      expect(
        {for (final entry in variantEntries()) entry.family},
        {
          GeneratedAssetFamily.shaderBundle,
          GeneratedAssetFamily.shaderVariants,
        },
      );
    }, timeout: const Timeout(Duration(minutes: 5)));

    test('an app whose pubspec lists no generated assets is left alone, and '
        'its build does not fail', () async {
      _write(app, 'pubspec.yaml', 'name: app\n');
      final shared = underApp();
      expect(
        impliedShaderVariantsApp(
          input(null, const ['directional_light'], shared: shared),
        ),
        isNull,
      );
      final output = LinkOutputBuilder();
      await linkShaderVariants(
        input: input(null, const ['directional_light'], shared: shared),
        output: output,
      );
      expect(
        Directory.fromUri(
          app.uri.resolve('$generatedAssetsDirectory/'),
        ).existsSync(),
        isFalse,
      );
      // Adding the entry has to run the hook again.
      expect(
        LinkOutput(output.json).dependencies,
        contains(app.uri.resolve('pubspec.yaml')),
      );
    });

    test('a workspace root is left alone until it names its app', () async {
      final workspace = Directory.systemTemp.createTempSync('fs_link_ws');
      addTearDown(() => workspace.deleteSync(recursive: true));
      _write(
        workspace,
        'pubspec.yaml',
        'name: _\nworkspace:\n  - app\nflutter:\n  assets:\n'
            '    - $generatedAssetsEntry\n',
      );
      final shared = (Directory.fromUri(
        workspace.uri.resolve('.dart_tool/hooks_runner/shared/x/'),
      )..createSync(recursive: true)).uri;
      expect(
        impliedShaderVariantsApp(
          input(null, const ['directional_light'], shared: shared),
        ),
        isNull,
      );
      expect(
        impliedShaderVariantsApp(
          input(
            null,
            const ['directional_light'],
            shared: shared,
            defines: const {'shader_variants_app': './'},
          ),
        )?.toFilePath(),
        app.uri.toFilePath(),
      );
    });

    test('a problem leaves the app on the generic variants and says so in '
        'the report, where asking for exact fails the build', () async {
      final shared = underApp();
      final output = LinkOutputBuilder();
      Future<void> link(Object? mode) {
        final linkInput = input(mode, const [
          'directional_light',
        ], shared: shared);
        File.fromUri(
          build.uri.resolve('recorded_uses.json'),
        ).writeAsStringSync('not json');
        return linkShaderVariants(input: linkInput, output: output);
      }

      await expectLater(link('exact'), throwsA(anything));
      await link(null);
      expect(
        LinkOutput(output.json).dependencies,
        contains(app.uri.resolve('pubspec.yaml')),
      );
      final report =
          (jsonDecode(
                    Directory.fromUri(app.uri.resolve('.dart_tool/'))
                        .listSync(recursive: true)
                        .whereType<File>()
                        .singleWhere((f) => f.path.endsWith('shader_plan.json'))
                        .readAsStringSync(),
                  )
                  as Map)
              .cast<String, Object?>();
      expect(report['error'], isA<String>());
      expect(shaderPlanNotes(report), hasLength(1));
      expect(describeShaderPlan(report), contains('No variants were built'));
    });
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
      expect(entries.every((e) => e.owner == 'scene3d'), isTrue);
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
        )!.entries.first.stamp,
      );
      expect(
        [for (final v in index.variants) v.entry],
        // The ones that sample the shadow atlas carry the sun's shadow
        // paths and leave spot shadows out.
        [
          'Standard_0003c420',
          'Standard_0003c430',
          'Standard_00020400',
          'Standard_00020410',
          // The shadowed ones once more, with cascades that cross-fade.
          'Standard_0203c420',
          'Standard_0203c430',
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

      // Its outputs are not inputs, since a dependency written during a
      // build makes the tool run that build twice.
      final dependencies = output.json['dependencies'] as List;
      for (final entry in entries) {
        expect(dependencies, isNot(contains(fileOf(entry).uri.toFilePath())));
      }
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test(
    'the generic bundle is read from the engine tree the hook is given',
    () async {
      // The package whose build hook compiled the engine's shaders is not
      // the one whose link hook builds the variants.
      final builder = Directory.systemTemp.createTempSync('fs_link_builder');
      addTearDown(() => builder.deleteSync(recursive: true));
      Directory.fromUri(
        engine.uri.resolve('$generatedAssetsDirectory/'),
      ).renameSync(
        Directory.fromUri(builder.uri.resolve(generatedAssetsDirectory)).path,
      );

      await linkShaderVariants(
        input: input('exact', const ['directional_light']),
        output: LinkOutputBuilder(),
      );
      expect(variantEntries(), isEmpty);

      await linkShaderVariants(
        input: input('exact', const ['directional_light']),
        output: LinkOutputBuilder(),
        engineTree: builder.uri,
      );
      expect(variantEntries(), isNotEmpty);
    },
    timeout: const Timeout(Duration(minutes: 5)),
  );

  test('a physical material gets variants of its own shader, recorded beside '
      'the bundle that holds the generic ones', () async {
    // The engine's source, and the bundle its build hook would have left.
    const source = 'assets/materials/physical_opaque.fmat';
    _write(engine, source, File('../scene3d/$source').readAsStringSync());
    final tree = GeneratedAssetTree.open(engine.uri, 'scene3d');
    final physical = tree.fileUri(
      GeneratedAssetFamily.material,
      nameId: 'physical',
      extension: '.shaderbundle',
      target: 'metalDesktop',
    );
    File.fromUri(physical)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync('generic');
    tree
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: 'physical#shaderbundle',
        uri: physical,
        stamp: 'physical one',
        target: 'metalDesktop',
      )
      ..save();

    final output = LinkOutputBuilder();
    await linkShaderVariants(
      input: input(
        'exact',
        const ['ambient_occlusion'],
        features: const ['normal_map', 'clearcoat'],
      ),
      output: output,
    );
    final entries = variantEntries();
    final index = ShaderVariantIndex.decode(
      fileOf(
        entries.firstWhere(
          (e) => e.family == GeneratedAssetFamily.shaderVariants,
        ),
      ).readAsStringSync(),
    )!;
    // The stamp the tree recorded for the physical bundle.
    expect(index.materialStamps, {
      'physical': GeneratedAssetManifest.decode(
        File.fromUri(
          engine.uri.resolve(
            '$generatedAssetsDirectory/$generatedManifestFileName',
          ),
        ).readAsStringSync(),
      )!.entries.firstWhere((e) => e.id == 'physical#shaderbundle').stamp,
    });
    expect(
      [for (final v in index.variants) (v.entry, v.family, v.beside)],
      [
        ('PhysicalOpaque_00080400', 'PhysicalOpaque', 'physical'),
        ('PhysicalOpaque_00080410', 'PhysicalOpaque', 'physical'),
      ],
    );
    final shaders = fb.ShaderBundle(
      fileOf(
        entries.firstWhere(
          (e) => e.family == GeneratedAssetFamily.shaderBundle,
        ),
      ).readAsBytesSync(),
    ).shaders!;
    expect(
      {for (final shader in shaders) shader.name},
      {'PhysicalOpaque_00080400', 'PhysicalOpaque_00080410'},
    );
    // The source is an input, so editing it reruns the hook.
    expect(
      output.json['dependencies'],
      contains(engine.uri.resolve(source).toFilePath()),
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test('a physical variant is left out when the bundle it stands beside was '
      'not built', () async {
    const source = 'assets/materials/physical_opaque.fmat';
    _write(engine, source, File('../scene3d/$source').readAsStringSync());
    await linkShaderVariants(
      input: input(
        'exact',
        const ['ambient_occlusion'],
        features: const ['normal_map', 'clearcoat'],
      ),
      output: LinkOutputBuilder(),
    );
    expect(variantEntries(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 5)));

  test("an app's own material gets variants for its definition, recorded "
      'beside the bundle the app built', () async {
    const source = 'shaders/glow.fmat';
    // It includes GLSL of the app's own, from a directory the index names.
    _write(
      app,
      source,
      File(
        '../flutter_scene/test/fmat_corpus/features.fmat',
      ).readAsStringSync().replaceFirst(
        'fragment {',
        'fragment {\n  #include <app_shared.glsl>\n',
      ),
    );
    _write(app, 'glsl/app_shared.glsl', 'float AppShared() { return 1.0; }\n');
    // What the app's build hook would have left in its tree.
    final tree = GeneratedAssetTree.open(app.uri, 'app');
    final index = tree.fileUri(
      GeneratedAssetFamily.material,
      nameId: 'materials',
      extension: '.index.json',
      target: 'metalDesktop',
    );
    final bundle = tree.fileUri(
      GeneratedAssetFamily.material,
      nameId: 'materials',
      extension: '.shaderbundle',
      target: 'metalDesktop',
    );
    File.fromUri(index)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'schema': 2,
          'package': 'app',
          'bundleName': 'materials',
          'defines': <String>[],
          'includeDirectories': ['./glsl/'],
          'materials': {
            'CorpusFeatures': {'entryName': 'CorpusFeatures', 'source': source},
          },
        }),
      );
    File.fromUri(bundle).writeAsStringSync('generic');
    tree
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: 'materials',
        uri: index,
        stamp: 'materials one',
        owner: 'app',
        target: 'metalDesktop',
      )
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: 'materials#shaderbundle',
        uri: bundle,
        stamp: 'materials one',
        owner: 'app',
        target: 'metalDesktop',
      )
      ..save();

    final output = LinkOutputBuilder();
    await linkShaderVariants(
      input: input(
        'exact',
        const ['ambient_occlusion'],
        features: const ['rim'],
        source: source,
      ),
      output: output,
    );
    final entries = variantEntries();
    final variants = ShaderVariantIndex.decode(
      fileOf(
        entries.firstWhere(
          (e) => e.family == GeneratedAssetFamily.shaderVariants,
        ),
      ).readAsStringSync(),
    )!;
    expect(variants.materialStamps, {
      'app/materials': manifest().entries
          .firstWhere((e) => e.id == 'materials#shaderbundle')
          .stamp,
    });
    expect(
      [
        for (final v in variants.variants)
          (v.entry, v.family, v.beside, v.besidePackage),
      ],
      [
        (
          'CorpusFeatures_d0_00000400',
          'app/shaders/glow[rim]',
          'materials',
          'app',
        ),
        (
          'CorpusFeatures_d0_00000410',
          'app/shaders/glow[rim]',
          'materials',
          'app',
        ),
      ],
    );
    // Both compiled and passed the lint, with the parameter block and the
    // sampler the runtime binds still declared.
    final shaders = fb.ShaderBundle(
      fileOf(
        entries.firstWhere(
          (e) => e.family == GeneratedAssetFamily.shaderBundle,
        ),
      ).readAsBytesSync(),
    ).shaders!;
    expect(
      {for (final shader in shaders) shader.name},
      {'CorpusFeatures_d0_00000400', 'CorpusFeatures_d0_00000410'},
    );
    // The source is an input, so editing it reruns the hook, and so is the
    // bundle the variants stand beside, which another material's edit
    // rebuilds.
    expect(
      output.json['dependencies'],
      containsAll([app.uri.resolve(source).toFilePath(), bundle.toFilePath()]),
    );
  }, timeout: const Timeout(Duration(minutes: 5)));

  test("a variant the lint rejects is left out and the build's report says "
      'why, on a run that reuses its outputs too', () async {
    const source = 'shaders/early.fmat';
    // A derivative after an early return reads as zero on Direct3D.
    _write(app, source, '''
material {
  name: "EarlyReturn",
  shading_model: lit,
  parameters: [
    { name: "tint", type: vec4, default: [1.0, 1.0, 1.0, 1.0] },
  ],
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = material_params.tint;
    if (GetUV0().x > 0.5) {
      PrepareMaterial(material);
      return;
    }
    material.roughness = clamp(length(dFdx(GetUV0())) * 100.0, 0.05, 1.0);
    PrepareMaterial(material);
  }
}
''');
    final tree = GeneratedAssetTree.open(app.uri, 'app');
    final index = tree.fileUri(
      GeneratedAssetFamily.material,
      nameId: 'materials',
      extension: '.index.json',
      target: 'metalDesktop',
    );
    final bundle = tree.fileUri(
      GeneratedAssetFamily.material,
      nameId: 'materials',
      extension: '.shaderbundle',
      target: 'metalDesktop',
    );
    File.fromUri(index)
      ..parent.createSync(recursive: true)
      ..writeAsStringSync(
        jsonEncode({
          'schema': 2,
          'package': 'app',
          'bundleName': 'materials',
          'defines': <String>[],
          'materials': {
            'EarlyReturn': {'entryName': 'EarlyReturn', 'source': source},
          },
        }),
      );
    File.fromUri(bundle).writeAsStringSync('generic');
    tree
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: 'materials',
        uri: index,
        stamp: 'materials one',
        owner: 'app',
        target: 'metalDesktop',
      )
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: 'materials#shaderbundle',
        uri: bundle,
        stamp: 'materials one',
        owner: 'app',
        target: 'metalDesktop',
      )
      ..save();

    Map<String, Object?> report() =>
        (jsonDecode(
                  build
                      .listSync(recursive: true)
                      .whereType<File>()
                      .singleWhere((f) => f.path.endsWith('shader_plan.json'))
                      .readAsStringSync(),
                )
                as Map)
            .cast<String, Object?>();

    for (final run in ['first', 'reused']) {
      // A build runs the hook once for each architecture, each with its own
      // report, so the reused run finds none from the first.
      for (final file in build.listSync(recursive: true).whereType<File>()) {
        if (file.path.endsWith('shader_plan.json')) file.deleteSync();
      }
      await linkShaderVariants(
        input: input(
          'exact',
          const ['ambient_occlusion'],
          features: const [],
          source: source,
        ),
        output: LinkOutputBuilder(),
      );
      final shipped = ShaderVariantIndex.decode(
        fileOf(
          variantEntries().firstWhere(
            (e) => e.family == GeneratedAssetFamily.shaderVariants,
          ),
        ).readAsStringSync(),
      )!;
      expect(
        [
          for (final v in shipped.variants)
            if (v.entry.startsWith('EarlyReturn')) v.entry,
        ],
        isEmpty,
        reason: run,
      );
      // The app says so itself in a profile build, from one line a material.
      expect(
        shipped.attention.single,
        allOf(
          startsWith('No variant of app/shaders/early[] is in the app'),
          contains('screen-space derivative'),
        ),
        reason: run,
      );
      final leftOut = shaderPlanLeftOut(report());
      expect(leftOut, isNotEmpty, reason: run);
      expect(
        leftOut.keys,
        everyElement(startsWith('EarlyReturn_')),
        reason: run,
      );
      expect(
        leftOut.values,
        everyElement(contains(contains('screen-space derivative'))),
        reason: run,
      );
      expect(
        describeShaderPlan(report()),
        contains('Variants left out (${leftOut.length})'),
        reason: run,
      );
    }
  }, timeout: const Timeout(Duration(minutes: 5)));

  test(
    "an app's material whose bundle recorded no defines gets no variants",
    () async {
      const source = 'shaders/glow.fmat';
      _write(
        app,
        source,
        File(
          '../flutter_scene/test/fmat_corpus/features.fmat',
        ).readAsStringSync(),
      );
      await linkShaderVariants(
        input: input(
          'exact',
          const ['ambient_occlusion'],
          features: const ['rim'],
          source: source,
        ),
        output: LinkOutputBuilder(),
      );
      expect(variantEntries(), isEmpty);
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

    // The generic variants already fit an app that can reach everything, once
    // it cross-fades no cascades.
    await linkShaderVariants(
      input: input(
        'exact',
        const [
          'directional_light',
          'point_light',
          'spot_light',
          'area_light',
          'ambient_occlusion',
          'global_illumination',
          'environment_settings',
          'reflection_probe',
          'parallax_box',
        ],
        defines: const {
          'lighting_features': {'cascade_blending': false},
        },
      ),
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

  test('a web build writes one chunk a variant, and a smaller plan drops the '
      'chunks it no longer has', () async {
    List<GeneratedAssetEntry> chunks() => [
      for (final entry in manifest().entries)
        if (entry.family == GeneratedAssetFamily.shaderBundle &&
            entry.id.startsWith('$shaderVariantsId#'))
          entry,
    ];
    List<String> indexed() => [
      for (final variant in ShaderVariantIndex.decode(
        fileOf(
          variantEntries().firstWhere(
            (e) => e.family == GeneratedAssetFamily.shaderVariants,
          ),
        ).readAsStringSync(),
      )!.variants)
        variant.entry,
    ];

    await linkShaderVariants(
      input: input('exact', const ['directional_light'], web: true),
      output: LinkOutputBuilder(),
    );
    expect(indexed(), hasLength(6));
    expect(
      {for (final chunk in chunks()) chunk.id},
      {for (final entry in indexed()) '$shaderVariantsId#$entry'},
    );
    // The part every page loads holds none of them.
    final core = fileOf(
      variantEntries().firstWhere(
        (e) => e.family == GeneratedAssetFamily.shaderBundle,
      ),
    );
    expect(fb.ShaderBundle(core.readAsBytesSync()).shaders, isEmpty);
    final first = [for (final chunk in chunks()) fileOf(chunk)];
    for (final chunk in chunks()) {
      final shader = fb.ShaderBundle(
        fileOf(chunk).readAsBytesSync(),
      ).shaders!.single;
      expect('$shaderVariantsId#${shader.name}', chunk.id);
      expect(shader.openglEs, isNotNull);
      expect(shader.metalDesktop, isNull);
    }

    // A second run with the same plan writes nothing.
    final built = first.first.lastModifiedSync();
    await linkShaderVariants(
      input: input('exact', const ['directional_light'], web: true),
      output: LinkOutputBuilder(),
    );
    expect(first.first.lastModifiedSync(), built);
    expect(chunks(), hasLength(6));

    await linkShaderVariants(
      input: input('exact', const ['ambient_occlusion'], web: true),
      output: LinkOutputBuilder(),
    );
    expect(chunks(), hasLength(2));
    expect(
      {for (final chunk in chunks()) chunk.id},
      {for (final entry in indexed()) '$shaderVariantsId#$entry'},
    );
    expect(first.where((file) => file.existsSync()), isEmpty);

    await linkShaderVariants(
      input: input('generic', const ['ambient_occlusion'], web: true),
      output: LinkOutputBuilder(),
    );
    expect(chunks(), isEmpty);
    expect(variantEntries(), isEmpty);
  }, timeout: const Timeout(Duration(minutes: 10)));
}
