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
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;
import 'package:scene_3d/src/fmat/shader_bundle_lint.dart';
import 'package:scene_3d/src/fmat/target_shader_bundle.dart';
import 'package:scene_3d/src/generated_assets/build_engine_assets.dart'
    show engineGlesLanguageVersion;
import 'package:scene_3d/src/generated_assets/engine_identity.dart';
import 'package:scene_3d/src/generated_assets/generated_file_names.dart';
import 'package:scene_3d/src/generated_assets/generated_tree.dart';
import 'package:scene_3d/src/generated_assets/wgsl_sidecar.dart';
import 'package:scene_3d/src/fmat/framework_shaders.dart';
import 'package:scene_3d/src/importer/build_cache.dart';
import 'package:scene_3d/src/shader_chunks.dart' show shaderChunkId;
import 'package:scene_3d/src/shader_variants/scene_file_content.dart';
import 'package:scene_3d/src/shader_variants/shader_plan.dart';
import 'package:scene_3d/src/shader_variants/variant_index.dart';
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

/// Builds the shader variants that fit the app [input] is linking.
///
/// With the `shader_variants` user-define at `exact` it always does, and a
/// problem fails the build. With no define it does so for an app that is set
/// up to ship them (see [impliedShaderVariantsApp]) and leaves any other
/// alone, and a problem leaves the app on the generic variants. With
/// `generic` it builds none.
///
/// The variants go in the app's own generated tree, since a link hook cannot
/// add assets to a build, with an index the runtime reads to find them. The
/// generic variants stay, and draw whatever the plan did not foresee.
///
/// [engineTree] is the root of the package whose build hook wrote the
/// engine's shaders, and defaults to the root of [input]'s package.
Future<void> linkShaderVariants({
  required LinkInput input,
  required LinkOutputBuilder output,
  Uri? engineTree,
}) async {
  engineTree ??= input.packageRoot;
  final mode = input.userDefines[shaderVariantsDefine];
  if (mode != null && mode != 'exact' && mode != 'generic') {
    throw ArgumentError(
      'scene_3d: the $shaderVariantsDefine user-define is "$mode". '
      'It takes generic or exact.',
    );
  }
  if (mode == 'generic') {
    // Variants an earlier build left in the app's tree would still ship.
    _dropFromExistingTree(input);
    return;
  }
  if (mode == 'exact') {
    await _linkShaderVariants(input, output, _appRoot(input), engineTree);
    return;
  }
  final appRoot = impliedShaderVariantsApp(input, output: output);
  if (appRoot == null) return;
  try {
    await _linkShaderVariants(input, output, appRoot, engineTree);
  } catch (error) {
    // Nobody asked for these, so they never fail a build.
    stderr.writeln(
      'scene_3d: no shader variants were built for this app, so it '
      'draws with the generic ones. $error',
    );
    try {
      _reportFile(input).writeAsStringSync(
        const JsonEncoder.withIndent('  ').convert({'error': '$error'}),
      );
    } on FileSystemException {
      // The report is a courtesy.
    }
  }
}

/// The app to build shader variants for when no `shader_variants` define
/// asks: the one `shader_variants_app` names, or the one whose `.dart_tool`
/// this build writes under. Null when that is a workspace root, which holds
/// several apps, or lists no [generatedAssetsEntry] among its assets, without
/// which nothing built here would reach the app.
///
/// The pubspec is recorded in [output] whatever the answer, so adding the
/// entry later runs the hook again.
Uri? impliedShaderVariantsApp(LinkInput input, {LinkOutputBuilder? output}) {
  final named = input.userDefines.path(shaderVariantsAppDefine);
  final Uri root;
  if (named != null) {
    root = Uri.directory(named.toFilePath());
  } else {
    final segments = input.outputDirectoryShared.pathSegments;
    final at = segments.lastIndexOf('.dart_tool');
    if (at < 0) return null;
    root = input.outputDirectoryShared.replace(
      pathSegments: [...segments.take(at), ''],
    );
  }
  final pubspec = File.fromUri(root.resolve('pubspec.yaml'));
  if (!pubspec.existsSync()) return null;
  output?.dependencies.add(pubspec.uri);
  final Object? yaml;
  try {
    yaml = loadYaml(pubspec.readAsStringSync());
  } on YamlException {
    return null;
  }
  if (yaml is! YamlMap || yaml['name'] is! String) return null;
  if (named == null && yaml['workspace'] != null) return null;
  if (generatedTreeShipsThroughPubspec &&
      !readPubspecAssets(
        pubspec,
      ).contains(normalizeAssetEntry(generatedAssetsEntry))) {
    return null;
  }
  return root;
}

