/// The link-time half of the shader build: reads what the app being built can
/// reach and compiles the shader variants that fit it into the app's
/// generated tree, beside the generic ones every app ships.
library;

import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:hooks/hooks.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_core/src/gpu/shared/sidecar_hash.dart';
import 'package:scene_core/src/shader_variants/analysis/read_recorded_calls.dart';
import 'package:scene_world_3d/src/fmat/target_shader_bundle.dart';
import 'package:scene_world_3d/src/generated_assets/build_engine_assets.dart'
    show engineGlesLanguageVersion;
import 'package:scene_world_3d/src/generated_assets/engine_identity.dart';
import 'package:scene_world_3d/src/generated_assets/generated_file_names.dart';
import 'package:scene_world_3d/src/generated_assets/generated_tree.dart';
import 'package:scene_world_3d/src/generated_assets/wgsl_sidecar.dart';
import 'package:scene_world_3d/src/fmat/framework_shaders.dart';
import 'package:scene_world_3d/src/importer/build_cache.dart';
import 'package:scene_world_3d/src/shader_variants/scene_file_content.dart';
import 'package:scene_world_3d/src/shader_variants/shader_plan.dart';
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';
import 'package:yaml/yaml.dart';

/// The id of the variants bundle and its index in the app's generated tree.
const String shaderVariantsId = 'variants';

/// The user-define that turns the link-time variants on.
const String shaderVariantsDefine = 'shader_variants';

/// The user-define naming the app to build them into, for a workspace whose
/// root pubspec holds the defines of several apps.
const String shaderVariantsAppDefine = 'shader_variants_app';

// How many variants one compiler run takes. The compiler uses one core, so
// the variants are split over as many runs as there are cores.
const int _variantsPerRun = 4;

