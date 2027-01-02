// A material whose velocity vertex variant fails to compile still builds.
// buildMaterials drops the variant and the material keeps the engine's
// motion vectors.

@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:scene_3d/src/fmat/build_materials.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks/hooks.dart';

BuildInput _input(Uri packageRoot, Uri buildRoot) {
  final builder = BuildInputBuilder()
    ..setupShared(
      packageRoot: packageRoot,
      packageName: 'app',
      outputDirectoryShared: buildRoot.resolve('shared/'),
      outputFile: buildRoot.resolve('output.json'),
    )
    ..setupBuildInput();
  builder.config.setupBuild(linkingEnabled: false);
  CodeAssetExtension(
    targetArchitecture: Architecture.arm64,
    targetOS: OS.android,
    linkModePreference: LinkModePreference.dynamic,
    android: AndroidCodeConfig(targetNdkApi: 21),
  ).setupBuildInput(builder);
  return builder.build();
}

// Twice the parameter block is more than one stage may declare, which only
// the velocity variant asks for.
const _parameters = 60;
final _wide =
    '''
material {
  name: "Wide",
  shading_model: unlit,
  parameters: [
${[for (var i = 0; i < _parameters; i++) '    { type: mat4, name: m$i },'].join('\n')}
  ],
}

vertex {
  void Vertex(inout VertexInputs vertex) {
    vec4 p = vec4(vertex.world_position, 1.0);
${[for (var i = 0; i < _parameters; i++) '    p = material_params.m$i * p;'].join('\n')}
    vertex.world_position = p.xyz;
  }
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
    PrepareMaterial(material);
  }
}
''';

// Builds beside it untouched.
const _narrow = '''
material {
  name: "Narrow",
  shading_model: unlit,
  parameters: [ { type: float, name: sway } ],
}

vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.x += material_params.sway;
  }
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
    PrepareMaterial(material);
  }
}
''';

void _write(Directory root, String path, String contents) => (File.fromUri(
  root.uri.resolve(path),
)..parent.createSync(recursive: true)).writeAsStringSync(contents);

void main() {
  late Directory package;
  late Directory app;

  setUp(() {
    package = Directory.systemTemp.createTempSync('fs_velocity_package');
    app = Directory.systemTemp.createTempSync('fs_velocity_app');
    _write(
      package,
      'pubspec.yaml',
      'name: app\nflutter:\n  assets:\n    - $generatedAssetsEntry\n',
    );
    _write(package, 'assets/wide.fmat', _wide);
    _write(package, 'assets/narrow.fmat', _narrow);
    // A hook `flutter test` runs in process has no package resolver, so the
    // engine's shaders are found through the package config.
    _write(
      package,
      '.dart_tool/package_config.json',
      jsonEncode({
        'configVersion': 2,
        'packages': [
          {
            'name': 'scene_3d',
            'rootUri': Directory.current.absolute.uri
                .resolve('../scene_3d/')
                .toString(),
            'packageUri': 'lib/',
          },
        ],
      }),
    );
  });
  tearDown(() {
    package.deleteSync(recursive: true);
    app.deleteSync(recursive: true);
  });

  test('a failing velocity vertex variant is dropped from the build', () async {
    await buildMaterials(
      buildInput: _input(package.uri, app.uri),
      buildOutput: BuildOutputBuilder(),
    );
    final sidecars = [
      for (final file in Directory.fromUri(
        package.uri.resolve('$generatedAssetsDirectory/'),
      ).listSync(recursive: true).whereType<File>())
        if (file.path.endsWith('.json'))
          if (jsonDecode(file.readAsStringSync()) case {
            'Wide': final Map wide,
            'Narrow': final Map narrow,
          })
            (wide, narrow),
    ];
    expect(sidecars, isNotEmpty);
    for (final (wide, narrow) in sidecars) {
      expect((wide['vertex'] as Map).keys, ['unskinned', 'skinned', 'depth']);
      expect(wide, isNot(contains('velocity_parameters')));
      expect((narrow['vertex'] as Map)['velocity'], 'NarrowVelocityVertex');
      expect(narrow['velocity_parameters'], ['sway']);
    }
  });
}
