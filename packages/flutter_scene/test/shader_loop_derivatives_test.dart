// Keeps screen-space derivatives out of loops in the engine's shaders. The
// translation of the OpenGL ES ones to Direct3D reads them as zero there.
@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_world_3d/src/fmat/shader_bundle_lint.dart';
import 'package:scene_world_3d/src/shader_reflection/shader_reflection.dart';

void main() {
  test('finds a derivative inside a loop that exits early', () {
    expect(
      derivativesInsideLoops('''
void main() {
  do {
    float w = fwidth(v);
    if (w > 1.0) break;
  } while(false);
}'''),
      ['fwidth'],
    );
    // A discard leaves every loop around it.
    expect(
      derivativesInsideLoops('''
void main() {
  for (int i = 0; i < 4; i++) {
    x += dFdy(v);
    do {
      if (x > 2.0) { discard; }
    } while(false);
  }
}'''),
      ['dFdy'],
    );
  });

  test('passes a derivative outside any loop that exits early', () {
    expect(
      derivativesInsideLoops('''
void main() {
  float w = dFdx(v);
  do {
    if (w > 1.0) break;
  } while(false);
  float h = dFdy(v);
  if (h > 0.0) { h = fwidth(h); }
  for (int i = 0; i < 4; i++) {
    h += fwidth(float(i) * v);
  }
}'''),
      isEmpty,
    );
  });

  // The compiled bundles are built by the hook and gitignored, so this runs
  // where a build has produced them and skips elsewhere. Only the host's
  // target is read, since the others may be left from an older build. Metal
  // source has the same loops as the OpenGL ES source.
  final target = generatedTargetDirectory(
    shaderTargetKey(shaderBundleBackendsForOS(Platform.operatingSystem)),
  );
  final directory = Directory(
    '../scene_world_3d/flutter_scene_generated/${target?.name}',
  );
  final bundles = [
    if (directory.existsSync())
      for (final entry in directory.listSync())
        if (entry is File && entry.path.endsWith('.shaderbundle')) entry,
  ];
  test('no engine shader takes a derivative inside a loop', () {
    final problems = <String>[];
    for (final bundle in bundles) {
      final info = ShaderBundleInfo.parse(bundle.readAsBytesSync());
      for (final shader in info.shaders) {
        for (final MapEntry(key: backend, value: compiled)
            in shader.backends.entries) {
          final source = compiled.source.text;
          if (source == null) continue;
          final inside = derivativesInsideLoops(source);
          if (inside.isNotEmpty) {
            problems.add('${shader.name} (${backend.name}): $inside');
          }
        }
      }
    }
    expect(problems, isEmpty, reason: problems.join('\n'));
  }, skip: bundles.isEmpty ? 'no compiled shader bundle for this host' : null);
}
