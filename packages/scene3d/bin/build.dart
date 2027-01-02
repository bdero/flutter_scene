import 'dart:io';

import 'package:args/args.dart';
import 'package:scene3d/src/standalone/web_build.dart';

/// Builds an app's engine assets for a plain web page, with no Flutter build.
///
/// Run it from the app's package root:
///
///     dart run scene3d:build --output web
Future<void> main(List<String> arguments) async {
  final parser = ArgParser()
    ..addOption(
      'output',
      abbr: 'o',
      defaultsTo: 'web',
      help: 'The directory the page is served from.',
    )
    ..addOption(
      'target',
      allowed: ['web', 'macos', 'linux', 'windows'],
      defaultsTo: 'web',
      help:
          'What to build for. A native target builds for an app that runs '
          'without Flutter.',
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
    ..addOption(
      'tint',
      help: 'A flutter_scene_tint binary to translate WGSL with.',
    )
    ..addFlag(
      'debug-views',
      negatable: false,
      help: 'Compile the surface debug views in.',
    )
    ..addFlag(
      'fetch-impellerc',
      negatable: false,
      help:
          'Download a pinned impellerc when no Flutter SDK provides one. '
          'It is checked against a sha256 and cached.',
    )
    ..addOption(
      'compiler',
      allowed: ['impellerc', 'scenec'],
      help:
          'What compiles the shaders. scenec is the engine\'s own compiler, '
          'downloaded from a pinned release unless --scenec names one. A '
          'native target uses it unless told otherwise, and the web uses '
          'impellerc.',
    )
    ..addOption('scenec', help: 'A scenec binary to compile with.')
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
      'Builds the engine shaders, and the scenes and .fmat materials under '
      'assets/, for a web page.\n\n${parser.usage}',
    );
    return;
  }
  final output = options.option('output')!;
  await buildWebAssets(
    output: Uri.directory(output),
    targetOS: options.option('target') == 'web'
        ? null
        : options.option('target'),
    scenes: options.multiOption('scene'),
    webGpu: options.flag('webgpu'),
    tint: options.option('tint'),
    debugViews: options.flag('debug-views'),
    fetchImpellerc: options.flag('fetch-impellerc'),
    // A native app runs with no Flutter, so its shaders are compiled with no
    // Flutter either.
    scenec: switch (options.option('compiler')) {
      'impellerc' => null,
      'scenec' => options.option('scenec') ?? 'pinned',
      _ =>
        options.wasParsed('scenec') || options.option('target') != 'web'
            ? (options.option('scenec') ?? 'pinned')
            : null,
    },
  );
  stdout.writeln('Wrote the engine assets to $output.');
}
