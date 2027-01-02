/// Builds the `@fscene/viewer` package into `dist/`.
///
///     dart run tool/build.dart
///
/// The result is a directory a page can be served from as it is, and what
/// `npm pack` ships. See README.md.
library;

import 'dart:convert';
import 'dart:io';

import 'package:args/args.dart';
// ignore: implementation_imports
import 'package:scene3d/src/standalone/shader_tools_command.dart';
import 'package:scene3d/web_build.dart';

const _define = [
  '-Ddart.vm.product=true',
  '-Dflutter_scene.component_codecs=core',
];

Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addFlag(
      'assets',
      defaultsTo: true,
      help: 'Compile the shaders. Off keeps what an earlier build wrote.',
    )
    ..addOption('scenec', help: 'A scenec binary to compile the shaders with.')
    ..addOption(
      'modules',
      help:
          'The WebAssembly builds of scenec and flutter_scene_tint, which '
          'setMaterial() needs. Left out, the package has no setMaterial().',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final options = parser.parse(arguments);
  if (options.flag('help')) {
    stdout.writeln(parser.usage);
    return;
  }
  final root = Directory.current;
  if (!File('${root.path}/js/fscene-viewer.js').existsSync()) {
    stderr.writeln('Run this from packages/fscene_viewer.');
    exitCode = 64;
    return;
  }
  final dist = Directory('${root.path}/dist')..createSync();
  if (options.flag('assets')) {
    await buildWebAssets(
      output: dist.uri.resolve('assets/'),
      webGpu: true,
      scenec: options.option('scenec') ?? 'pinned',
    );
  }
  final modules = options.option('modules');
  if (modules != null) {
    publishShaderTools(
      output: Directory.fromUri(dist.uri.resolve('shader_tools/')),
      modules: Directory(modules),
      library: Directory.fromUri(root.uri.resolve('../scene3d/lib/')),
    );
  }
  final compiled = await Future.wait([
    for (final backend in ['webgl2', 'webgpu']) _compile(dist, backend),
  ]);
  if (compiled.contains(false)) {
    exitCode = 1;
    return;
  }

  final package =
      jsonDecode(File('${root.path}/package.json').readAsStringSync())
          as Map<String, Object?>;
  final element = File('${root.path}/js/fscene-viewer.js')
      .readAsStringSync()
      .replaceFirst('__VERSION__', package['version']! as String)
      .replaceFirst('/* __PRELOADS__ */ {}', jsonEncode(_preloads(dist)));
  File('${dist.path}/fscene-viewer.js').writeAsStringSync(element);
  File(
    '${root.path}/js/fscene-viewer.d.ts',
  ).copySync('${dist.path}/fscene-viewer.d.ts');
  // What the package holds is the engine compiled, so it carries its notices.
  File(
    '${root.path}/../scene3d/THIRD_PARTY_NOTICES.md',
  ).copySync('${dist.path}/THIRD_PARTY_NOTICES.md');
  stdout.writeln('Wrote ${dist.path}.');
}

Future<bool> _compile(Directory dist, String backend) async {
  // Parts an earlier build split off may have other names now.
  for (final file in dist.listSync().whereType<File>()) {
    if (file.uri.pathSegments.last.startsWith('engine_$backend.')) {
      file.deleteSync();
    }
  }
  final output = '${dist.path}/engine_$backend.js';
  final result = await Process.run(Platform.resolvedExecutable, [
    'compile',
    'js',
    '-O4',
    '--no-source-maps',
    ..._define,
    if (backend == 'webgpu') '-Dflutter_scene.webgpu=true',
    '-o',
    output,
    'web/engine.dart',
  ]);
  if (result.exitCode != 0) {
    stderr
      ..write(result.stdout)
      ..write(result.stderr);
    return false;
  }
  final deps = File('$output.deps');
  if (deps.existsSync()) deps.deleteSync();
  return true;
}

// What every viewer's first frame fetches, by backend, so the element can ask
// for it beside the engine script and not after it.
Map<String, List<String>> _preloads(Directory dist) {
  final files =
      (jsonDecode(
                File(
                  '${dist.path}/assets/scene_assets.json',
                ).readAsStringSync(),
              )
              as List)
          .cast<String>();
  List<String> matching(String shaders) {
    final wanted = [
      r'manifest\.json$',
      r'assets/dfg\.bin$',
      '/shaderbundle\\.base\\.[0-9a-f]+$shaders',
      '/shaderbundle\\.base_fxaa\\.[0-9a-f]+$shaders',
      r'/material\.physical\.[0-9a-f]+\.fmat\.json$',
      '/material\\.physical\\.[0-9a-f]+$shaders',
    ].map(RegExp.new);
    return [
      for (final file in files)
        if (wanted.any((pattern) => pattern.hasMatch(file))) 'assets/$file',
    ];
  }

  return {
    'webgl2': matching(r'\.shaderbundle$'),
    'webgpu': matching(r'\.shaderbundle\.wgsl\.json$'),
  };
}
