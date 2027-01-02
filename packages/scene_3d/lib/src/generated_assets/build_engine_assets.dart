/// Builds flutter_scene's own engine assets, the engine shader bundles (base,
/// parallax, canvas, and compute) and the physical and terrain material
/// bundles.
///
/// flutter_scene's own `hook/build.dart` calls [buildOwnEngineAssets], so a
/// consumer needs no hook of their own. It writes into flutter_scene's own
/// `flutter_scene_generated/`, one directory per target, which its pubspec
/// lists with a platform filter each. Every output is stamped
/// with the identity of the engine that compiled it, because a shader bundle is
/// only valid for that engine, so one pub cache shared by projects on different
/// Flutter versions rebuilds on each switch instead of loading a bundle the
/// engine cannot read.
///
/// [buildEngineAssets] is the app-side override: the same build, into the app's
/// own tree, from the app's hook.
///
/// The surface debug views are compiled out unless the app sets flutter_scene's
/// `debug_views` hook user-define in its pubspec (the workspace root's, in a
/// pub workspace). An app hook calling [buildEngineAssets] reads
/// `flutter_scene_debug_views` under the app's own name instead, since a hook
/// sees only its own package's defines:
///
/// ```yaml
/// hooks:
///   user_defines:
///     flutter_scene:
///       debug_views: true
///     my_app:
///       flutter_scene_debug_views: true
/// ```
///
/// `lighting_features` (`flutter_scene_lighting_features` for an app hook)
/// compiles lit features a project never uses out of every lit shader, which
/// shortens their first-draw compile (see [LightingFeature]):
///
/// ```yaml
/// hooks:
///   user_defines:
///     flutter_scene:
///       lighting_features:
///         irradiance_field: false
///         rect_area_lights: false
/// ```
///
/// `material_features` (`flutter_scene_material_features` for an app hook)
/// leaves out optional material shader families, which otherwise ship in
/// bundles that load on first use (see [MaterialFeature]):
///
/// ```yaml
/// hooks:
///   user_defines:
///     flutter_scene:
///       material_features:
///         parallax_occlusion: false
/// ```
library;

import 'dart:convert';
import 'dart:io';

import 'package:hooks/hooks.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import '../fmat/build_materials.dart'
    show
        MaterialAssetMode,
        buildBundledPhysicalMaterials,
        buildBundledStylizedMaterials,
        buildBundledTerrainMaterials;
import '../fmat/framework_shaders.dart';
import '../fmat/target_shader_bundle.dart';
import '../importer/build_cache.dart';
import 'engine_identity.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'generated_tree.dart';
import 'lighting_features.dart';
import 'material_features.dart';
import 'standard_entries.dart';
import '../shader_chunks.dart';
import '../shader_variants/engine_sources.dart'
    show stylizedMaterialBundleId, terrainMaterialBundleId;
import 'wgsl_sidecar.dart' show bundleComputeUnreflected, wgslSidecarPathFor;

/// The package flutter_scene's engine assets are recorded as belonging to.
const String _engineOwner = engineAssetPackage;

/// The manifest of the engine's shader bundle, relative to flutter_scene's root.
const String _baseBundleManifest = 'shaders/base.shaderbundle.json';

/// The parallax bundle's silhouette entries, left out with
/// [MaterialFeature.parallaxSilhouette].
bool isParallaxSilhouetteEntry(String name) => name.startsWith('Parallax');

/// The manifest of the text and 2D bundle, which loads on first use.
const String _canvasBundleManifest = 'shaders/canvas.shaderbundle.json';

/// The manifest of the points bundle (points, eye-dome lighting and the id
/// pass), which loads on first use.
const String _pointsBundleManifest = 'shaders/points.shaderbundle.json';

/// The manifest of the engine's compute shaders, relative to flutter_scene's
/// root. Kept out of the base bundle so a device without compute never loads
/// them, and built for every target anyway, since every compiler accepts a
/// compute entry (OpenGL ES gets an unused GLSL ES 3.10 variant).
const String _computeBundleManifest = 'shaders/compute.shaderbundle.json';

