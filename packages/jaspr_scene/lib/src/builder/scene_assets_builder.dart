import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:build/build.dart';
import 'package:glob/glob.dart';
import 'package:path/path.dart' as p;

import 'asset_archive.dart';

/// The directory the assets are served from, beside the archive.
const String sceneAssetsDirectory = 'scene';

/// Runs the engine's asset build and packs what it wrote into one archive.
class SceneAssetsBuilder implements Builder {
  const SceneAssetsBuilder({
    this.webGpu = false,
    this.fetchImpellerc = true,
    this.scenes = const [],
  });

  /// Reads the builder's options from `build.yaml`.
  factory SceneAssetsBuilder.fromOptions(BuilderOptions options) {
    const known = {'webgpu', 'fetch_impellerc', 'scenes'};
    final config = options.config;
    final unknown = config.keys.where((key) => !known.contains(key));
    if (unknown.isNotEmpty) {
      throw ArgumentError(
        'jaspr_scene:scene_assets does not take ${unknown.join(', ')}. Its '
        'options are ${known.join(', ')}.',
      );
    }
    return SceneAssetsBuilder(
      webGpu: config['webgpu'] as bool? ?? false,
      fetchImpellerc: config['fetch_impellerc'] as bool? ?? true,
      scenes: [...?(config['scenes'] as List<Object?>?)?.cast<String>()],
    );
  }

  /// Whether to write the WGSL the WebGPU backend loads.
  final bool webGpu;

  /// Whether to download the shader compiler when no Flutter SDK has one.
  final bool fetchImpellerc;

  /// Scene sources outside `assets/` to build.
  final List<String> scenes;

  @override
  Map<String, List<String>> get buildExtensions => const {
    r'$package$': ['web/scene.assets'],
  };

  @override
  Future<void> build(BuildStep buildStep) async {
    // The asset build reads these files itself, so they are read here too
    // for build_runner to run this again when one changes. That covers the
    // textures and buffers a model refers to.
    await for (final id in buildStep.findAssets(Glob('assets/**'))) {
      await buildStep.digest(id);
    }
    for (final path in scenes) {
      await buildStep.digest(AssetId(buildStep.inputId.package, path));
    }

    final output = Directory(
      p.join('.dart_tool', 'jaspr_scene', 'assets'),
    ).absolute;
    if (output.existsSync()) output.deleteSync(recursive: true);
    output.createSync(recursive: true);

    log.info(
      'Building the scene assets. The first build compiles every engine '
      'shader, which can take several minutes.',
    );
    await _runAssetBuild(output);

    final files = {
      for (final file in output.listSync(recursive: true).whereType<File>())
        p.url.joinAll(p.split(p.relative(file.path, from: output.path))): file
            .readAsBytesSync(),
    };
    await buildStep.writeAsBytes(
      buildStep.allowedOutputs.single,
      packAssetArchive(files),
    );
  }

  // In a process of its own, so the build script does not compile the
  // engine's build tooling into itself.
  Future<void> _runAssetBuild(Directory output) async {
    final process = await Process.start(_dartExecutable, [
      'run',
      'jaspr_scene:build',
      '--output=${output.path}',
      if (webGpu) '--webgpu',
      if (!fetchImpellerc) '--no-fetch-impellerc',
      for (final scene in scenes) '--scene=$scene',
    ]);
    final lines = <String>[];
    Future<void> collect(Stream<List<int>> stream) => stream
        .transform(const Utf8Decoder(allowMalformed: true))
        .transform(const LineSplitter())
        .forEach((line) {
          lines.add(line);
          log.fine(line);
        });
    final (exitCode, _, _) = await (
      process.exitCode,
      collect(process.stdout),
      collect(process.stderr),
    ).wait;
    if (exitCode != 0) {
      throw StateError(
        'Building the scene assets failed.\n${lines.join('\n')}',
      );
    }
  }

  static String get _dartExecutable {
    final name = Platform.isWindows ? 'dart.exe' : 'dart';
    final sibling = File(p.join(p.dirname(Platform.resolvedExecutable), name));
    return sibling.existsSync() ? sibling.path : name;
  }
}

/// Unpacks the archive [SceneAssetsBuilder] wrote into the directory the
/// browser fetches from, and removes the archive.
class SceneAssetsUnpacker implements PostProcessBuilder {
  const SceneAssetsUnpacker();

  @override
  Iterable<String> get inputExtensions => const ['.assets'];

  @override
  Future<void> build(PostProcessBuildStep buildStep) async {
    final input = buildStep.inputId;
    final files = unpackAssetArchive(await buildStep.readInputAsBytes());
    for (final MapEntry(key: path, value: bytes) in files.entries) {
      await buildStep.writeAsBytes(
        AssetId(
          input.package,
          p.url.join(p.url.dirname(input.path), sceneAssetsDirectory, path),
        ),
        bytes,
      );
    }
    buildStep.deletePrimaryInput();
  }
}
