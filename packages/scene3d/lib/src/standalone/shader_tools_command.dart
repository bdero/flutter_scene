import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:args/args.dart';
import 'package:crypto/crypto.dart';

// Kept in step with fmat/page/shader_tools.dart, which a VM program cannot
// import.
const String _listing = 'shader_tools.json';
const String _includes = 'includes.json';
const String _worker = 'shader_tool_worker.js';

/// Runs the `shader_tools` command with [arguments] and returns its exit
/// code. Publishes what `PageMaterialCompiler` fetches.
Future<int> runShaderToolsCommand(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'output',
      abbr: 'o',
      defaultsTo: 'web/shader_tools',
      help: 'Where to write the tools.',
    )
    ..addOption(
      'modules',
      help:
          'The directory holding the WebAssembly builds of scenec and '
          'flutter_scene_tint (see tools/scenec/build.sh --web).',
    )
    ..addFlag(
      'webgpu',
      defaultsTo: true,
      help: 'Include the translator WebGPU needs.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final ArgResults options;
  try {
    options = parser.parse(arguments);
  } on FormatException catch (error) {
    stderr.writeln(error.message);
    return 64;
  }
  if (options.flag('help')) {
    stdout.writeln(
      'Publishes the shader compilers a web page compiles .fmat materials '
      'with.\n\n'
      'Usage: dart run scene3d:shader_tools --modules <directory>\n\n'
      '${parser.usage}',
    );
    return 0;
  }
  final modules = options.option('modules');
  if (modules == null) {
    // TODO(shader-tools-release): download the modules from a pinned release
    // and check their sha256s, as scenec_binary.dart does for the native
    // tool, once a release carries them.
    stderr.writeln(
      'Pass --modules. No release carries the WebAssembly builds yet, so '
      'build them with tools/scenec/build.sh --web and '
      'tools/tint_cli/build.sh --web.',
    );
    return 64;
  }
  final library = await Isolate.resolvePackageUri(
    Uri.parse('package:scene3d/scene.dart'),
  );
  if (library == null) {
    stderr.writeln('Could not find package:scene3d.');
    return 70;
  }
  try {
    final identity = publishShaderTools(
      output: Directory(options.option('output')!),
      modules: Directory(modules),
      library: Directory.fromUri(library.resolve('./')),
      webGpu: options.flag('webgpu'),
    );
    stdout.writeln('Wrote the shader tools $identity.');
    return 0;
  } on FileSystemException catch (error) {
    stderr.writeln('$error');
    return 66;
  }
}

/// Copies the tools in [modules], the worker that runs them, and the
/// engine's shader includes to [output]. [library] is this package's `lib/`.
/// Returns the identity the listing gives them.
String publishShaderTools({
  required Directory output,
  required Directory modules,
  required Directory library,
  bool webGpu = true,
}) {
  final files = <String, List<int>>{
    _worker: File.fromUri(
      library.uri.resolve('src/fmat/page/$_worker'),
    ).readAsBytesSync(),
    _includes: utf8.encode(
      jsonEncode(
        shaderIncludePack(
          Directory.fromUri(library.uri.resolve('../shaders/')),
        ),
      ),
    ),
    for (final tool in ['scenec', if (webGpu) 'flutter_scene_tint'])
      for (final extension in ['js', 'wasm'])
        '$tool.$extension': File.fromUri(
          modules.uri.resolve('$tool.$extension'),
        ).readAsBytesSync(),
  };
  for (final tool in ['scenec', if (webGpu) 'flutter_scene_tint']) {
    final licenses = File.fromUri(modules.uri.resolve('$tool.LICENSES.txt'));
    if (!licenses.existsSync()) {
      throw FileSystemException(
        'The build of $tool has no licenses to publish with it',
        licenses.path,
      );
    }
    files['$tool.LICENSES.txt'] = licenses.readAsBytesSync();
  }
  output.createSync(recursive: true);
  files.forEach(
    (name, bytes) =>
        File.fromUri(output.uri.resolve(name)).writeAsBytesSync(bytes),
  );
  final identity = sha256
      .convert([
        for (final bytes in files.values) ...sha256.convert(bytes).bytes,
      ])
      .toString()
      .substring(0, 16);
  File.fromUri(
    output.uri.resolve(_listing),
  ).writeAsStringSync(jsonEncode({'identity': identity}));
  return identity;
}

/// The includes under [shaders], by path.
Map<String, String> shaderIncludePack(Directory shaders) {
  final base = shaders.absolute.uri.toFilePath();
  final files =
      shaders
          .listSync(recursive: true)
          .whereType<File>()
          .where((file) => file.path.endsWith('.glsl'))
          .toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  return {
    for (final file in files)
      file.absolute.path.substring(base.length).replaceAll(r'\', '/'): file
          .readAsStringSync(),
  };
}
