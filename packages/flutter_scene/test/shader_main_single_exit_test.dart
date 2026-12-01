@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

// Engine fragment shaders whose main() still returns early. They compile on
// Windows today because their bodies stay small.
// TODO(windows-single-exit): give each a single exit and empty this list.
const _allowedEarlyReturns = {
  'flutter_scene_fxaa.frag',
  'flutter_scene_irradiance_blend.frag',
  'flutter_scene_irradiance_blend_depth.frag',
  'flutter_scene_irradiance_gather.frag',
  'flutter_scene_irradiance_sample.frag',
  'flutter_scene_irradiance_sh.frag',
  'flutter_scene_prefilter_env.frag',
  'flutter_scene_ssao.frag',
};

String _stripComments(String source) => source
    .replaceAll(RegExp(r'/\*[\s\S]*?\*/'), '')
    .replaceAll(RegExp(r'//[^\n]*'), '');

/// The body of `void main()`, or null when the file has none.
String? _mainBody(String source) {
  final start = RegExp(r'void\s+main\s*\(\s*\)\s*\{').firstMatch(source);
  if (start == null) return null;
  var depth = 1;
  for (var i = start.end; i < source.length; i++) {
    final c = source[i];
    if (c == '{') depth++;
    if (c == '}' && --depth == 0) return source.substring(start.end, i);
  }
  return null;
}

void main() {
  // ANGLE turns a return in main into a [loop] do/while around the whole
  // body, and the D3D shader compiler overflows its stack on that block once
  // the body grows (flutter/flutter#190809), killing the app on Windows.
  test('engine fragment shaders exit main once', () {
    final offenders = <String>[];
    final files = Directory(
      'shaders',
    ).listSync().whereType<File>().where((f) => f.path.endsWith('.frag'));
    for (final file in files) {
      final name = file.uri.pathSegments.last;
      final body = _mainBody(_stripComments(file.readAsStringSync()));
      if (body == null) continue;
      final returns = RegExp(r'\breturn\b').hasMatch(body);
      if (returns && !_allowedEarlyReturns.contains(name)) offenders.add(name);
      if (!returns && _allowedEarlyReturns.contains(name)) {
        fail('$name no longer returns early; drop it from the allowlist.');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'main() returns early in ${offenders.join(', ')}. Give it a single '
          'exit (an if/else around the rest of the body).',
    );
  });
}
