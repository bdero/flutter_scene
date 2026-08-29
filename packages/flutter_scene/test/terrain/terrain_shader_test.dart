// Compiles the terrain shader entries with the engine's impellerc and pins
// their texture-unit budget, the same guard the lit material variants have.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';

Future<Object?> _compileReflection(
  Uri impellerc,
  Directory temp,
  String entry,
  String sourcePath, {
  required bool vertex,
}) async {
  final reflection = File.fromUri(temp.uri.resolve('$entry.json'));
  final result = await Process.run(impellerc.toFilePath(), [
    '--opengl-es',
    '--input-type=${vertex ? 'vert' : 'frag'}',
    '--input=${Directory.current.uri.resolve(sourcePath).toFilePath()}',
    '--sl=${temp.uri.resolve('$entry.out').toFilePath()}',
    '--spirv=${temp.uri.resolve('$entry.spirv').toFilePath()}',
    '--reflection-json=${reflection.path}',
    '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
    '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
    '--gles-language-version=300',
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return jsonDecode(reflection.readAsStringSync());
}

int _samplerCount(Object? reflection) {
  final map = reflection as Map<String, Object?>;
  final samplers = map['sampled_images'] as List<Object?>? ?? const [];
  return samplers.length;
}

void main() {
  test('the terrain shaders compile and fit the texture-unit budget', () async {
    final temp = Directory.systemTemp.createTempSync('terrain_shaders');
    try {
      final impellerc = await findImpellerC();
      final vert = await _compileReflection(
        impellerc,
        temp,
        'TerrainVertex',
        'shaders/flutter_scene_terrain.vert',
        vertex: true,
      );
      // One vertex sampler (the height texture), the same combined pairing
      // the skinned path already occupies (15 fragment + 1 vertex = 16).
      expect(_samplerCount(vert), 1);

      for (final (entry, path) in [
        ('TerrainFragment', 'shaders/flutter_scene_terrain.frag'),
        ('TerrainCubeFragment', 'shaders/flutter_scene_terrain_cube.frag'),
      ]) {
        final frag = await _compileReflection(
          impellerc,
          temp,
          entry,
          path,
          vertex: false,
        );
        expect(
          _samplerCount(frag),
          lessThanOrEqualTo(14),
          reason:
              '$entry declares ${_samplerCount(frag)} fragment samplers; '
              'with the height texture in the vertex stage the combined '
              'pairing must stay at 15 to match the lit budget.',
        );
      }
    } finally {
      temp.deleteSync(recursive: true);
    }
  });
}
