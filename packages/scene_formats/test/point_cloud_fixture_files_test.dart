@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:test/test.dart';

import 'support/point_cloud_fixtures.g.dart';

void main() {
  // The browser tests read the fixtures from generated Dart, so that file
  // must hold what tool/generate_point_cloud_fixtures.py last wrote.
  test('the embedded fixtures match the files', () {
    final files = {
      for (final file in Directory(
        'test/fixtures/point_cloud',
      ).listSync().whereType<File>())
        file.uri.pathSegments.last: file,
    };
    expect(files.keys.toSet(), kPointCloudFixtures.keys.toSet());
    for (final MapEntry(key: name, value: file) in files.entries) {
      expect(
        base64.encode(file.readAsBytesSync()),
        kPointCloudFixtures[name],
        reason: '$name is stale; run tool/generate_point_cloud_fixtures.py',
      );
    }
  });
}
