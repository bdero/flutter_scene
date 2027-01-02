@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The packages that have to run with no Flutter at all, on a plain web page
// or a headless server.
const _flutterFree = ['scene_core', 'scene_3d'];

final _directive = RegExp(
  r'''^\s*(?:import|export)\s+['"]([^'"]+)['"]([^;]*);''',
  multiLine: true,
);
final _conditionalUri = RegExp(r'''if\s*\([^)]*\)\s*['"]([^'"]+)['"]''');

bool _isFlutterUri(String uri) =>
    uri == 'dart:ui' ||
    uri == 'dart:ui_web' ||
    uri.startsWith('package:flutter/') ||
    uri.startsWith('package:flutter_gpu/') ||
    uri.startsWith('package:flutter_web_plugins/') ||
    uri.startsWith('package:flutter_test/') ||
    uri.startsWith('package:flutter_scene');

// The hook file `init` writes into a Flutter app, held as a string.
const _templates = {
  '../scene_3d/lib/src/fmat/init_command.dart':
      'package:flutter_scene/build_hooks.dart',
};

void main() {
  test('the Flutter-free packages import no Flutter', () {
    final violations = <String>[];
    for (final package in _flutterFree) {
      for (final directory in ['lib', 'hook', 'tool', 'bin']) {
        final root = Directory('../$package/$directory');
        if (!root.existsSync()) continue;
        final files = root
            .listSync(recursive: true)
            .whereType<File>()
            .where((file) => file.path.endsWith('.dart'));
        for (final file in files) {
          final source = file.readAsStringSync();
          for (final match in _directive.allMatches(source)) {
            final uris = [
              match.group(1)!,
              for (final conditional in _conditionalUri.allMatches(
                match.group(2)!,
              ))
                conditional.group(1)!,
            ];
            for (final uri in uris) {
              if (_templates[file.path.replaceAll(r'\', '/')] == uri) continue;
              if (_isFlutterUri(uri)) {
                violations.add('${file.path} imports $uri');
              }
            }
          }
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });

  test('the Flutter-free packages depend on no Flutter SDK package', () {
    for (final package in _flutterFree) {
      final pubspec = File('../$package/pubspec.yaml').readAsStringSync();
      final dependencies = pubspec.substring(
        pubspec.indexOf('\ndependencies:'),
        pubspec.indexOf('\ndev_dependencies:'),
      );
      expect(dependencies, isNot(contains('sdk: flutter')), reason: package);
      expect(dependencies, isNot(contains('flutter_scene')), reason: package);
    }
  });
}
