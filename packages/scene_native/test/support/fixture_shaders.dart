import 'dart:io';
import 'dart:typed_data';

// The tests compile with the engine's own compiler, as a native build does.
// ignore: implementation_imports
import 'package:scene3d/src/generated_assets/scenec_binary.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/shared/compiled_shaders.dart';

/// Compiles the GLSL under `test/fixtures` with scenec and returns it as one
/// shader bundle. It is rebuilt on every run, so it is never stale and never
/// committed. The compiler is the pinned release, downloaded once, unless
/// `FLUTTER_SCENE_SCENEC` names another.
Future<ByteData> buildFixtureBundle() async {
  if (scenecSelection == null) selectScenec();
  final cache = Directory('.dart_tool/scene_native_test')
    ..createSync(recursive: true);
  final scenec = await resolveScenecBinary(
    cache.absolute.uri.resolve('scenec/'),
  );
  final fixtures = Directory('test/fixtures').absolute;
  // A directory of its own, since test files run side by side.
  final out = cache.createTempSync('bundle');
  final entries = File('${out.path}/entries.tsv')
    ..writeAsStringSync(
      'FlatVertex\tvertex\t${fixtures.path}/flat.vert\n'
      'FlatFragment\tfragment\t${fixtures.path}/flat.frag\n'
      'TexturedVertex\tvertex\t${fixtures.path}/textured.vert\n'
      'TexturedFragment\tfragment\t${fixtures.path}/textured.frag\n',
    );
  final compiled = File('${out.path}/fixtures.scnc');
  final result = await Process.run(scenec, [
    '--out=${compiled.path}',
    '--entries=${entries.path}',
    '--targets=metal-ios,metal,gles,vulkan',
    '--include=${fixtures.path}',
  ]);
  if (result.exitCode != 0) {
    throw StateError('scenec failed.\n${result.stdout}\n${result.stderr}');
  }
  final bundle = CompiledShaders.parse(
    compiled.readAsBytesSync(),
  ).toShaderBundle(bundleFormatVersion: 3);
  out.deleteSync(recursive: true);
  return ByteData.sublistView(bundle);
}