/// GLSL ES 3.00 for the OpenGL ES dialect. The radiance sampling uses
/// textureLod, which is core in 300 es; the 1.00 form needs
/// GL_EXT_shader_texture_lod, which software GL stacks (Mesa llvmpipe, Android
/// emulators) reject at compile time. Sets the native GLES floor at OpenGL
/// ES 3.0.
const int engineGlesLanguageVersion = 300;

/// Builds the engine's shaders from flutter_scene's own hook into its own
/// generated tree.
///
/// Always the tree, even when the toolchain has data assets. One build runs
/// this hook several times, and only some runs carry data assets, so a run
/// without them would write the tree anyway and the app would ship both
/// copies. Nothing a run can read says whether another run in the same build
/// registers data assets.
Future<void> buildOwnEngineAssets({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
}) => _build(
  buildInput: buildInput,
  buildOutput: buildOutput,
  options: HookOptions.of(buildInput),
);

/// Builds the engine's shaders into the app's generated tree, from the app's
/// `hook/build.dart` (which `dart run flutter_scene:init` writes for you).
///
/// Optional. flutter_scene's own hook already builds them; this puts the
/// outputs in the app's tree instead, which is what an app wants when it
/// prefers to own every generated asset it ships.
///
/// [debugViews] compiles the surface debug views in. It defaults to the app's
/// `flutter_scene_debug_views` hook user-define, since an app hook cannot read
/// flutter_scene's own.
Future<void> buildEngineAssets({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  bool? debugViews,
}) => _build(
  buildInput: buildInput,
  buildOutput: buildOutput,
  options: HookOptions(
    debugViews: debugViews ?? HookOptions.of(buildInput).debugViews,
    compiledOutLightingFeatures: HookOptions.of(
      buildInput,
    ).compiledOutLightingFeatures,
    compiledOutMaterialFeatures: HookOptions.of(
      buildInput,
    ).compiledOutMaterialFeatures,
  ),
);