/// Builds the shader variants that fit the app [input] is linking, when its
/// `shader_variants` user-define is `exact`. Does nothing otherwise.
///
/// The variants go in the app's own generated tree, since a link hook cannot
/// add assets to a build, with an index the runtime reads to find them. The
/// generic variants stay, and draw whatever the plan did not foresee.
Future<void> linkShaderVariants({
  required LinkInput input,
  required LinkOutputBuilder output,
}) async {
  final mode = input.userDefines[shaderVariantsDefine];
  if (mode == null) return;
  if (mode != 'exact' && mode != 'generic') {
    throw ArgumentError(
      'scene_world_3d: the $shaderVariantsDefine user-define is "$mode". '
      'It takes generic or exact.',
    );
  }
  if (mode == 'generic') {
    // Variants an earlier exact build left in the app's tree would still
    // ship. With the define removed altogether nothing says where the app
    // is, so only the explicit setting can clear them.
    _dropFromExistingTree(input);
    return;
  }
  final options = HookOptions.of(input);
  final appRoot = _appRoot(input);
  final packageRoots = await _packageRoots();
  final plan = planShaders3D(
    readRecordedCalls(input.recordedUses),
    compiledOutLighting: options.compiledOutLightingFeatures,
    compiledOutMaterial: options.compiledOutMaterialFeatures,
    readFile: (path) {
      final file = _assetFile(path, appRoot, packageRoots);
      if (file == null || !file.existsSync()) return null;
      // Editing the file changes the plan.
      output.dependencies.add(file.uri);
      return readSceneFileContent(path, file.readAsBytesSync());
    },
  );

  final pubspec = File.fromUri(appRoot.resolve('pubspec.yaml'));
  final appName = _packageName(pubspec);
  final tree = GeneratedAssetTree.open(appRoot, appName, options: options)
    ..requireAssetEntry();
  final target = shaderBundleTargetKey(input);
  final identity = await engineIdentity();
  final bundleUri = tree.fileUri(
    GeneratedAssetFamily.shaderBundle,
    nameId: shaderVariantsId,
    extension: '.shaderbundle',
    variant: identity,
    target: target,
  );
  final indexUri = tree.fileUri(
    GeneratedAssetFamily.shaderVariants,
    nameId: shaderVariantsId,
    extension: '.json',
    variant: identity,
    target: target,
  );
  final writeWgsl = wgslSidecarsForBuild(input);
  final wgslUri = Uri.file(wgslSidecarPathFor(bundleUri.toFilePath()));
  // The hook's cache does not know about files written outside its output
  // directory, so they are inputs too, and one that goes missing reruns it.
  output.dependencies.addAll([pubspec.uri, bundleUri, indexUri]);

  void drop() {
    tree
      ..drop(
        GeneratedAssetFamily.shaderBundle,
        shaderVariantsId,
        target: target,
      )
      ..drop(GeneratedAssetFamily.wgsl, shaderVariantsId, target: target)
      ..drop(
        GeneratedAssetFamily.shaderVariants,
        shaderVariantsId,
        target: target,
      )
      ..save();
  }

  final genericStamp = _genericStamp(input, appRoot, target);
  if (genericStamp == null) {
    stderr.writeln(
      'scene_world_3d: no engine shader bundle is built for this target, so '
      'no shader variants are either.',
    );
    drop();
    return;
  }
  _writeReport(input, plan, appName, target);
  if (plan.variants.isEmpty) {
    stdout.writeln(
      'scene_world_3d: the generic shader variants already fit this app, so '
      'none are built for it.',
    );
    drop();
    return;
  }

  final stamp =
      '${await shaderBundleStamp(input, 'shader variants')} '
      'generic=$genericStamp '
      'plan=${shortHash([for (final v in plan.variants) '${v.entry}\n${v.source}'].join())}';
  void record() {
    tree
      ..recordFile(
        family: GeneratedAssetFamily.shaderBundle,
        id: shaderVariantsId,
        uri: bundleUri,
        stamp: stamp,
        owner: engineAssetPackage,
        target: target,
      )
      ..recordFile(
        family: GeneratedAssetFamily.shaderVariants,
        id: shaderVariantsId,
        uri: indexUri,
        stamp: stamp,
        owner: engineAssetPackage,
        target: target,
      );
    if (writeWgsl) {
      tree.recordFile(
        family: GeneratedAssetFamily.wgsl,
        id: shaderVariantsId,
        uri: wgslUri,
        stamp: stamp,
        owner: engineAssetPackage,
        target: target,
      );
    } else {
      tree.drop(GeneratedAssetFamily.wgsl, shaderVariantsId, target: target);
    }
    tree.save();
  }

  // A build for several architectures runs this hook once for each, and the
  // later runs find the first one's outputs here.
  if (tree.isFresh(GeneratedAssetFamily.shaderBundle, shaderVariantsId, stamp, [
    bundleUri,
    indexUri,
    if (writeWgsl) wgslUri,
  ], target: target)) {
    record();
    return;
  }

  final watch = Stopwatch()..start();
  final untrimmed = await _compile(input, output, plan.variants);
  final bytes = trimShaderBundle(
    untrimmed,
    shaderBundleBackendsForBuild(input),
  );
  writeGeneratedBytes(bundleUri, bytes);
  if (writeWgsl) {
    writeGeneratedString(
      wgslUri,
      await buildWgslSidecar(
        untrimmed,
        await TintProcessTranslator.resolve(input),
        shippedBundleHash: sidecarBundleHash(bytes),
      ),
    );
  }
  writeGeneratedString(
    indexUri,
    ShaderVariantIndex(
      genericStamp: genericStamp,
      variants: [for (final variant in plan.variants) variant.toIndexEntry()],
    ).encode(),
  );
  record();
  stdout.writeln(
    'scene_world_3d: built ${plan.variants.length} shader variants for this '
    'app (${(bytes.length / 1024).round()} KB) in '
    '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s',
  );
}

// The file an app loads as [path]: beside the app's pubspec, or under the
// package an asset key names.
File? _assetFile(String path, Uri appRoot, Map<String, Uri> packageRoots) {
  final segments = path.split('/');
  if (segments.length > 2 && segments.first == 'packages') {
    final root = packageRoots[segments[1]];
    return root == null
        ? null
        : File.fromUri(root.resolve(segments.skip(2).join('/')));
  }
  return File.fromUri(appRoot.resolve(path));
}

// Each package's root, from the package config of the app being built.
Future<Map<String, Uri>> _packageRoots() async {
  try {
    // Unsupported where a hook runs in process, as under a test.
    final config = await Isolate.packageConfig;
    if (config == null) return const {};
    final packages =
        (jsonDecode(File.fromUri(config).readAsStringSync()) as Map)['packages']
            as List;
    return {
      for (final package in packages.cast<Map>())
        package['name'] as String: Uri.directory(
          config.resolve(package['rootUri'] as String).toFilePath(),
        ),
    };
  } catch (_) {
    return const {};
  }
}

