@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
// The build's internals have no public entry point.
// ignore: implementation_imports
import 'package:scene3d/src/fmat/target_shader_bundle.dart';
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/engine_identity.dart';
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/scenec_binary.dart';

void main() {
  tearDown(() {
    debugClearScenecSelection();
    debugSetEngineIdentity(null);
  });

  test('includes are followed through each directory in order', () {
    final root = Directory.systemTemp.createTempSync('scenec_includes');
    addTearDown(() => root.deleteSync(recursive: true));
    File write(String path, String text) => File('${root.path}/$path')
      ..createSync(recursive: true)
      ..writeAsStringSync(text);
    final shader = write(
      'app/lit.frag',
      '#include <shared.glsl>\n  #  include "local.glsl"\n// #include <no.glsl>\n',
    );
    write('app/local.glsl', '#include <deep.glsl>\n');
    // The first directory that has a file wins.
    final shared = write('first/shared.glsl', '');
    write('second/shared.glsl', '#include <never.glsl>\n');
    final deep = write('second/deep.glsl', '#include <missing.glsl>\n');
    write('second/never.glsl', '');

    final found = shaderIncludeClosure(
      [shader.uri],
      workingDirectory: Directory('${root.path}/app/').uri,
      includeDirectories: [
        Directory('${root.path}/first/').uri,
        Directory('${root.path}/second/').uri,
      ],
    );
    expect(found.map((uri) => uri.toFilePath()).toSet(), {
      shared.path,
      '${root.path}/app/local.glsl',
      deep.path,
    });
  });

  test('a build names the compiler it was asked to use', () async {
    debugSetEngineIdentity('engine=test');
    expect(scenecSelection, Platform.environment[kScenecEnv]);
    expect(await engineIdentity(), startsWith('engine=test'));

    selectScenec();
    expect(scenecSelection, 'pinned');
    expect(scenecIdentity(), 'scenec=$kScenecReleaseTag');
    expect(await engineIdentity(), 'engine=test scenec=$kScenecReleaseTag');

    final local = File('${Directory.systemTemp.path}/scenec_test_binary')
      ..writeAsStringSync('binary');
    addTearDown(local.deleteSync);
    selectScenec(binary: local.path);
    expect(scenecIdentity(), startsWith('scenec=6@'));
    expect(await resolveScenecBinary(Directory.systemTemp.uri), local.path);
  });

  test('a native build names the file it ships in its stamp', () async {
    addTearDown(() => shipCompiledShadersFor(null));
    debugSetEngineIdentity('engine=test');
    selectScenec();
    expect(shippedCompiledTargets, isNull);
    shipCompiledShadersFor('windows');
    expect(shippedCompiledTargets, {'hlsl'});
    expect(await engineIdentity(), endsWith('files=hlsl'));
    shipCompiledShadersFor('macos');
    expect(shippedCompiledTargets, {'metal'});
    shipCompiledShadersFor('linux');
    expect(shippedCompiledTargets, {'vulkan'});
    // Nothing ships that way unless scenec compiles.
    debugClearScenecSelection();
    if (Platform.environment[kScenecEnv] == null) {
      expect(shippedCompiledTargets, isNull);
    }
  });

  test('a binary says what it can compile', () async {
    if (Platform.isWindows) return;
    final directory = Directory.systemTemp.createTempSync('scenec_format');
    addTearDown(() => directory.deleteSync(recursive: true));
    Future<String> binary(String name, String script) async {
      final file = File('${directory.path}/$name')..writeAsStringSync(script);
      await Process.run('chmod', ['+x', file.path]);
      return file.path;
    }

    final second = await binary(
      'second',
      '#!/bin/sh\necho "scenec format 2"\necho "glslang abc"\n',
    );
    expect(await scenecFormat(second), 2);
    final other = await binary('other', '#!/bin/sh\necho "something else"\n');
    expect(() => scenecFormat(other), throwsA(isA<ScenecBinaryException>()));
  });

  test('every host the release was built for is pinned', () {
    expect(kScenecBinaries.keys, {
      'darwin-arm64',
      'darwin-x64',
      'linux-arm64',
      'linux-x64',
      'windows-x64',
    });
    for (final entry in kScenecBinaries.values) {
      expect(entry.sha256, matches(RegExp(r'^[0-9a-f]{64}$')));
    }
  });
}