Future<void> _linkShaderVariants(
  LinkInput input,
  LinkOutputBuilder output,
  Uri appRoot,
  Uri engineTree,
) async {
  final options = HookOptions.of(input);
  final packageRoots = await _packageRoots();
  final pubspec = File.fromUri(appRoot.resolve('pubspec.yaml'));
  final appName = _packageName(pubspec);
  final target = shaderBundleTargetKey(input);
  File? assetFile(String path) {
    final file = _assetFile(path, input, appRoot, packageRoots);
    if (file == null || !file.existsSync()) return null;
    // Editing the file changes the plan.
    output.dependencies.add(file.uri);
    return file;
  }

  final planned = planShaders3D(
    readRecordedCalls(input.recordedUses),
    compiledOutLighting: options.compiledOutLightingFeatures,
    compiledOutMaterial: options.compiledOutMaterialFeatures,
    debugViews: options.debugViews,
    readFile: (path) {
      final file = assetFile(path);
      return file == null
          ? null
          : readSceneFileContent(path, file.readAsBytesSync());
    },
    readMaterial: (path) => assetFile(path)?.readAsStringSync(),
    locateMaterial: (path) {
      final text = assetFile(path)?.readAsStringSync();
      if (text == null) return null;
      final segments = path.split('/');
      final inPackage = segments.length > 2 && segments.first == 'packages';
      final package = inPackage ? segments[1] : appName;
      final ownerRoot = inPackage
          ? (package == input.packageName
                ? input.packageRoot
                : packageRoots[package])
          : appRoot;
      return _builtMaterial(
        text: text,
        package: package,
        path: inPackage ? segments.skip(2).join('/') : path,
        roots: [appRoot, ?ownerRoot],
        target: target,
      );
    },
  );

  final tree = GeneratedAssetTree.open(appRoot, appName, options: options)
    ..requireAssetEntry();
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
  // The files written into the app's tree are not listed. A dependency that
  // changes during a build makes the tool run the whole build again, which
  // every change of plan would then cost. As for the build hooks' outputs,
  // one deleted by hand comes back when an input next changes.
  output.dependencies.add(pubspec.uri);

  List<String> chunkIds(GeneratedAssetFamily family) =>
      _chunkIds(tree, family, target);

  void drop() {
    _dropChunks(tree, target);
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

  final genericStamp = _builtStamp(
    engineTree,
    output,
    appRoot,
    target,
    GeneratedAssetFamily.shaderBundle,
    'base',
  );
  // A variant standing in for a material bundle's entries is only right
  // beside that build of the bundle, so one whose bundle this build does not
  // hold is left out.
  final materialStamps = <String, String>{};
  for (final variant in planned.variants) {
    final key = materialBundleKey(variant.beside, variant.besidePackage);
    if (key == null || materialStamps.containsKey(key)) continue;
    final owner = variant.besidePackage;
    final stamp = _builtStamp(
      engineTree,
      output,
      appRoot,
      target,
      GeneratedAssetFamily.material,
      '${variant.beside}#shaderbundle',
      owner: owner ?? engineAssetPackage,
      ownerRoot: owner == null
          ? null
          : (owner == appName ? appRoot : packageRoots[owner]),
    );
    if (stamp != null) materialStamps[key] = stamp;
  }
  final plan = ShaderPlan3D(
    definitions: planned.definitions,
    entryPoints: planned.entryPoints,
    sceneFeatures: planned.sceneFeatures,
    loads: planned.loads,
    variants: [
      for (final variant in planned.variants)
        if (variant.beside == null ||
            materialStamps.containsKey(
              materialBundleKey(variant.beside, variant.besidePackage),
            ))
          variant,
    ],
    notes: planned.notes,
    declaredSceneFeatures: planned.declaredSceneFeatures,
  );
  if (genericStamp == null) {
    stderr.writeln(
      'scene_3d: no engine shader bundle is built for this target, so '
      'no shader variants are either.',
    );
    drop();
    return;
  }
  _writeReport(input, plan, appName, target);
  if (plan.variants.isEmpty) {
    stdout.writeln(
      'scene_3d: the generic shader variants already fit this app, so '
      'none are built for it.',
    );
    drop();
    return;
  }

  // A target that fetches its shaders gets one chunk a variant, so a page
  // downloads the ones it draws with.
  final chunked = shaderChunksForBuild(input);
  final stamp =
      '${await shaderBundleStamp(input, 'shader variants')} '
      'generic=$genericStamp '
      '${[for (final MapEntry(:key, :value) in materialStamps.entries) '$key=$value '].join()}'
      'plan=${shortHash([for (final v in plan.variants) '${v.entry}\n${v.source}', ...plan.notes].join())}'
      '${chunked ? ' chunks=1' : ''}';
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
  // A split bundle with no chunk on record has lost its variants.
  final chunksRecorded =
      !chunked || chunkIds(GeneratedAssetFamily.shaderBundle).isNotEmpty;
  if (chunksRecorded &&
      tree.isFresh(
        GeneratedAssetFamily.shaderBundle,
        shaderVariantsId,
        stamp,
        [
          bundleUri,
          indexUri,
          if (writeWgsl) wgslUri,
          for (final family in [
            GeneratedAssetFamily.shaderBundle,
            if (writeWgsl) GeneratedAssetFamily.wgsl,
          ])
            for (final id in chunkIds(family))
              ?tree.recordedUri(family, id, target: target),
        ],
        owner: engineAssetPackage,
        target: target,
      )) {
    // The lint ran when these were made, by a run with its own report, so
    // its findings come from the index they share.
    final made = ShaderVariantIndex.decode(
      File.fromUri(indexUri).readAsStringSync(),
    );
    final shipped = {
      for (final variant in made?.variants ?? const <ShaderVariantIndexEntry>[])
        variant.entry,
    };
    _writeReport(
      input,
      plan,
      appName,
      target,
      leftOut: {
        for (final variant in plan.variants)
          if (!shipped.contains(variant.entry))
            variant.entry:
                made?.leftOut[variant.entry] ??
                const ['left out by the build that made these variants'],
      },
    );
    record();
    return;
  }

  final watch = Stopwatch()..start();
  final untrimmed = await _compile(input, output, plan.variants);
  // A variant that compiled into a shape some backend mishandles stays out
  // of the index, so nothing draws with it.
  final problems = lintShaderBundle(
    fb.ShaderBundle(untrimmed),
    {for (final variant in plan.variants) variant.entry: variant.source},
    {
      for (final variant in plan.variants)
        if (variant.bound.isNotEmpty) variant.entry: variant.bound,
    },
  );
  if (problems.isNotEmpty) {
    stderr.writeln(
      'scene_3d: shader variants that may misbehave on some backends '
      'are left out, and their draws use the generic ones:\n'
      '${describeLintProblems(problems)}',
    );
  }
  final sound = [
    for (final variant in plan.variants)
      if (!problems.containsKey(variant.entry)) variant,
  ];
  if (problems.isNotEmpty) {
    _writeReport(input, plan, appName, target, leftOut: problems);
  }
  final bytes = trimShaderBundle(
    untrimmed,
    shaderBundleBackendsForBuild(input),
    stripSource: shaderChunksForBuild(input),
  );
  String? wgsl;
  if (writeWgsl) {
    try {
      wgsl = await buildWgslSidecar(
        untrimmed,
        await TintProcessTranslator.resolve(input),
        shippedBundleHash: sidecarBundleHash(bytes),
      );
    } catch (error) {
      // The variants are extra, so they never fail a build.
      stderr.writeln(
        'scene_3d: the shader variants did not translate for WebGPU, '
        'so this app draws with the generic ones. $error',
      );
      drop();
      return;
    }
  }
  final split = chunked
      ? splitShaderBundle(bytes, wgsl, (entry) => entry)
      : null;
  writeGeneratedBytes(bundleUri, split?.core ?? bytes);
  if (wgsl != null) writeGeneratedString(wgslUri, split?.coreWgsl ?? wgsl);
  final written = <String>{};
  for (final MapEntry(key: chunk, value: part)
      in (split?.chunks ?? const {}).entries) {
    final id = shaderChunkId(shaderVariantsId, chunk);
    written.add(id);
    final uri = tree.fileUri(
      GeneratedAssetFamily.shaderBundle,
      nameId: id,
      extension: '.shaderbundle',
      variant: identity,
      target: target,
    );
    writeGeneratedBytes(uri, part.bundle);
    tree.recordFile(
      family: GeneratedAssetFamily.shaderBundle,
      id: id,
      uri: uri,
      stamp: stamp,
      owner: engineAssetPackage,
      target: target,
    );
    final sidecar = part.wgsl;
    if (sidecar == null) {
      tree.drop(GeneratedAssetFamily.wgsl, id, target: target);
      continue;
    }
    final sidecarUri = Uri.file(wgslSidecarPathFor(uri.toFilePath()));
    writeGeneratedString(sidecarUri, sidecar);
    tree.recordFile(
      family: GeneratedAssetFamily.wgsl,
      id: id,
      uri: sidecarUri,
      stamp: stamp,
      owner: engineAssetPackage,
      target: target,
    );
  }
  // A chunk an earlier build wrote and this one did not would still load.
  _dropChunks(tree, target, keep: written);
  writeGeneratedString(
    indexUri,
    ShaderVariantIndex(
      genericStamp: genericStamp,
      materialStamps: materialStamps,
      variants: [for (final variant in sound) variant.toIndexEntry()],
      attention: [...plan.notes, ..._leftOutLines(plan, problems)],
      leftOut: problems,
    ).encode(),
  );
  record();
  stdout.writeln(
    'scene_3d: built ${sound.length} shader variants for this '
    'app (${(bytes.length / 1024).round()} KB) in '
    '${(watch.elapsedMilliseconds / 1000).toStringAsFixed(1)} s',
  );
}

// The file an app loads as [path]: beside the app's pubspec, or under the
// package an asset key names.
File? _assetFile(
  String path,
  LinkInput input,
  Uri appRoot,
  Map<String, Uri> packageRoots,
) {
  final segments = path.split('/');
  if (segments.length > 2 && segments.first == 'packages') {
    // This package's own files need no package config, which a hook run in
    // process has none of.
    final root = segments[1] == input.packageName
        ? input.packageRoot
        : packageRoots[segments[1]];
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

// The chunks a web build splits the variants bundle into, one a variant,
// which an earlier run recorded.
List<String> _chunkIds(
  GeneratedAssetTree tree,
  GeneratedAssetFamily family,
  String target,
) => tree.idsStartingWith(
  family,
  shaderChunkId(shaderVariantsId, ''),
  target: target,
);

// Drops every recorded chunk but the ones in [keep].
void _dropChunks(
  GeneratedAssetTree tree,
  String target, {
  Set<String> keep = const {},
}) {
  for (final family in [
    GeneratedAssetFamily.shaderBundle,
    GeneratedAssetFamily.wgsl,
  ]) {
    for (final id in _chunkIds(tree, family, target)) {
      if (!keep.contains(id)) tree.drop(family, id, target: target);
    }
  }
}

void _dropFromExistingTree(LinkInput input) {
  final appRoot = _appRoot(input);
  final pubspec = File.fromUri(appRoot.resolve('pubspec.yaml'));
  if (!pubspec.existsSync()) return;
  final tree = GeneratedAssetTree.openExisting(appRoot, _packageName(pubspec));
  if (tree == null) return;
  final target = shaderBundleTargetKey(input);
  _dropChunks(tree, target);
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
      'scene_3d: no pubspec.yaml at ${pubspec.parent.path}, where the '
      'shader variants are built. In a workspace, name the app with the '
      '$shaderVariantsAppDefine user-define.',
    );
  }
  final yaml = loadYaml(pubspec.readAsStringSync());
  final name = yaml is YamlMap ? yaml['name'] : null;
  if (name is! String) {
    throw StateError('scene_3d: ${pubspec.path} names no package.');
  }
  return name;
}

// The stamp of [owner]'s generated [family] entry [id] the app loads on
// [target]: the copy in its own tree when it builds one, else the one in
// [ownerRoot], which is [engineTree] when not given.
//
// The entry's file becomes a dependency of the hook, so a build hook that
// rebuilds it (an edit to another material of the same bundle, say) has the
// variants built beside it rebuilt too. A build hook wrote it before this
// hook started, so it never changes under this run.
String? _builtStamp(
  Uri engineTree,
  LinkOutputBuilder output,
  Uri appRoot,
  String target,
  GeneratedAssetFamily family,
  String id, {
  String owner = engineAssetPackage,
  Uri? ownerRoot,
}) {
  for (final root in [appRoot, ownerRoot ?? engineTree]) {
    final entry = _manifestAt(root)?.find(family, id, target: target);
    if (entry == null || entry.owner != owner) continue;
    output.dependencies.add(
      root.resolve('$generatedAssetsDirectory/${entry.file}'),
    );
    return entry.stamp;
  }
  return null;
}

GeneratedAssetManifest? _manifestAt(Uri root) {
  final file = File.fromUri(
    root.resolve('$generatedAssetsDirectory/$generatedManifestFileName'),
  );
  if (!file.existsSync()) return null;
  try {
    return GeneratedAssetManifest.decode(file.readAsStringSync());
  } on FormatException {
    return null;
  }
}

// The bundle [package]'s material at [path] was built into for [target],
// from the first of [roots] whose generated tree holds it, or null when none
// does or its build recorded no defines.
BuiltMaterialSource? _builtMaterial({
  required String text,
  required String package,
  required String path,
  required List<Uri> roots,
  required String target,
}) {
  String id(String source) => source.endsWith('.fmat')
      ? source.substring(0, source.length - '.fmat'.length)
      : source;
  for (final root in roots) {
    final manifest = _manifestAt(root);
    if (manifest == null) continue;
    for (final entry in manifest.ofFamily(GeneratedAssetFamily.material)) {
      // The bundle's index, not one of the files beside it.
      if (entry.id.contains('#')) continue;
      if (entry.owner != package || entry.target != target) continue;
      final Object? index;
      try {
        index = jsonDecode(
          File.fromUri(
            root.resolve('$generatedAssetsDirectory/${entry.file}'),
          ).readAsStringSync(),
        );
      } on Object {
        continue;
      }
      if (index is! Map) continue;
      final materials = index['materials'];
      final defines = index['defines'];
      final includes = index['includeDirectories'];
      if (materials is! Map || defines is! List) continue;
      for (final material in materials.values) {
        if (material is! Map) continue;
        final source = material['source'];
        if (source is! String || id(source) != id(path)) continue;
        return BuiltMaterialSource(
          text: text,
          package: package,
          path: path,
          bundle: entry.id,
          defines: [...defines.whereType<String>()],
          includeDirectories: [
            if (includes is List)
              for (final directory in includes.whereType<String>())
                root.resolve(directory),
          ],
        );
      }
    }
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
  // Two bundles may each have a file of the same name, so only variants with
  // the same include path share a run.
  final byIncludes = <String, List<PlannedVariant>>{};
  for (final variant in variants) {
    (byIncludes[variant.includeDirectories.join(' ')] ??= []).add(variant);
  }
  final runs = [
    for (final group in byIncludes.values)
      ...() {
        final count = math.max(
          1,
          math.min(
            Platform.numberOfProcessors,
            (group.length / _variantsPerRun).ceil(),
          ),
        );
        return [
          for (var run = 0; run < count; run++)
            [for (var i = run; i < group.length; i += count) group[i]],
        ];
      }(),
  ];
  final compiled = await Future.wait([
    for (final (run, group) in runs.indexed)
      () async {
        final outputFile = entries.resolve('variants_$run.shaderbundle');
        await compileShaderBundleManifest(
          buildInput: input,
          buildOutput: output,
          manifest: {
            for (final variant in group)
              variant.entry: {
                'type': 'fragment',
                'file': '${variant.entry}.frag',
              },
          },
          entryRoot: entries,
          manifestDirectory: shaders,
          outputFile: outputFile,
          includeDirectories: [shaders, ...group.first.includeDirectories],
          glesLanguageVersion: engineGlesLanguageVersion,
        );
        return File.fromUri(outputFile).readAsBytesSync();
      }(),
  ]);
  return compiled.length == 1 ? compiled.single : mergeShaderBundles(compiled);
}

/// Where a link hook leaves each build's plan, under a workspace's
/// `.dart_tool/hooks_runner/shared/scene_3d/link/<build>/`.
const String shaderPlanReportPath = 'shader_variants/shader_plan.json';

// Writes the plan beside the hook's other intermediates, for the report
// command and for anyone asking why a variant was or was not built.
//
// [leftOut] holds each planned variant that does not ship and why, which a
// successful build shows nowhere else.
void _writeReport(
  LinkInput input,
  ShaderPlan3D plan,
  String appName,
  String target, {
  Map<String, List<String>> leftOut = const {},
}) {
  _reportFile(input).writeAsStringSync(
    const JsonEncoder.withIndent('  ').convert({
      'app': appName,
      'target': target,
      ...plan.toJson(),
      if (leftOut.isNotEmpty)
        'left_out': [
          for (final MapEntry(:key, :value) in leftOut.entries)
            {'entry': key, 'problems': value},
        ],
    }),
  );
}

// One line for each material or shader with variants left out, with why.
List<String> _leftOutLines(
  ShaderPlan3D plan,
  Map<String, List<String>> problems,
) {
  final byFamily = <String, Set<String>>{};
  for (final variant in plan.variants) {
    final found = problems[variant.entry];
    if (found != null) (byFamily[variant.family] ??= {}).addAll(found);
  }
  return [
    for (final MapEntry(:key, :value) in byFamily.entries)
      'No variant of $key is in the app, because it ${value.join(', and ')}.',
  ];
}

File _reportFile(LinkInput input) => File.fromUri(
  hookIntermediateDirectory(
    input,
    'shader_variants',
  ).resolve('shader_plan.json'),
);
