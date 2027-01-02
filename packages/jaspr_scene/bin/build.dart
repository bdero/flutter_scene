import 'dart:io';

import 'package:args/args.dart';
import 'package:scene_3d/web_build.dart';

/// Builds a site's engine assets. `jaspr serve` and `jaspr build` run this
/// through the package's builder, so run it by hand only for a site that
/// turns the builder off.
///
///     dart run jaspr_scene:build
Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'output',
      abbr: 'o',
      defaultsTo: 'web/scene',
      help: 'The directory the assets are served from.',
    )
    ..addMultiOption(
      'scene',
      help: 'A scene source outside assets/ to build, such as a .glb.',
    )
    ..addFlag(
      'webgpu',
      negatable: false,
      help: 'Also write the WGSL the WebGPU backend loads.',
    )
    ..addFlag(
      'fetch-impellerc',
      defaultsTo: true,
      help:
          'Download a pinned shader compiler when no Flutter SDK provides '
          'one. It is checked against a sha256 and cached.',
    )
    ..addFlag('help', abbr: 'h', negatable: false);
  final ArgResults options;
  try {
    options = parser.parse(arguments);
  } on FormatException catch (error) {
    stderr.writeln('${error.message}\n\n${parser.usage}');
    exitCode = 64;
    return;
  }
  if (options.flag('help')) {
    stdout.writeln(
      'Builds the engine shaders, and the models and .fmat materials under '
      'assets/, for a Jaspr site.\n\n${parser.usage}',
    );
    return;
  }
  final output = options.option('output')!;
  await buildWebAssets(
    output: Uri.directory(output),
    scenes: options.multiOption('scene'),
    webGpu: options.flag('webgpu'),
    fetchImpellerc: options.flag('fetch-impellerc'),
  );
  stdout.writeln('Wrote the scene assets to $output.');
}
