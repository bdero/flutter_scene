// Compiles the terrain shaders with the engine's impellerc and pins their
// texture-unit budget.
@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_gpu_shaders/environment.dart';
import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/build_materials.dart'
    show emitFragmentShaderVariants;
// ignore: implementation_imports
import 'package:scene_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_3d/src/terrain/terrain_palette.dart';

Future<Map<String, Object?>> _reflect(
  Uri impellerc,
  Directory temp,
  String entry,
  File source, {
  bool vertex = false,
}) async {
  final reflection = File.fromUri(temp.uri.resolve('$entry.json'));
  final result = await Process.run(impellerc.toFilePath(), [
    '--opengl-es',
    '--input-type=${vertex ? 'vert' : 'frag'}',
    '--input=${source.absolute.path}',
    '--sl=${temp.uri.resolve('$entry.out').toFilePath()}',
    '--spirv=${temp.uri.resolve('$entry.spirv').toFilePath()}',
    '--reflection-json=${reflection.path}',
    '--include=${Directory.current.uri.resolve('shaders/').toFilePath()}',
    '--include=${impellerc.resolve('./shader_lib').toFilePath()}',
    '--gles-language-version=300',
  ]);
  expect(result.exitCode, 0, reason: '${result.stdout}\n${result.stderr}');
  return (jsonDecode(reflection.readAsStringSync()) as Map).cast();
}

int _samplers(Map<String, Object?> reflection) =>
    (reflection['sampled_images'] as List<Object?>? ?? const []).length;

int _blockBytes(Map<String, Object?> block) =>
    ((block['type']! as Map)['members']! as List)
        .cast<Map<String, Object?>>()
        .fold(0, (sum, member) => sum + (member['byte_length']! as int));

void main() {
  late Directory temp;
  late Uri impellerc;
  setUpAll(() async {
    temp = Directory.systemTemp.createTempSync('terrain_shaders');
    impellerc = await findImpellerC();
  });
  tearDownAll(() => temp.deleteSync(recursive: true));

  test('the height map is the vertex stage\'s one sampler', () async {
    final vertex = await _reflect(
      impellerc,
      temp,
      'TerrainVertex',
      File('shaders/flutter_scene_terrain.vert'),
      vertex: true,
    );
    expect(_samplers(vertex), 1);
  });

  for (final name in ['terrain', 'terrain_cutout']) {
    test('$name.fmat fits the texture units beside the height map', () async {
      final path = 'assets/materials/$name.fmat';
      final compiled = compileFmat(
        File(path).readAsStringSync(),
        fileName: path,
      );
      final entries = emitFragmentShaderVariants(
        compiled,
        generateShadowVariant: false,
        generateTextVariant: false,
      );
      expect(entries, isNotEmpty);
      await Future.wait([
        for (final MapEntry(key: entry, value: source) in entries.entries)
          () async {
            final file = File.fromUri(temp.uri.resolve('$entry.frag'))
              ..writeAsStringSync(source);
            final reflection = await _reflect(impellerc, temp, entry, file);
            expect(_samplers(reflection), lessThanOrEqualTo(15), reason: entry);
            // The packed floats and the block must agree, or the shader reads
            // one layer's row as another's.
            final info = (reflection['buffers']! as List<Object?>)
                .cast<Map<String, Object?>>()
                .firstWhere((block) => block['name'] == 'TerrainInfo');
            expect(
              _blockBytes(info),
              TerrainPalette.infoFloatCount * 4,
              reason: entry,
            );
          }(),
      ]);
    });
  }

  test('only ground with holes cuts its depth passes', () {
    FmatDocument parse(String name) {
      final path = 'assets/materials/$name.fmat';
      return compileFmat(
        File(path).readAsStringSync(),
        fileName: path,
      ).material;
    }

    expect(parse('terrain').alphaToCoverage, isFalse);
    expect(parse('terrain_cutout').alphaToCoverage, isTrue);
  });
}
