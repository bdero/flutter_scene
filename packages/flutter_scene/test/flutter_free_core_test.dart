@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// The parts of the library that may import Flutter. Everything else has to
// run with no Flutter at all, on a plain web page or a headless server.
const _flutterBound = [
  'lib/src/flutter/',
  'lib/src/widgets/',
  'lib/src/camera_controllers/',
  'lib/src/gpu/impeller/',
  'lib/src/widget_texture.dart',
  'lib/src/scene_pointer.dart',
  'lib/src/components/widget_component.dart',
  'lib/src/components/semantics_component.dart',
  'lib/src/kit/camera/virtual_joystick.dart',
  'lib/src/kit/debug/performance_overlay_3d.dart',
  'lib/src/fscene/realize/ui_codecs.dart',
  'lib/src/texture/external_texture.dart',
];

bool _isFlutterBound(String path) =>
    _flutterBound.any((prefix) => path.startsWith(prefix));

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
    uri.startsWith('package:flutter_web_plugins/');

String? _libraryPathOf(String uri, File from) {
  if (uri.startsWith('package:flutter_scene/')) {
    return 'lib/${uri.substring('package:flutter_scene/'.length)}';
  }
  if (uri.contains(':')) return null;
  final resolved = from.parent.uri.resolve(uri).toFilePath();
  final root = Directory.current.uri.toFilePath();
  return resolved.startsWith(root) ? resolved.substring(root.length) : null;
}

void main() {
  test('only the Flutter side of the library reaches Flutter', () {
    final violations = <String>[];
    final files = Directory('lib/src')
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.dart'));
    for (final file in files) {
      final path = file.path.replaceAll(r'\', '/');
      if (_isFlutterBound(path)) continue;
      final source = file.readAsStringSync();
      for (final match in _directive.allMatches(source)) {
        final uris = [
          match.group(1)!,
          for (final conditional in _conditionalUri.allMatches(match.group(2)!))
            conditional.group(1)!,
        ];
        for (final uri in uris) {
          final target = _libraryPathOf(uri, file);
          if (_isFlutterUri(uri) ||
              (target != null && _isFlutterBound(target))) {
            violations.add('$path imports $uri');
          }
        }
      }
    }
    expect(violations, isEmpty, reason: violations.join('\n'));
  });
}
