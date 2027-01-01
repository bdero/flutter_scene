import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

/// Compiles the GLSL under `test/fixtures` into one shader bundle with
/// impellerc and returns its bytes. The bundle is rebuilt on every run, so
/// it is never stale and never committed.
Future<ByteData> buildFixtureBundle() async {
  final impellerc = _findImpellerc();
  final fixtures = Directory('test/fixtures').absolute;
  // A directory of its own, since test files run side by side.
  final out = (Directory(
    '.dart_tool/scene_native_test',
  )..createSync(recursive: true)).createTempSync('bundle');
  final bundle = File('${out.path}/fixtures.shaderbundle');
  final manifest = {
    'FlatVertex': {'type': 'vertex', 'file': '${fixtures.path}/flat.vert'},
    'FlatFragment': {'type': 'fragment', 'file': '${fixtures.path}/flat.frag'},
    'TexturedVertex': {
      'type': 'vertex',
      'file': '${fixtures.path}/textured.vert',
    },
    'TexturedFragment': {
      'type': 'fragment',
      'file': '${fixtures.path}/textured.frag',
    },
  };
  final result = await Process.run(impellerc.path, [
    '--sl=${bundle.path}',
    '--shader-bundle=${jsonEncode(manifest)}',
    '--include=${fixtures.path}',
    '--include=${impellerc.parent.path}/shader_lib',
  ]);
  if (result.exitCode != 0) {
    throw StateError('impellerc failed.\n${result.stdout}\n${result.stderr}');
  }
  final bytes = bundle.readAsBytesSync();
  out.deleteSync(recursive: true);
  return ByteData.sublistView(bytes);
}

// TODO(native-ci-impellerc): fetch the pinned impellerc where no Flutter SDK
// is installed, as `dart run scene3d:build --fetch-impellerc` does.
File _findImpellerc() {
  final named = Platform.environment['IMPELLERC'];
  if (named != null && named.isNotEmpty) return File(named);
  // The Dart SDK inside a Flutter SDK sits beside the engine artifacts.
  final cache = File(Platform.resolvedExecutable).parent.parent.parent;
  final engine = Directory('${cache.path}/artifacts/engine');
  if (engine.existsSync()) {
    for (final host in engine.listSync().whereType<Directory>()) {
      for (final name in ['impellerc', 'impellerc.exe']) {
        final candidate = File('${host.path}/$name');
        if (candidate.existsSync()) return candidate;
      }
    }
  }
  throw StateError(
    'No impellerc found. Run the tests with the Dart SDK of a Flutter SDK, '
    'or set IMPELLERC.',
  );
}