Future<void> _build({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  required HookOptions options,
}) async {
  final debugViews = options.debugViews;
  final lightingOff = options.compiledOutLightingFeatures;
  final materialOff = options.compiledOutMaterialFeatures;
  // flutter_scene's own root, the parent of its shader include directory.
  final root = (await engineShaderIncludeDirectory(buildInput)).resolve('../');
  if (materialOff.contains(MaterialFeature.parallaxOcclusion)) {
    _dropEngineShaderBundle(buildInput, 'parallax');
  }
  if (materialOff.contains(MaterialFeature.triplanar)) {
    _dropEngineShaderBundle(buildInput, 'triplanar');
  }
  if (materialOff.contains(MaterialFeature.canvas)) {
    _dropEngineShaderBundle(buildInput, 'canvas');
  }
  if (materialOff.contains(MaterialFeature.terrain)) {
    _dropEngineMaterialBundle(buildInput, terrainMaterialBundleId);
  }
  if (materialOff.contains(MaterialFeature.stylized)) {
    _dropEngineMaterialBundle(buildInput, stylizedMaterialBundleId);
  }
  final identity = await engineIdentity();
  // The compiler runs on one core, and these bundles compile side by side.
  // They write separate intermediates and never await between publishing a
  // file and saving the tree.
  await Future.wait([
    _buildEngineShaderBundle(
      buildInput: buildInput,
      buildOutput: buildOutput,
      sourceRoot: root,
      id: 'base',
      manifestPath: _baseBundleManifest,
      debugViews: debugViews,
      lightingOff: lightingOff,
      materialOff: materialOff,
      genericVariantsMarker: options.genericShaderVariants,
    ),
    if (!materialOff.contains(MaterialFeature.parallaxOcclusion))
      _buildEngineShaderBundle(
        buildInput: buildInput,
        buildOutput: buildOutput,
        sourceRoot: root,
        id: 'parallax',
        debugViews: debugViews,
        lightingOff: lightingOff,
        materialOff: materialOff,
        keepEntry: materialOff.contains(MaterialFeature.parallaxSilhouette)
            ? (name) => !isParallaxSilhouetteEntry(name)
            : null,
      ),
    if (!materialOff.contains(MaterialFeature.triplanar))
      _buildEngineShaderBundle(
        buildInput: buildInput,
        buildOutput: buildOutput,
        sourceRoot: root,
        id: 'triplanar',
        debugViews: debugViews,
        lightingOff: lightingOff,
        materialOff: materialOff,
      ),
    if (!materialOff.contains(MaterialFeature.canvas))
      _buildEngineShaderBundle(
        buildInput: buildInput,
        buildOutput: buildOutput,
        sourceRoot: root,
        id: 'canvas',
        manifestPath: _canvasBundleManifest,
        debugViews: debugViews,
        lightingOff: lightingOff,
        materialOff: materialOff,
      ),
    _buildEngineShaderBundle(
      buildInput: buildInput,
      buildOutput: buildOutput,
      sourceRoot: root,
      id: 'points',
      manifestPath: _pointsBundleManifest,
      debugViews: debugViews,
      lightingOff: lightingOff,
      materialOff: materialOff,
    ),
    buildEngineComputeShaderBundle(
      buildInput: buildInput,
      buildOutput: buildOutput,
    ),
    buildBundledPhysicalMaterials(
      buildInput: buildInput,
      buildOutput: buildOutput,
      sourceRoot: root,
      owner: _engineOwner,
      assetMode: MaterialAssetMode.generatedTree,
      // Engine-compiled like the base bundle, so its name separates engines
      // too.
      fileVariant: identity,
      debugViews: debugViews,
      compiledOutLightingFeatures: lightingOff,
      compiledOutMaterialFeatures: materialOff,
    ),
    if (!materialOff.contains(MaterialFeature.terrain))
      buildBundledTerrainMaterials(
        buildInput: buildInput,
        buildOutput: buildOutput,
        sourceRoot: root,
        owner: _engineOwner,
        fileVariant: identity,
        debugViews: debugViews,
        compiledOutLightingFeatures: lightingOff,
      ),
    if (!materialOff.contains(MaterialFeature.stylized))
      buildBundledStylizedMaterials(
        buildInput: buildInput,
        buildOutput: buildOutput,
        sourceRoot: root,
        owner: _engineOwner,
        fileVariant: identity,
        debugViews: debugViews,
        compiledOutLightingFeatures: lightingOff,
      ),
  ]);
}

/// Builds the engine's compute shader bundle, as [buildOwnEngineAssets] does.
/// It has no lit or debug-view entries, so no hook option reaches it.
@visibleForTesting
Future<void> buildEngineComputeShaderBundle({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
}) async => _buildEngineShaderBundle(
  buildInput: buildInput,
  buildOutput: buildOutput,
  sourceRoot: (await engineShaderIncludeDirectory(buildInput)).resolve('../'),
  id: 'compute',
  manifestPath: _computeBundleManifest,
  debugViews: false,
  lightingOff: const {},
  materialOff: const {},
  // WebGPU runs without compute, so an SDK too old to describe it still
  // builds.
  skipUnreflectedWgslSidecar: true,
);

// Drops a bundle a build stopped producing, so a stale copy cannot load.
void _dropEngineShaderBundle(BuildInput buildInput, String id) {
  final tree = GeneratedAssetTree.open(
    buildInput.packageRoot,
    buildInput.packageName,
    options: HookOptions.of(buildInput),
  );
  final target = shaderBundleTargetKey(buildInput);
  tree
    ..drop(GeneratedAssetFamily.shaderBundle, id, target: target)
    ..drop(GeneratedAssetFamily.wgsl, id, target: target)
    ..save();
}

// Drops a material bundle a build stopped producing.
void _dropEngineMaterialBundle(BuildInput buildInput, String id) {
  final tree = GeneratedAssetTree.open(
    buildInput.packageRoot,
    buildInput.packageName,
    options: HookOptions.of(buildInput),
  );
  final target = shaderBundleTargetKey(buildInput);
  for (final part in ['', '#shaderbundle', '#sidecar', '#wgsl']) {
    tree.drop(GeneratedAssetFamily.material, '$id$part', target: target);
  }
  tree.save();
}