void _dropFromExistingTree(LinkInput input) {
  final appRoot = _appRoot(input);
  final pubspec = File.fromUri(appRoot.resolve('pubspec.yaml'));
  if (!pubspec.existsSync()) return;
  final tree = GeneratedAssetTree.openExisting(appRoot, _packageName(pubspec));
  if (tree == null) return;
  final target = shaderBundleTargetKey(input);
  tree
    ..drop(GeneratedAssetFamily.shaderBundle, shaderVariantsId, target: target)
    ..drop(GeneratedAssetFamily.wgsl, shaderVariantsId, target: target)
    ..drop(
      GeneratedAssetFamily.shaderVariants,
      shaderVariantsId,
      target: target,
    )
    ..save();
}

// The app the variants are built into: the one the workspace names, or the
// package whose pubspec holds the user-defines.
Uri _appRoot(LinkInput input) {
  final named = input.userDefines.path(shaderVariantsAppDefine);
  if (named != null) {
    final path = named.toFilePath();
    return Uri.directory(path);
  }
  // A string define resolves as a path beside the pubspec that holds it,
  // which locates that pubspec.
  return input.userDefines.path(shaderVariantsDefine)!.resolve('./');
}

String _packageName(File pubspec) {
  if (!pubspec.existsSync()) {
    throw StateError(
      'scene_world_3d: no pubspec.yaml at ${pubspec.parent.path}, where the '
      'shader variants are built. In a workspace, name the app with the '
      '$shaderVariantsAppDefine user-define.',
    );
  }
  final yaml = loadYaml(pubspec.readAsStringSync());
  final name = yaml is YamlMap ? yaml['name'] : null;
  if (name is! String) {
    throw StateError('scene_world_3d: ${pubspec.path} names no package.');
  }
  return name;
}

// The stamp of the generic engine bundle the app loads on [target]: the copy
// in its own tree when it builds one, else this package's.
String? _genericStamp(LinkInput input, Uri appRoot, String target) {
  for (final root in [appRoot, input.packageRoot]) {
    final file = File.fromUri(
      root.resolve('$generatedAssetsDirectory/$generatedManifestFileName'),
    );
    if (!file.existsSync()) continue;
    final GeneratedAssetManifest? manifest;
    try {
      manifest = GeneratedAssetManifest.decode(file.readAsStringSync());
    } on FormatException {
      continue;
    }
    final entry = manifest?.find(
      GeneratedAssetFamily.shaderBundle,
      'base',
      target: target,
    );
    if (entry != null && entry.owner == engineAssetPackage) return entry.stamp;
  }
  return null;
}

// Compiles [variants] into one bundle holding every backend, over as many
// compiler runs as there are cores.
Future<Uint8List> _compile(
  LinkInput input,
  LinkOutputBuilder output,
  List<PlannedVariant> variants,
) async {
  final shaders = await engineShaderIncludeDirectory(input);
  final entries = hookIntermediateDirectory(input, 'variant_entries');
  for (final variant in variants) {
    File.fromUri(
      entries.resolve('${variant.entry}.frag'),
    ).writeAsStringSync(variant.source);
  }
  final runs = math.max(
    1,
    math.min(
      Platform.numberOfProcessors,
      (variants.length / _variantsPerRun).ceil(),
    ),
  );
  final compiled = await Future.wait([
    for (var run = 0; run < runs; run++)
      () async {
        final outputFile = entries.resolve('variants_$run.shaderbundle');
        await compileShaderBundleManifest(
          buildInput: input,
          buildOutput: output,
          manifest: {
            for (var i = run; i < variants.length; i += runs)
              variants[i].entry: {
                'type': 'fragment',
                'file': '${variants[i].entry}.frag',
              },
          },
          entryRoot: entries,
          manifestDirectory: shaders,
          outputFile: outputFile,
          includeDirectories: [shaders],
          glesLanguageVersion: engineGlesLanguageVersion,
        );
        return File.fromUri(outputFile).readAsBytesSync();
      }(),
  ]);
  return compiled.length == 1 ? compiled.single : mergeShaderBundles(compiled);
}

/// Where a link hook leaves each build's plan, under a workspace's
/// `.dart_tool/hooks_runner/shared/scene_world_3d/link/<build>/`.
const String shaderPlanReportPath = 'shader_variants/shader_plan.json';

// Writes the plan beside the hook's other intermediates, for the report
// command and for anyone asking why a variant was or was not built.
void _writeReport(
  LinkInput input,
  ShaderPlan3D plan,
  String appName,
  String target,
) {
  File.fromUri(
    hookIntermediateDirectory(
      input,
      'shader_variants',
    ).resolve('shader_plan.json'),
  ).writeAsStringSync(
    const JsonEncoder.withIndent(
      '  ',
    ).convert({'app': appName, 'target': target, ...plan.toJson()}),
  );
}
