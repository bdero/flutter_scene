import 'dart:io';
import 'dart:typed_data';

// The tool drives the backend directly, with no scene.
// ignore: implementation_imports
import 'package:scene_native/src/backend.dart';

/// Compiles every shader of every bundle under a built asset directory on
/// this machine's graphics API, then lists the failures and the slowest.
/// Exits nonzero when a shader fails.
///
/// Build the engine's assets first, from this package's directory:
///
///     dart run scene3d:build --target windows --output build/scene_assets
///     dart run tool/compile_shaders.dart build/scene_assets
///
/// A second argument keeps only the shaders whose names contain it.
Future<void> main(List<String> arguments) async {
  final only = arguments.length > 1 ? arguments[1] : '';
  final root = Directory(
    arguments.isEmpty ? 'build/scene_assets' : arguments[0],
  );
  final backend = NativeGpuBackend();
  await backend.initialize();
  stdout.writeln('${backend.name} on ${backend.device.name}');

  final failures = <String>[];
  final timings = <(String, int)>[];
  final bundles =
      root
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.shaderbundle'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final bundle in bundles) {
    final NativeShaderLibrary library;
    try {
      library =
          await backend.loadShaderLibraryFromBytesAsync(
                ByteData.sublistView(bundle.readAsBytesSync()),
              )
              as NativeShaderLibrary;
    } on FormatException {
      // Built for another platform.
      continue;
    }
    final label = bundle.uri.pathSegments.last;
    for (final name in library.shaderNames.where((n) => n.contains(only))) {
      final watch = Stopwatch()..start();
      try {
        (library[name]! as NativeShader).compile();
      } on Exception catch (error) {
        failures.add('$label $name\n  $error');
      }
      timings.add(('$label $name', watch.elapsedMilliseconds));
    }
  }

  timings.sort((a, b) => b.$2.compareTo(a.$2));
  final total = timings.fold(0, (sum, timing) => sum + timing.$2);
  stdout.writeln('${timings.length} shaders in ${total / 1000} s');
  for (final (name, milliseconds) in timings.take(8)) {
    stdout.writeln('  ${milliseconds / 1000} s  $name');
  }
  failures.forEach(stdout.writeln);
  stdout.writeln('${failures.length} failed');
  exit(failures.isEmpty ? 0 : 1);
}
