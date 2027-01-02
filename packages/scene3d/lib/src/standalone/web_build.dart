/// Builds an app's engine assets for a plain web page, outside a build hook.
///
/// A Flutter build runs the asset builders from build hooks and ships what
/// they write through the app's pubspec. A plain Dart web app has neither, so
/// this runs the same builders for the web target and copies their output
/// next to the page.
///
/// VM only. It uses `dart:io`.
library;

import 'dart:convert';
import 'dart:io';

import 'package:code_assets/code_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';

import '../fmat/build_materials.dart';
import '../fmat/framework_shaders.dart';
import '../generated_assets/build_engine_assets.dart';
import '../generated_assets/generated_tree.dart';
import '../generated_assets/impellerc_pin.dart';
import '../generated_assets/scenec_binary.dart';
import '../generated_assets/tint_binary.dart';
import '../generated_assets/wgsl_sidecar.dart';
import '../importer/build_hooks.dart';

/// The asset builders to run, written like the body of a build hook.
typedef WebAssetBuild =
    Future<void> Function(BuildInput input, BuildOutputBuilder output);

/// The listing [buildWebAssets] writes at the top of its output, naming every
/// file it published. A page reads it to find the generated manifests.
const String webAssetListingFileName = 'scene_assets.json';

/// Builds the engine's shaders and the app's own scenes and materials, then
/// publishes them under [output] at the paths a page fetches them from.
///
/// [appRoot] is the app's package root and defaults to the working directory.
/// [scenes] names scene sources outside `assets/`, relative to [appRoot].
/// [build] replaces the default set of builders, and then [scenes] is unused.
/// [fetchImpellerc] lets a machine with no Flutter SDK download the pinned
/// `impellerc` (see `impellerc_pin.dart`). With an SDK present it changes
/// nothing.
/// [webGpu] also writes the WGSL the WebGPU backend loads, translated by the
/// binary at [tint] or by the pinned release when that is null. [debugViews]
/// compiles the surface debug views in.
/// [scenec] compiles the shaders with the engine's own compiler, the binary
/// at that path, or the pinned release for `pinned`. Null leaves them to
/// `impellerc`.
/// [targetOS] builds for a native app that runs without Flutter (`macos`,
/// `linux` or `windows`) in place of a web page, which is what null means.
// TODO(standalone-build-name): this builds for more than the web now. Give it
// a name that says so and keep this one as a forwarder.
Future<void> buildWebAssets({
  Uri? appRoot,
  required Uri output,
  String? targetOS,
  bool webGpu = false,
  bool debugViews = false,
  String? tint,
  List<String> scenes = const [],
  bool fetchImpellerc = false,
  String? scenec,
  WebAssetBuild? build,
}) async {
  if (fetchImpellerc) allowPinnedImpellercDownload();
  if (scenec != null) selectScenec(binary: scenec == 'pinned' ? null : scenec);
  // An app with no Flutter reads scenec's own file, where one on Flutter or
  // the web reads a shader bundle.
  shipCompiledShadersFor(targetOS);
  final root = _directory(appRoot ?? Directory.current.uri);
  final destination = _directory(root.resolveUri(output));
  final work = root.resolve('.dart_tool/scene_build/');
  final builder = BuildInputBuilder()
    ..setupShared(
      packageRoot: root,
      packageName: _packageName(root),
      outputDirectoryShared: work.resolve('shared/'),
      outputFile: work.resolve('output.json'),
      userDefines: PackageUserDefines(
        workspacePubspec: PackageUserDefinesSource(
          defines: {
            if (webGpu) kWebGpuUserDefine: true,
            if (tint != null) kTintUserDefine: tint,
            if (debugViews) 'flutter_scene_debug_views': true,
          },
          basePath: root,
        ),
      ),
    )
    ..setupBuildInput();
  builder.config.setupBuild(linkingEnabled: false);
  // No code assets is how a hook input names the web target. A native target
  // is named the way a native build names it, so the builders pick its
  // shader backends unchanged.
  if (targetOS != null) {
    CodeAssetExtension(
      targetArchitecture: Architecture.current,
      targetOS: OS.fromString(targetOS),
      linkModePreference: LinkModePreference.dynamic,
    ).setupBuildInput(builder);
  }
  final input = builder.build();

  final shipsThroughPubspec = generatedTreeShipsThroughPubspec;
  generatedTreeShipsThroughPubspec = false;
  try {
    final output = BuildOutputBuilder();
    if (build != null) {
      await build(input, output);
    } else {
      await buildDefaultWebAssets(input, output, scenes: scenes);
    }
  } finally {
    generatedTreeShipsThroughPubspec = shipsThroughPubspec;
  }

  final published = <String>[
    ..._publishDirectory(
      root.resolve('$generatedAssetsDirectory/'),
      destination,
      generatedAssetsDirectory,
    ),
    ...await _publishEngineFiles(input, destination),
  ]..sort();
  File.fromUri(destination.resolve(webAssetListingFileName))
    ..parent.createSync(recursive: true)
    ..writeAsStringSync('${jsonEncode(published)}\n');
}

