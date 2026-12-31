@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

import 'fixtures/splat_fixtures.g.dart';

void main() {
  // The browser tests read the fixtures from generated Dart, so that file
  // must hold what fixtures/generate.py last wrote.
  test('the embedded fixtures match the files', () {
    // Tests run from the engine package's root.
    final directory = Directory('../flutter_scene/test/splats/fixtures');
    final files = {
      for (final file in directory.listSync().whereType<File>())
        if (!file.path.endsWith('.py') && !file.path.endsWith('.dart'))
          file.uri.pathSegments.last: file,
    };
    expect(files.keys.toSet(), kSplatFixtures.keys.toSet());
    for (final MapEntry(key: name, value: file) in files.entries) {
      expect(
        base64.encode(file.readAsBytesSync()),
        kSplatFixtures[name],
        reason: '$name is stale; run fixtures/generate.py',
      );
    }
  });
}
