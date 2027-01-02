@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'package:test/test.dart';

// The parameters of a view's constructor, as written.
List<String> _parameters(String path) {
  final source = File(path).readAsStringSync();
  final start = source.indexOf('const SceneView({');
  final end = source.indexOf('});', start);
  return [
    for (final line in source.substring(start, end).split('\n').skip(1))
      if (line.trim().isNotEmpty) line.trim(),
  ];
}

void main() {
  test('the server view takes what the browser view takes', () {
    final browser = _parameters('lib/src/scene_view.dart');
    expect(browser, isNotEmpty);
    expect(_parameters('lib/src/scene_view_server.dart'), browser);
  });

  test('a server program does not compile the engine', () async {
    final directory = Directory.systemTemp.createTempSync('jaspr_scene_');
    addTearDown(() => directory.deleteSync(recursive: true));
    final kernel = '${directory.path}/server_app.dill';
    final result = await Process.run(Platform.resolvedExecutable, [
      'compile',
      'kernel',
      '-o',
      kernel,
      'test/fixtures/server_app.dart',
    ]);
    expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
    final program = latin1.decode(File(kernel).readAsBytesSync());
    expect(program, contains('package:jaspr_scene/src/scene_view_server.dart'));
    // The view's two enums are the only part of the engine it names.
    final engine = RegExp(r'package:scene_3d/[\w/]+\.dart')
        .allMatches(program)
        .map((m) => m[0]!)
        .where((uri) => !uri.contains('/view'))
        .toSet();
    expect(engine, isEmpty);
    expect(program, isNot(contains('package:scene_core/')));
  }, timeout: const Timeout(Duration(minutes: 2)));
}