/// The engine's shaders, every scene under `assets/` plus [scenes], and every
/// `.fmat` material under `assets/`.
Future<void> buildDefaultWebAssets(
  BuildInput input,
  BuildOutputBuilder output, {
  List<String> scenes = const [],
}) async {
  await buildEngineAssets(buildInput: input, buildOutput: output);
  buildScenes(
    buildInput: input,
    buildOutput: output,
    inputFilePaths: {
      ...discoverSceneSources(input.packageRoot),
      ...scenes,
    }.toList(),
  );
  await buildMaterials(buildInput: input, buildOutput: output);
}

Uri _directory(Uri uri) =>
    uri.path.endsWith('/') ? uri : uri.replace(path: '${uri.path}/');

String _packageName(Uri root) {
  final pubspec = File.fromUri(root.resolve('pubspec.yaml'));
  if (!pubspec.existsSync()) {
    throw StateError(
      'No pubspec.yaml in ${root.toFilePath()}. Run the build from the '
      "app's package root.",
    );
  }
  final name = RegExp(
    r'^name:\s*(\S+)',
    multiLine: true,
  ).firstMatch(pubspec.readAsStringSync());
  if (name == null) {
    throw StateError('${pubspec.path} names no package.');
  }
  return name.group(1)!;
}

// Mirrors [from] at [to]/[prefix], dropping what an earlier build left there.
// Returns the published keys.
List<String> _publishDirectory(Uri from, Uri to, String prefix) {
  final target = Directory.fromUri(to.resolve('$prefix/'));
  if (target.existsSync()) target.deleteSync(recursive: true);
  final source = Directory.fromUri(from);
  if (!source.existsSync()) return const [];
  final base = source.absolute.path;
  final keys = <String>[];
  for (final file in source.listSync(recursive: true).whereType<File>()) {
    final relative = file.absolute.path
        .substring(base.length)
        .replaceAll(r'\', '/');
    if (relative.split('/').last == generatedAssetsGitignoreFileName) continue;
    final key = '$prefix/$relative';
    final copy = File.fromUri(to.resolve(key));
    copy.parent.createSync(recursive: true);
    file.copySync(copy.path);
    keys.add(key);
  }
  return keys;
}

// Copies the data files the engine loads by key (its lookup tables and
// sample environment), which a Flutter build ships as the package's assets.
Future<List<String>> _publishEngineFiles(BuildInput input, Uri to) async {
  final engine = (await engineShaderIncludeDirectory(input)).resolve('../');
  final assets = readPubspecAssets(
    File.fromUri(engine.resolve('pubspec.yaml')),
  );
  final keys = <String>[];
  for (final asset in assets) {
    final file = File.fromUri(engine.resolve(asset));
    if (asset.startsWith(generatedAssetsDirectory) || !file.existsSync()) {
      continue;
    }
    final key = 'packages/$engineAssetPackage/$asset';
    final copy = File.fromUri(to.resolve(key));
    copy.parent.createSync(recursive: true);
    file.copySync(copy.path);
    keys.add(key);
  }
  return keys;
}