/// Builds the engine shader bundle [id] from the manifest at [manifestPath]
/// and the entries the feature registry writes for it. A bundle with no
/// [manifestPath] holds only the registry's.
///
/// The base bundle carries a marker entry per left-out material feature;
/// [keepEntry], when given, drops the manifest entries it rejects.
/// [skipUnreflectedWgslSidecar] is [buildTargetShaderBundle]'s.
Future<void> _buildEngineShaderBundle({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  required Uri sourceRoot,
  required String id,
  String? manifestPath,
  required bool debugViews,
  required Set<LightingFeature> lightingOff,
  required Set<MaterialFeature> materialOff,
  bool genericVariantsMarker = false,
  bool Function(String entry)? keepEntry,
  bool skipUnreflectedWgslSidecar = false,
}) async {
  final isBase = id == 'base';
  final markers = isBase ? materialOff : const <MaterialFeature>{};
  final shaders = sourceRoot.resolve('shaders/');
  final manifestFile = manifestPath == null
      ? null
      : File.fromUri(sourceRoot.resolve(manifestPath));
  if (manifestFile != null && !manifestFile.existsSync()) {
    throw Exception(
      'flutter_scene: the engine shader manifest is missing at '
      '${manifestFile.path}.',
    );
  }

  // Every framework GLSL file is an input, since the entries `#include` each
  // other and the manifest names only the entry points. They are small, so
  // hashing all of them is cheaper than tracking includes.
  final sources =
      Directory.fromUri(
          shaders,
        ).listSync(followLinks: false).whereType<File>().toList()
        ..sort((a, b) => a.path.compareTo(b.path));
  for (final file in sources) {
    buildOutput.dependencies.add(file.uri);
  }

  final options = HookOptions.of(buildInput);
  final chunked = isChunkedEngineBundle(id) && shaderChunksForBuild(buildInput);
  final stampBuffer = StringBuffer(
    await shaderBundleStamp(
      buildInput,
      // Names the views' layout, so a bundle with them compiled into every
      // entry is rebuilt with twins.
      'engine bundle=$id debug_views=${debugViews ? 'twins' : false} '
      'lighting_off=${describeCompiledOutLightingFeatures(lightingOff)} '
      'material_off=${describeCompiledOutMaterialFeatures(materialOff)}'
      '${genericVariantsMarker ? ' generic_variants' : ''}'
      '${chunked ? ' chunks=4' : ''}',
    ),
  );
  for (final file in sources) {
    stampBuffer.write(
      ' ${file.uri.pathSegments.last}='
      '${sourceFingerprint(file, strict: options.strictHashing)}',
    );
  }
  // The entries the build writes from the feature registry are inputs too.
  stampBuffer.write(' generated=${jsonEncode(generatedManifestEntries(id))}');
  final stamp = stampBuffer.toString();

  final tree = GeneratedAssetTree.open(
    buildInput.packageRoot,
    buildInput.packageName,
    options: options,
  )..requireAssetEntry();
  // The compiled bundle is valid only for the engine that produced it and
  // only for the backends it was trimmed to, so both are part of the file
  // name. Builds on different Flutter versions, or for different platforms,
  // sharing this directory then write different files instead of racing on
  // one, and the sweep drops the one no longer named by the manifest.
  final target = shaderBundleTargetKey(buildInput);
  final variant =
      '${await engineIdentity()}'
      '${debugViews ? debugViewsVariantSuffix : ''}'
      '${lightingFeaturesVariantSuffix(lightingOff)}'
      '${materialFeaturesVariantSuffix(materialOff)}';
  final outputUri = tree.fileUri(
    GeneratedAssetFamily.shaderBundle,
    nameId: id,
    extension: '.shaderbundle',
    variant: variant,
    target: target,
  );
  // A bundle built without its sidecar is fresh without one.
  final wgslUri =
      wgslSidecarsForBuild(buildInput) &&
          !(skipUnreflectedWgslSidecar && _computeUnreflected(outputUri))
      ? Uri.file(wgslSidecarPathFor(outputUri.toFilePath()))
      : null;
  // The chunks a split bundle was written as, which are outputs too.
  final chunkUris = [
    for (final family in [
      GeneratedAssetFamily.shaderBundle,
      if (wgslUri != null) GeneratedAssetFamily.wgsl,
    ])
      for (final chunk in tree.idsStartingWith(
        family,
        shaderChunkId(id, ''),
        target: target,
      ))
        ?tree.recordedUri(family, chunk, target: target),
  ];
  if (tree.isFresh(
    GeneratedAssetFamily.shaderBundle,
    id,
    stamp,
    [outputUri, ?wgslUri, ...chunkUris],
    owner: _engineOwner,
    target: target,
  )) {
    tree.recordFile(
      family: GeneratedAssetFamily.shaderBundle,
      id: id,
      uri: outputUri,
      stamp: stamp,
      owner: _engineOwner,
      target: target,
    );
    // Recorded again too, or the sweep in save() deletes it; dropped when the
    // switch is off, or a recorded sidecar outlives it.
    if (wgslUri == null) {
      tree.drop(GeneratedAssetFamily.wgsl, id, target: target);
    } else if (File.fromUri(wgslUri).existsSync()) {
      tree.recordFile(
        family: GeneratedAssetFamily.wgsl,
        id: id,
        uri: wgslUri,
        stamp: stamp,
        owner: _engineOwner,
        target: target,
      );
    }
    tree.save();
    return;
  }

  // The compiler resolves a manifest entry's `file` against its working
  // directory, which it only reads: flutter_scene's own root, or the directory
  // of the debug-view wrappers.
  var manifest = withGeneratedEntries(
    manifestFile == null
        ? const {}
        : (jsonDecode(manifestFile.readAsStringSync()) as Map)
              .cast<String, Object?>(),
    id,
  );
  if (keepEntry != null) {
    manifest = {
      for (final MapEntry(:key, :value) in manifest.entries)
        if (keepEntry(key)) key: value,
    };
  }
  var entryRoot = sourceRoot;
  // An entry with defines of its own needs a wrapper to carry them.
  final hasDefines = manifest.values.any(
    (entry) => entry is Map && entry[manifestDefinesKey] != null,
  );
  if (debugViews ||
      lightingOff.isNotEmpty ||
      markers.isNotEmpty ||
      genericVariantsMarker ||
      hasDefines) {
    entryRoot = hookIntermediateDirectory(buildInput, 'engine_entries_$id');
    manifest = wrapEngineManifest(
      manifest,
      entryRoot,
      shaders,
      debugViews: debugViews,
      lightingOff: lightingOff,
      lightingMarkers: isBase,
      materialOff: markers,
      genericVariantsMarker: genericVariantsMarker,
    );
  }
  if (manifestFile != null) buildOutput.dependencies.add(manifestFile.uri);

  stdout.writeln(
    isBase
        ? 'flutter_scene: compiling the engine shader bundle'
        : 'flutter_scene: compiling the $id shader bundle',
  );
  await buildTargetShaderBundle(
    buildInput: buildInput,
    buildOutput: buildOutput,
    bundleName: id,
    manifest: manifest,
    entryRoot: entryRoot,
    manifestDirectory: shaders,
    includeDirectories: [shaders],
    glesLanguageVersion: engineGlesLanguageVersion,
    assetMode: TargetShaderBundleAssetMode.generatedTree,
    owner: _engineOwner,
    stamp: stamp,
    fileVariant: variant,
    skipUnreflectedWgslSidecar: skipUnreflectedWgslSidecar,
    chunkOf: chunked ? (entry) => engineShaderChunkOf(id, entry) : null,
  );
}

// Whether the bundle already built at [bundle] has compute shaders its format
// cannot describe. False when there is none yet.
bool _computeUnreflected(Uri bundle) {
  final file = File.fromUri(bundle);
  return file.existsSync() && bundleComputeUnreflected(file.readAsBytesSync());
}

/// Points every entry of [manifest] at a wrapper written into [directory],
/// which entries then resolve against.
///
/// With [debugViews], adds a twin of each fragment entry that draws the
/// surface debug views, named with [debugViewsEntrySuffix] and defining
/// `FLUTTER_SCENE_DEBUG_VIEWS`. A material draws with the twin only while a
/// view is active, so the views cost nothing to compile until then.
///
/// Every wrapper defines each feature in [lightingOff] out, and with
/// [lightingMarkers] each one gets a marker entry
/// ([LightingFeature.markerEntryName]) the runtime reads back. Each feature in
/// [materialOff] gets a marker entry ([MaterialFeature.markerEntryName]) too.
///
/// Every wrapper includes its original by name, found through [shaders] on the
/// include path, since the compiler takes no defines per bundle. A wrapper
/// keeps a different name from its original, or the include would find the
/// wrapper itself.
///
/// An entry may list defines of its own under [manifestDefinesKey], which
/// its wrappers define ahead of the include. Several entries then share one
/// original, so their wrappers are named after the entry.
Map<String, Object?> wrapEngineManifest(
  Map<String, Object?> manifest,
  Uri directory,
  Uri shaders, {
  bool debugViews = false,
  Set<LightingFeature> lightingOff = const {},
  bool lightingMarkers = true,
  Set<MaterialFeature> materialOff = const {},
  bool genericVariantsMarker = false,
}) {
  final prefix = [
    for (final f in LightingFeature.values)
      if (lightingOff.contains(f)) '#define ${f.define}\n',
  ].join();
  final wrapped = <String, Object?>{};
  for (final MapEntry(:key, :value) in manifest.entries) {
    final entry = {...(value as Map).cast<String, Object?>()};
    final original = (entry['file'] as String).split('/').last;
    final dot = original.lastIndexOf('.');
    final own = entry.remove(manifestDefinesKey);
    final ownDefines = [
      if (own is List)
        for (final define in own) '#define $define\n',
    ].join();
    final stem = own == null ? original.substring(0, dot) : key;
    String wrap(String suffix, String defines) {
      final name = '$stem$suffix${original.substring(dot)}';
      File.fromUri(
        directory.resolve(name),
      ).writeAsStringSync('$prefix$ownDefines$defines#include <$original>\n');
      return name;
    }

    wrapped[key] = {...entry, 'file': wrap('_entry', '')};
    if (debugViews &&
        entry['type'] == 'fragment' &&
        _includesDebugViews(File.fromUri(shaders.resolve(original)), shaders)) {
      wrapped['$key$debugViewsEntrySuffix'] = {
        ...entry,
        'file': wrap('_debug_views', '#define FLUTTER_SCENE_DEBUG_VIEWS\n'),
      };
    }
  }
  void marker(String entry, String key) {
    final name = '$entry.frag';
    File.fromUri(directory.resolve(name)).writeAsStringSync(
      '// Records that the build left out $key. Never drawn.\n'
      'precision mediump float;\n'
      'out vec4 frag_color;\n'
      'void main() {\n  frag_color = vec4(0.0);\n}\n',
    );
    wrapped[entry] = {'type': 'fragment', 'file': name};
  }

  if (lightingMarkers) {
    for (final feature in lightingOff) {
      marker(feature.markerEntryName, feature.key);
    }
  }
  for (final feature in materialOff) {
    marker(feature.markerEntryName, feature.key);
  }
  if (genericVariantsMarker) {
    marker(genericShaderVariantsMarkerEntry, 'shader variants for the app');
  }
  return wrapped;
}

final RegExp _include = RegExp(
  r'^\s*#\s*include\s*[<"]([^>"]+)[>"]',
  multiLine: true,
);

// Whether [file] includes the surface debug hook, directly or through its
// includes, each resolved beside its includer and then in [shaders].
bool _includesDebugViews(File file, Uri shaders, [Set<String>? seen]) {
  seen ??= {};
  if (!seen.add(file.absolute.path) || !file.existsSync()) return false;
  for (final match in _include.allMatches(file.readAsStringSync())) {
    final name = match.group(1)!;
    if (name.split('/').last == 'material_debug.glsl') return true;
    final beside = File.fromUri(file.uri.resolve(name));
    final included = beside.existsSync()
        ? beside
        : File.fromUri(shaders.resolve(name));
    if (_includesDebugViews(included, shaders, seen)) return true;
  }
  return false;
}
