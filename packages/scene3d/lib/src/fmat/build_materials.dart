import 'dart:convert';
import 'dart:io';

import 'package:data_assets/data_assets.dart';
import 'package:hooks/hooks.dart';
import 'package:meta/meta.dart' show visibleForTesting;

import 'package:scene3d/src/importer/build_cache.dart';
import 'package:scene3d/src/importer/build_hooks.dart'
    show discoveryDependencyDirectories;

import '../generated_assets/engine_identity.dart'
    show debugViewsVariantSuffix, engineIdentity;
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import '../generated_assets/generated_tree.dart';
import '../generated_assets/lighting_features.dart';
import '../generated_assets/material_features.dart';
import '../shader_chunks.dart';
import '../generated_assets/wgsl_sidecar.dart' show wgslSidecarPathFor;
import 'fmat.dart';
import 'fmat_emitter.dart'
    show
        CanvasMaterialKind,
        CanvasMaterialOutput,
        canvasMaterialBoundResources,
        canvasMaterialEntryName,
        canvasMaterialOutputs,
        depthSurfaceEntryName,
        emitCanvasGlsl,
        materialDepthSurfaceKinds;
import 'package:scene_core/src/gpu/web/shader_bundle.dart' as fb;
import 'depth_surface_fallback.dart';
import 'framework_shaders.dart';
import 'shader_bundle_lint.dart';
import '../material/shader_features.dart' show ShaderFeature3D;
import '../shader_variants/engine_sources.dart'
    show
        physicalMaterialBundleId,
        stylizedMaterialBundleId,
        terrainMaterialBundleId;
import '../shader_variants/fmat_variants.dart';
import 'target_shader_bundle.dart';

/// Controls where [buildMaterials] puts generated `.fmat` shader assets.
enum MaterialAssetMode {
  /// Write the compiled bundle, its parameter sidecar, and its index into the
  /// app's `flutter_scene_generated/` directory, which `loadFmatMaterial`
  /// resolves by source path. The default, and identical on every Flutter
  /// channel.
  generatedTree,

  /// Require Dart data assets and fail the build when the current toolchain did
  /// not enable them for hooks.
  dataAssetsRequired,

  /// Removed. Kept so an upgraded hook fails with instructions instead
  /// of an undefined name.
  @Deprecated(
    'Removed in 0.21.0. Generated assets go into flutter_scene_generated/ and load by source path on every channel. Use generatedTree, then run `dart run flutter_scene:init`.',
  )
  legacyOnly,

  /// Removed. Kept so an upgraded hook fails with instructions instead
  /// of an undefined name.
  @Deprecated(
    'Removed in 0.21.0. Generated assets go into flutter_scene_generated/ and load by source path on every channel. Use generatedTree, then run `dart run flutter_scene:init`.',
  )
  dataAssetsIfAvailable,
}

const String _dataAssetsUnavailableMessage =
    'flutter_scene: MaterialAssetMode.dataAssetsRequired needs Flutter support '
    'for Dart data assets, which this toolchain does not have enabled. Use '
    'MaterialAssetMode.generatedTree (the default), which compiles the same '
    'materials into $generatedAssetsEntry on every channel.';

/// Returns the DataAsset name for a generated `.fmat` output.
String fmatDataAssetName(String bundleName, String fileName) =>
    'flutter_scene/fmat/$bundleName/$fileName';

/// Returns the Flutter asset-bundle key for a DataAsset.
String fmatFlutterAssetKey({required String package, required String name}) =>
    'packages/$package/$name';

/// Returns the asset key for a generated `.fmat` DataAsset.
String fmatFlutterAssetKeyFor({
  required String package,
  required String bundleName,
  required String fileName,
}) => fmatFlutterAssetKey(
  package: package,
  name: fmatDataAssetName(bundleName, fileName),
);

/// Discovers `.fmat` material sources under [discoveryRoot] (default `assets/`,
/// matching [discoverGlbModels] for models), returned as paths relative to the
/// package root. Used when [buildMaterials] is called without an explicit list.
List<String> discoverFmatMaterials(
  Uri packageRoot, {
  String discoveryRoot = 'assets/',
}) {
  final dir = discoveryRoot.endsWith('/') ? discoveryRoot : '$discoveryRoot/';
  final searchDirectory = Directory.fromUri(packageRoot.resolve(dir));
  if (!searchDirectory.existsSync()) {
    return const [];
  }
  final rootPath = packageRoot.toFilePath(windows: false);
  final materials =
      searchDirectory
          .listSync(recursive: true, followLinks: false)
          .whereType<File>()
          .where((file) => file.path.endsWith('.fmat'))
          .map((file) {
            final path = file.uri.toFilePath(windows: false);
            return path.substring(rootPath.length);
          })
          .toList()
        ..sort();
  return materials;
}

/// The framework GLSL files (in flutter_scene's `shaders/` directory) that a
/// generated material shader can `#include`. Declared as build dependencies so
/// editing one retriggers a consumer's material build. Transitive `#include`s
/// inside these are not tracked until `impellerc --depfile` is consumed in
/// `--shader-bundle` mode (bdero/flutter_gpu_shaders#15).
const _frameworkShaderFiles = <String>[
  'alpha_hash.glsl',
  'canvas_color_glyph.glsl',
  'canvas_glyph.glsl',
  'canvas_glyph_vertex.glsl',
  'canvas_item.glsl',
  'canvas_item_vertex.glsl',
  'canvas_linear.glsl',
  'canvas_material.glsl',
  'canvas_motion_vertex.glsl',
  'canvas_output.glsl',
  'canvas_quad.glsl',
  'canvas_quad_vertex.glsl',
  'canvas_shape.glsl',
  'canvas_shape_vertex.glsl',
  'canvas_text_atlas.glsl',
  'color_glyph_paint.glsl',
  'contact_shadow.glsl',
  'depth_bias.glsl',
  'depth_mask.glsl',
  'diffuse_sh.glsl',
  'directional_shadow.glsl',
  'filtered_scene_color.glsl',
  'flutter_scene_joint_palette.glsl',
  'flutter_scene_morph.glsl',
  'flutter_scene_skinned_body.glsl',
  'flutter_scene_unskinned_body.glsl',
  'flutter_scene_unskinned_depth_body.glsl',
  'flutter_scene_velocity_fmat_body.glsl',
  'fog.glsl',
  'glyph_coverage.glsl',
  'impostor_depth.glsl',
  'interleaved_gradient_noise.glsl',
  'irradiance_field.glsl',
  'irradiance_receiver.glsl',
  'light_profile.glsl',
  'lightmap.glsl',
  'lod_fade.glsl',
  'material_coverage.glsl',
  'material_debug.glsl',
  'material_engine_lighting.glsl',
  'material_inputs.glsl',
  'material_lighting.glsl',
  'material_scene_inputs.glsl',
  'material_shadow_sampling.glsl',
  'material_slots.glsl',
  'material_varyings.glsl',
  'material_vertex.glsl',
  'motion_vectors.glsl',
  'noise.glsl',
  'normal_transform.glsl',
  'normals.glsl',
  'octahedral.glsl',
  'parallax.glsl',
  'pbr.glsl',
  'pick_id.glsl',
  'points_sprite.glsl',
  'scene_inputs.glsl',
  'smaa.glsl',
  'ssao_depth_pack.glsl',
  'ssao_geometry.glsl',
  'surface_gradient.glsl',
  'terrain_surface.glsl',
  'text.glsl',
  'text_gamma.glsl',
  'texture.glsl',
  'tone_mapping.glsl',
  'triplanar.glsl',
  'velocity_morph.glsl',
  'view_projection.glsl',
  'view_vector.glsl',
  'volume3d.glsl',
  'wireframe.glsl',
];

/// Exposed for testing so every framework `#include` is tracked for rebuilds.
const List<String> frameworkShaderFilesForTesting = _frameworkShaderFiles;

/// Compiles `.fmat` custom-material files into a Flutter GPU shader bundle plus
/// a parameter-metadata sidecar, for use with `ShaderMaterial` /
/// `FmatMaterial` at runtime.
///
/// Call this from a consuming app's `hook/build.dart`, alongside
/// `buildScenes` and `buildShaderBundleJson`:
///
/// ```dart
/// import 'package:hooks/hooks.dart';
/// import 'package:flutter_scene/build_hooks.dart';
///
/// void main(List<String> args) {
///   build(args, (config, output) async {
///     await buildMaterials(
///       buildInput: config,
///       buildOutput: output,
///       materials: ['assets/toon.fmat'],
///     );
///   });
/// }
/// ```
///
/// Each path in [materials] is resolved relative to the package root. If
/// [materials] is omitted, `.fmat` files under [discoveryRoot] (default
/// `assets/`, the same root `buildScenes` discovers `.glb` sources under) are
/// discovered automatically; set [discoveryRoot] to search a different
/// directory.
/// The bundle carries one fragment entry per material, named by the material's
/// `name`, alongside a combined parameter sidecar and an index. They are written
/// into the app's `flutter_scene_generated/` directory, and `loadFmatMaterial`
/// resolves them by source path.
///
/// The generated shaders `#include` flutter_scene's framework GLSL; this hook
/// puts flutter_scene's `shaders/` directory on `impellerc`'s include path (via
/// `buildShaderBundleJson`'s `includeDirectories`), so no framework files are
/// copied into the consumer's project.
///
/// [debugViews] compiles the surface debug views into the materials. It
/// defaults to the app's `flutter_scene_debug_views` hook user-define (a hook
/// cannot read flutter_scene's own `debug_views`), so set both. Without it the
/// materials draw through the fallback debug shader while a view is active.
///
/// The app's `flutter_scene_lighting_features` hook user-define compiles lit
/// features out of the materials, like flutter_scene's own
/// `lighting_features` does for the engine's shaders, so set both.
///
/// [includeDirectories] go on the include path after flutter_scene's
/// `shaders/`, so materials can share the app's own GLSL through
/// `#include <file.glsl>`. Editing a `.glsl` file in them recompiles the
/// materials. Give the files names the engine does not use.
Future<void> buildMaterials({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  List<String>? materials,
  String bundleName = 'materials',
  String discoveryRoot = 'assets/',
  MaterialAssetMode assetMode = MaterialAssetMode.generatedTree,
  bool? debugViews,
  List<Uri> includeDirectories = const [],
}) => _buildMaterials(
  buildInput: buildInput,
  buildOutput: buildOutput,
  materials: materials,
  bundleName: bundleName,
  discoveryRoot: discoveryRoot,
  assetMode: assetMode,
  includeDirectories: includeDirectories,
  debugViews: debugViews ?? HookOptions.of(buildInput).debugViews,
  compiledOutLightingFeatures: HookOptions.of(
    buildInput,
  ).compiledOutLightingFeatures,
);

/// Builds flutter_scene's bundled physical material shaders.
///
/// [sourceRoot] is flutter_scene's own package root, which the `.fmat` sources
/// resolve against; it defaults to the building package's root (flutter_scene's
/// own hook). The app's hook passes flutter_scene's root so the outputs land in
/// the app's generated tree while the inputs come from the package.
Future<void> buildBundledPhysicalMaterials({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  Uri? sourceRoot,
  String? owner,
  MaterialAssetMode assetMode = MaterialAssetMode.generatedTree,
  bool pruneGeneratedTree = true,
  String? fileVariant,
  bool debugViews = false,
  Set<LightingFeature> compiledOutLightingFeatures = const {},
  Set<MaterialFeature> compiledOutMaterialFeatures = const {},
}) => _buildMaterials(
  buildInput: buildInput,
  buildOutput: buildOutput,
  materials: const [
    'assets/materials/physical_opaque.fmat',
    'assets/materials/physical_transmission.fmat',
    'assets/materials/shadow_catcher.fmat',
  ],
  bundleName: 'physical',
  discoveryRoot: 'assets/',
  assetMode: assetMode,
  generateShadowVariants: true,
  // Baked lightmaps go on static opaque surfaces. Transmissive materials are
  // refractive glass, which nothing bakes, and the axis doubles their entries.
  // TODO(lightmap-transmission): generate the axis for PhysicalTransmission
  // too if a transmissive lightmapped surface ever comes up.
  lightmapVariantMaterials: const {'PhysicalOpaque'},
  // Parallax occlusion goes on opaque surfaces (bricks, tiles, cobbles).
  // TODO(parallax-transmission): generate the axis for PhysicalTransmission
  // if parallax on refractive surfaces ever comes up.
  parallaxVariantMaterials:
      compiledOutMaterialFeatures.contains(MaterialFeature.parallaxOcclusion)
      ? const {}
      : const {'PhysicalOpaque'},
  // Triplanar mapping goes on opaque surfaces too.
  // TODO(triplanar-transmission): generate the axis for PhysicalTransmission
  // if a refractive surface with no UVs comes up.
  triplanarVariantMaterials:
      compiledOutMaterialFeatures.contains(MaterialFeature.triplanar)
      ? const {}
      : const {'PhysicalOpaque'},
  // Text twins are drawn only with the canvas bundle's glyph shaders.
  textVariants: !compiledOutMaterialFeatures.contains(MaterialFeature.canvas),
  sourceRoot: sourceRoot,
  owner: owner,
  pruneGeneratedTree: pruneGeneratedTree,
  fileVariant: fileVariant,
  debugViews: debugViews,
  compiledOutLightingFeatures: compiledOutLightingFeatures,
  chunkOf: (entry) => engineShaderChunkOf(physicalMaterialBundleId, entry),
);

/// Builds the shaders of `TerrainComponent`, in a bundle of their own so only
/// an app that shows terrain loads them. Takes what
/// [buildBundledPhysicalMaterials] does.
Future<void> buildBundledTerrainMaterials({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  Uri? sourceRoot,
  String? owner,
  bool pruneGeneratedTree = true,
  String? fileVariant,
  bool debugViews = false,
  Set<LightingFeature> compiledOutLightingFeatures = const {},
}) => _buildMaterials(
  buildInput: buildInput,
  buildOutput: buildOutput,
  materials: const [
    'assets/materials/terrain.fmat',
    'assets/materials/terrain_cutout.fmat',
  ],
  bundleName: terrainMaterialBundleId,
  discoveryRoot: 'assets/',
  assetMode: MaterialAssetMode.generatedTree,
  textVariants: false,
  sourceRoot: sourceRoot,
  owner: owner,
  pruneGeneratedTree: pruneGeneratedTree,
  fileVariant: fileVariant,
  debugViews: debugViews,
  compiledOutLightingFeatures: compiledOutLightingFeatures,
);

/// Builds the stylized materials (`ToonMaterial`, `MatcapMaterial` and the
/// debug materials), in a bundle of their own so only an app that draws with
/// one loads them. Takes what [buildBundledPhysicalMaterials] does.
Future<void> buildBundledStylizedMaterials({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  Uri? sourceRoot,
  String? owner,
  bool pruneGeneratedTree = true,
  String? fileVariant,
  bool debugViews = false,
  Set<LightingFeature> compiledOutLightingFeatures = const {},
}) => _buildMaterials(
  buildInput: buildInput,
  buildOutput: buildOutput,
  materials: const [
    'assets/materials/toon.fmat',
    'assets/materials/toon_outline.fmat',
    'assets/materials/matcap.fmat',
    'assets/materials/debug_normal.fmat',
    'assets/materials/debug_depth.fmat',
  ],
  bundleName: stylizedMaterialBundleId,
  discoveryRoot: 'assets/',
  assetMode: MaterialAssetMode.generatedTree,
  textVariants: false,
  sourceRoot: sourceRoot,
  owner: owner,
  pruneGeneratedTree: pruneGeneratedTree,
  fileVariant: fileVariant,
  debugViews: debugViews,
  compiledOutLightingFeatures: compiledOutLightingFeatures,
);

Future<void> _buildMaterials({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  List<String>? materials,
  required String bundleName,
  required String discoveryRoot,
  required MaterialAssetMode assetMode,
  bool generateShadowVariants = false,
  Set<String> lightmapVariantMaterials = const {},
  Set<String> parallaxVariantMaterials = const {},
  Set<String> triplanarVariantMaterials = const {},
  bool textVariants = true,
  Uri? sourceRoot,
  String? owner,
  bool pruneGeneratedTree = true,
  String? fileVariant,
  bool debugViews = false,
  Set<LightingFeature> compiledOutLightingFeatures = const {},
  List<Uri> includeDirectories = const [],
  // Splits the bundle in the generated tree of a target that fetches its
  // shaders, as buildTargetShaderBundle's does.
  String? Function(String entry)? chunkOf,
}) async {
  // ignore: deprecated_member_use_from_same_package
  if (assetMode == MaterialAssetMode.legacyOnly) {
    throwRemovedAssetMode(
      'MaterialAssetMode.legacyOnly',
      'MaterialAssetMode.generatedTree',
    );
  }
  // ignore: deprecated_member_use_from_same_package
  if (assetMode == MaterialAssetMode.dataAssetsIfAvailable) {
    throwRemovedAssetMode(
      'MaterialAssetMode.dataAssetsIfAvailable',
      'MaterialAssetMode.generatedTree',
    );
  }
  final emitDataAssets = assetMode == MaterialAssetMode.dataAssetsRequired;
  if (emitDataAssets && !buildInput.config.buildDataAssets) {
    throw UnsupportedError(_dataAssetsUnavailableMessage);
  }

  final options = HookOptions.of(buildInput);
  final packageRoot = buildInput.packageRoot;
  // Sources come from the owning package, outputs go to the building package.
  final materialRoot = sourceRoot ?? packageRoot;
  final assetOwner = owner ?? buildInput.packageName;
  final materialPaths =
      materials ??
      discoverFmatMaterials(materialRoot, discoveryRoot: discoveryRoot);
  if (materials == null) {
    // Each directory hashes the names of its direct children, so an added
    // or removed material anywhere below the root reruns the hook.
    buildOutput.dependencies.addAll(
      discoveryDependencyDirectories(materialRoot, discoveryRoot),
    );
  }
  if (materialPaths.isEmpty) {
    return;
  }
  final appIncludes = [
    for (final directory in includeDirectories) _includeDirectory(directory),
  ];
  if (emitDataAssets && pruneGeneratedTree) {
    // A tree left by an earlier build would ship the same bundle twice.
    GeneratedAssetTree.openExisting(packageRoot, buildInput.packageName)
      ?..dropOwned(GeneratedAssetFamily.material, owner: assetOwner)
      ..save();
  }
  // The outputs go into the app's persistent flutter_scene_generated/ tree,
  // whose manifest records them for the runtime registry (and stores the build
  // stamp).
  final tree = emitDataAssets
      ? null
      : (GeneratedAssetTree.open(
          packageRoot,
          buildInput.packageName,
          options: options,
        )..requireAssetEntry());
  // The compiled bundle only runs on the backends it was trimmed to, so every
  // output keyed to it is separated by target. Several builds share one tree.
  final target = shaderBundleTargetKey(buildInput);

  final frameworkShaders = await engineShaderIncludeDirectory(buildInput);

  // The generated GLSL is an intermediate, regenerated each run.
  final generatedDir = Directory.fromUri(
    hookIntermediateDirectory(buildInput, 'fmat/$bundleName'),
  );
  final intermediates = hookIntermediateDirectory(buildInput, 'shaderbundles');

  // The compiled bundle is an intermediate too. The generated tree gets a copy
  // of it, and the sidecar and index are written straight into whichever tree
  // ships them.
  final bundleFile = File.fromUri(
    shaderBundleIntermediate(buildInput, bundleName),
  );
  // Builds with and without the debug views sharing one tree write different
  // files instead of racing on one.
  final variant =
      '${fileVariant ?? await engineIdentity()}'
      '${debugViews ? debugViewsVariantSuffix : ''}'
      '${lightingFeaturesVariantSuffix(compiledOutLightingFeatures)}';
  final shippedBundleFile = tree == null
      ? bundleFile
      : File.fromUri(
          tree.fileUri(
            GeneratedAssetFamily.material,
            nameId: bundleName,
            extension: '.shaderbundle',
            variant: variant,
            target: target,
          ),
        );
  final sidecarFile = File.fromUri(
    tree?.fileUri(
          GeneratedAssetFamily.material,
          nameId: bundleName,
          extension: '.fmat.json',
          variant: variant,
          target: target,
        ) ??
        intermediates.resolve('$bundleName.fmat.json'),
  );
  final indexFile = File.fromUri(
    tree?.fileUri(
          GeneratedAssetFamily.material,
          nameId: bundleName,
          extension: '.index.json',
          variant: variant,
          target: target,
        ) ??
        intermediates.resolve('$bundleName.index.json'),
  );
  // The WebGPU backend's WGSL, only under flutter_scene_webgpu. Data-asset
  // builds do not carry it yet.
  // TODO(webgpu-data-assets): register the WGSL as a data asset too.
  final wgslFile = wgslSidecarsForBuild(buildInput) && tree != null
      ? File(wgslSidecarPathFor(shippedBundleFile.path))
      : null;
  final chunked =
      chunkOf != null && tree != null && shaderChunksForBuild(buildInput);
  // The chunks an earlier build split the bundle into, which are outputs too.
  final chunkFiles = [
    if (chunked)
      for (final part in ['#shaderbundle', if (wgslFile != null) '#wgsl'])
        for (final id in tree.idsStartingWith(
          GeneratedAssetFamily.material,
          shaderChunkId('$bundleName$part', ''),
          target: target,
        ))
          if (tree.recordedUri(
                GeneratedAssetFamily.material,
                id,
                target: target,
              )
              case final uri?)
            File.fromUri(uri),
  ];

  final sidecars = <String, Object?>{};
  final materialSources = <String, String>{};

  // Skip the whole compile when every source (.fmat files and the framework
  // GLSL they include) is unchanged since the outputs were produced, so a
  // hook rerun for an unrelated edit costs nothing here. A recorded compile
  // error always forces a rebuild (the marker must clear once the source is
  // fixed). Set FLUTTER_SCENE_DISABLE_BUILD_CACHE to always compile.
  final stampBuffer = StringBuffer(
    await shaderBundleStamp(
      buildInput,
      'fmat package=$assetOwner bundle=$bundleName '
      'shadows=$generateShadowVariants debug_views=$debugViews '
      'lighting_off='
      '${describeCompiledOutLightingFeatures(compiledOutLightingFeatures)} '
      'lightmaps=${(lightmapVariantMaterials.toList()..sort()).join(',')} '
      'parallax=${(parallaxVariantMaterials.toList()..sort()).join(',')} '
      'triplanar=${(triplanarVariantMaterials.toList()..sort()).join(',')} '
      'text=$textVariants index=defines${chunked ? ' chunks=2' : ''}',
    ),
  );
  for (final materialPath in materialPaths) {
    final hash = sourceFingerprint(
      File(materialRoot.resolve(materialPath).toFilePath()),
      strict: options.strictHashing,
    );
    stampBuffer.write(' $materialPath=$hash');
  }
  for (final name in _frameworkShaderFiles) {
    final hash = sourceFingerprint(
      File(frameworkShaders.resolve(name).toFilePath()),
      strict: options.strictHashing,
    );
    stampBuffer.write(' $name=$hash');
  }
  // Relative, since the index ships in the app.
  final includePaths = [
    for (final directory in appIncludes)
      relativeDirectory(directory, packageRoot),
  ];
  for (final (i, directory) in appIncludes.indexed) {
    stampBuffer.write(' include=${includePaths[i]}');
    for (final file in includeDirectorySources(directory)) {
      buildOutput.dependencies.add(file.uri);
      final hash = sourceFingerprint(file, strict: options.strictHashing);
      stampBuffer.write(
        ' ${file.uri.path.substring(directory.path.length)}=$hash',
      );
    }
  }
  // An engine change to how materials compile rebuilds them even when no
  // material or shader file changed.
  stampBuffer.write(' compiler=${materialCompilerFingerprint()}');
  final stamp = stampBuffer.toString();
  final stampFile = File.fromUri(intermediates.resolve('$bundleName.inputs'));
  final outputs = [
    shippedBundleFile,
    sidecarFile,
    indexFile,
    ?wgslFile,
    ...chunkFiles,
  ];
  var fresh = tree != null
      ? tree.isFresh(
          GeneratedAssetFamily.material,
          bundleName,
          stamp,
          outputs.map((file) => file.uri).toList(),
          target: target,
        )
      : isBuildCacheFresh(stampFile, stamp, outputs);
  if (fresh) {
    try {
      fresh = !sidecarFile.readAsStringSync().contains('#compile_error');
    } catch (_) {
      fresh = false;
    }
  }
  if (fresh) {
    _registerOutputs(
      buildInput: buildInput,
      buildOutput: buildOutput,
      bundleName: bundleName,
      bundleFile: shippedBundleFile,
      sidecarFile: sidecarFile,
      indexFile: indexFile,
      wgslFile: wgslFile,
      tree: tree,
      stamp: stamp,
      owner: assetOwner,
      target: target,
      writeIndex: false,
      sidecars: const {},
      materialSources: const {},
      packageRoot: materialRoot,
      materialPaths: materialPaths,
      frameworkShaders: frameworkShaders,
    );
    return;
  }

  // Compile and bundle, but tolerate a broken material when the previous
  // outputs exist: a `.fmat` edit with a shader error during hot reload then
  // keeps the last good shaders on screen (with the error reported) instead
  // of failing the whole build and taking the session down. A first build
  // with no previous output still fails with the real error.
  try {
    final manifest = <String, Object?>{};
    // Each material's own depth-pass entries, mapped to the material.
    final depthSurfaceOwners = <String, String>{};
    // Each material's velocity vertex entry, mapped to the material.
    final velocityVertexOwners = <String, String>{};
    // What the runtime binds for each entry it knows the bindings of.
    final boundResources = <String, List<String>>{};
    for (final materialPath in materialPaths) {
      if (!materialPath.endsWith('.fmat')) {
        throw Exception('Material files must end with ".fmat": $materialPath');
      }
      final materialUri = materialRoot.resolve(materialPath);
      final source = File(materialUri.toFilePath()).readAsStringSync();
      final compiled = compileFmat(source, fileName: materialPath);
      final entryName = compiled.material.name;

      if (manifest.containsKey(entryName)) {
        throw Exception(
          'Two materials in bundle "$bundleName" share the name "$entryName"; '
          'material names must be unique within a bundle.',
        );
      }

      final hasShadowVariant =
          generateShadowVariants &&
          compiled.material.shadingModel != FmatShadingModel.unlit;
      final fragmentVariants = emitFragmentShaderVariants(
        compiled,
        generateShadowVariant: hasShadowVariant,
        generateLightmapVariant:
            lightmapVariantMaterials.contains(entryName) &&
            compiled.material.shadingModel != FmatShadingModel.unlit,
        generateParallaxVariant:
            parallaxVariantMaterials.contains(entryName) &&
            compiled.material.shadingModel != FmatShadingModel.unlit,
        generateTriplanarVariant:
            triplanarVariantMaterials.contains(entryName) &&
            compiled.material.shadingModel != FmatShadingModel.unlit,
        generateTextVariant: textVariants,
        debugViews: debugViews,
        compiledOutLightingFeatures: compiledOutLightingFeatures,
      );
      for (final kind in materialDepthSurfaceKinds(compiled.material)) {
        depthSurfaceOwners[depthSurfaceEntryName(compiled.material, kind)] =
            entryName;
      }
      boundResources.addAll(
        materialBoundResources(compiled.material, fragmentVariants.keys),
      );
      for (final variant in fragmentVariants.entries) {
        final variantEntryName = variant.key;
        final fragFileName = '$variantEntryName.frag';
        File(
          generatedDir.uri.resolve(fragFileName).toFilePath(),
        ).writeAsStringSync(variant.value);
        manifest[variantEntryName] = <String, Object?>{
          'type': 'fragment',
          'file': fragFileName,
        };
      }

      // A material with a `vertex { }` block also contributes one vertex shader
      // per mesh-type/pass variant, compiled into the same bundle and selected
      // at render time by the runtime.
      compiled.vertexGlsl.forEach((vertexEntry, vertexGlsl) {
        if (manifest.containsKey(vertexEntry)) {
          throw Exception(
            'Generated vertex entry "$vertexEntry" for material "$entryName" '
            'in bundle "$bundleName" collides with another entry; rename the '
            'material.',
          );
        }
        final vertFileName = '$vertexEntry.vert';
        File(
          generatedDir.uri.resolve(vertFileName).toFilePath(),
        ).writeAsStringSync(vertexGlsl);
        manifest[vertexEntry] = <String, Object?>{
          'type': 'vertex',
          'file': vertFileName,
        };
        if (vertexEntry == velocityVertexEntryName(compiled.sidecar)) {
          velocityVertexOwners[vertexEntry] = entryName;
        }
      });

      sidecars[entryName] = textVariants
          ? compiled.sidecar
          : ({...compiled.sidecar}..remove('text'));
      materialSources[entryName] = materialPath;
    }

    // Compile, with flutter_scene's shaders/ on the include path so the
    // generated shaders' framework `#include`s resolve directly (no copies).
    // A failed compile leaves the last good bundle in place. A material whose
    // own depth passes or velocity vertex variant are all that fails is
    // rebuilt without them, so neither can ever fail an app's build.
    while (true) {
      try {
        await buildTargetShaderBundle(
          buildInput: buildInput,
          buildOutput: buildOutput,
          bundleName: bundleName,
          manifest: manifest,
          entryRoot: generatedDir.uri,
          includeDirectories: [frameworkShaders, ...appIncludes],
          // Match the engine bundle's GLES dialect (GLSL ES 3.00); the
          // framework radiance sampling these materials can `#include` uses
          // textureLod, which is not available in 1.00 without an extension.
          glesLanguageVersion: 300,
          // The material bundle ships under materials/ next to its sidecar
          // and index, not as a standalone shader bundle.
          copyToGeneratedTree: false,
        );
        _lintMaterialBundle(bundleFile, manifest, generatedDir, {
          ...depthSurfaceOwners,
          ...velocityVertexOwners,
        }, boundResources);
        break;
      } catch (error) {
        final blamed = entriesFailingOnlyIn(error, {
          ...depthSurfaceOwners.keys,
          ...velocityVertexOwners.keys,
        }, manifest.keys.toSet());
        if (blamed == null) rethrow;
        for (final entry in blamed) {
          final material = velocityVertexOwners.remove(entry);
          if (material == null) continue;
          manifest.remove(entry);
          sidecars[material] = withoutVelocityVertex(
            (sidecars[material]! as Map).cast<String, Object?>(),
          );
          stderr.writeln(
            'flutter_scene: material "$material" ships without its velocity '
            'vertex variant, so its motion vectors follow its node and not '
            'its vertex stage. The variant failed to build:\n$error',
          );
        }
        final failing = {
          for (final entry in blamed)
            if (depthSurfaceOwners[entry] case final material?) material,
        };
        for (final material in failing) {
          depthSurfaceOwners.removeWhere((entry, owner) {
            if (owner != material) return false;
            manifest.remove(entry);
            return true;
          });
          final updated = withoutDepthSurfaces(
            (sidecars[material]! as Map).cast<String, Object?>(),
          );
          sidecars[material] = updated;
          final fallbackBehavior = updated['depth_override_fallback'] == true
              ? 'so it skips depth prepass and shadow casting'
              : 'so it casts shadows and writes depth as solid geometry';
          stderr.writeln(
            'flutter_scene: material "$material" ships without its own depth '
            'passes, $fallbackBehavior. Its depth fragments failed to '
            'build:\n$error',
          );
        }
      }
    }

    // Publish the freshly compiled bundle into the tree that ships it.
    final compiledWgsl = File(wgslSidecarPathFor(bundleFile.path));
    final wholeWgsl = wgslFile != null && compiledWgsl.existsSync()
        ? compiledWgsl.readAsStringSync()
        : null;
    if (chunked) {
      final split = splitShaderBundle(
        bundleFile.readAsBytesSync(),
        wholeWgsl,
        chunkOf,
      );
      writeGeneratedBytes(shippedBundleFile.uri, split.core);
      if (split.coreWgsl case final wgsl?) {
        writeGeneratedString(wgslFile!.uri, wgsl);
      }
      final written = <String>{};
      for (final MapEntry(key: chunk, value: part) in split.chunks.entries) {
        final uri = tree.fileUri(
          GeneratedAssetFamily.material,
          nameId: shaderChunkId(bundleName, chunk),
          extension: '.shaderbundle',
          variant: variant,
          target: target,
        );
        writeGeneratedBytes(uri, part.bundle);
        final id = shaderChunkId('$bundleName#shaderbundle', chunk);
        written.add(id);
        tree.recordFile(
          family: GeneratedAssetFamily.material,
          id: id,
          uri: uri,
          stamp: stamp,
          owner: assetOwner,
          target: target,
        );
        if (part.wgsl case final wgsl?) {
          final wgslUri = Uri.file(wgslSidecarPathFor(uri.toFilePath()));
          writeGeneratedString(wgslUri, wgsl);
          final wgslId = shaderChunkId('$bundleName#wgsl', chunk);
          written.add(wgslId);
          tree.recordFile(
            family: GeneratedAssetFamily.material,
            id: wgslId,
            uri: wgslUri,
            stamp: stamp,
            owner: assetOwner,
            target: target,
          );
        }
      }
      // A chunk an earlier build wrote and this one did not would still load.
      for (final part in ['#shaderbundle', '#wgsl']) {
        final earlier = tree.idsStartingWith(
          GeneratedAssetFamily.material,
          shaderChunkId('$bundleName$part', ''),
          target: target,
        );
        for (final id in earlier) {
          if (written.contains(id)) continue;
          tree.drop(GeneratedAssetFamily.material, id, target: target);
        }
      }
    } else {
      if (tree != null) {
        writeGeneratedBytes(
          shippedBundleFile.uri,
          shippedCompiledShaders(bundleFile.path) ??
              bundleFile.readAsBytesSync(),
        );
      }
      if (wholeWgsl != null) writeGeneratedString(wgslFile!.uri, wholeWgsl);
    }
    // Write the combined parameter sidecar next to the produced bundle.
    writeGeneratedString(
      sidecarFile.uri,
      const JsonEncoder.withIndent('  ').convert(sidecars),
    );
    if (tree == null) stampFile.writeAsStringSync(stamp);
    stdout.writeln(
      'flutter_scene: compiled ${materialPaths.length} .fmat '
      '${materialPaths.length == 1 ? 'material' : 'materials'} into '
      '"$bundleName"',
    );
  } catch (error) {
    final haveLastGood =
        shippedBundleFile.existsSync() &&
        sidecarFile.existsSync() &&
        indexFile.existsSync();
    if (!haveLastGood) {
      rethrow;
    }
    stderr.writeln(
      'flutter_scene: building .fmat materials failed; keeping the previous '
      'shaders.\n$error',
    );
    // Surface the error in the running app too: the sidecar's content hash
    // changes, so the hot-reload coordinator re-reads it and prints the
    // marker. The per-material entries are unchanged, so the live materials
    // keep their last good state. The success path below rewrites the sidecar
    // without the marker once the material compiles again.
    try {
      final lastGood = (jsonDecode(sidecarFile.readAsStringSync()) as Map)
          .cast<String, Object?>();
      // Skip the rewrite when the same error is already recorded, so repeated
      // failed reloads do not churn the file's timestamp.
      if (lastGood['#compile_error'] != '$error') {
        lastGood['#compile_error'] = '$error';
        writeGeneratedString(
          sidecarFile.uri,
          const JsonEncoder.withIndent('  ').convert(lastGood),
        );
      }
    } catch (_) {
      // The previous sidecar was unreadable; the stderr report stands alone.
    }
    _registerOutputs(
      buildInput: buildInput,
      buildOutput: buildOutput,
      bundleName: bundleName,
      bundleFile: shippedBundleFile,
      sidecarFile: sidecarFile,
      indexFile: indexFile,
      wgslFile: wgslFile,
      tree: tree,
      stamp: stamp,
      owner: assetOwner,
      target: target,
      writeIndex: false,
      sidecars: const {},
      materialSources: const {},
      packageRoot: materialRoot,
      materialPaths: materialPaths,
      frameworkShaders: frameworkShaders,
    );
    return;
  }

  _registerOutputs(
    buildInput: buildInput,
    buildOutput: buildOutput,
    bundleName: bundleName,
    bundleFile: shippedBundleFile,
    sidecarFile: sidecarFile,
    indexFile: indexFile,
    wgslFile: wgslFile,
    tree: tree,
    stamp: stamp,
    owner: assetOwner,
    target: target,
    writeIndex: true,
    sidecars: sidecars,
    materialSources: materialSources,
    packageRoot: materialRoot,
    materialPaths: materialPaths,
    frameworkShaders: frameworkShaders,
    sharedDefines: fmatBundleDefines(
      debugViews: debugViews,
      compiledOutLighting: compiledOutLightingFeatures,
    ),
    includePaths: includePaths,
  );
}

/// Checks the compiled [bundleFile] for shapes that build but misbehave on
/// some backends. A problem in a material's own depth passes or velocity
/// vertex variant ([droppableOwners]) throws, so the caller drops them like a
/// failed compile; any other is reported.
void _lintMaterialBundle(
  File bundleFile,
  Map<String, Object?> manifest,
  Directory generatedDir,
  Map<String, String> droppableOwners,
  Map<String, List<String>> boundResources,
) {
  final glsl = <String, String>{
    for (final MapEntry(:key, :value) in manifest.entries)
      if (value case {'file': final String file})
        key: File.fromUri(generatedDir.uri.resolve(file)).readAsStringSync(),
  };
  final problems = lintShaderBundle(
    fb.ShaderBundle(bundleFile.readAsBytesSync()),
    glsl,
    boundResources,
  );
  if (problems.isEmpty) return;
  final droppable = {
    for (final entry in problems.entries)
      if (droppableOwners.containsKey(entry.key)) entry.key: entry.value,
  };
  if (droppable.isNotEmpty) {
    throw StateError(describeLintProblems(droppable));
  }
  stderr.writeln(
    'flutter_scene: material shaders that may misbehave on some backends:\n'
    '${describeLintProblems(problems)}',
  );
}

/// The uniform blocks and samplers the runtime binds by name for each of
/// [material]'s fragment [entries], for the bundle lint, which checks each
/// is still declared under that name once compiled.
///
/// A surface material's own depth passes are left out, since they declare
/// only what they read.
// TODO(material-bound-resources): list the engine's lighting blocks and
// samplers a surface entry is bound too.
Map<String, List<String>> materialBoundResources(
  FmatDocument material,
  Iterable<String> entries,
) {
  if (material.domain == FmatDomain.canvas) {
    return {
      for (final kind in CanvasMaterialKind.values)
        for (final output in canvasMaterialOutputs(material, kind))
          canvasMaterialEntryName(material, output, kind):
              canvasMaterialBoundResources(material, kind),
    };
  }
  final depthPasses = {
    for (final kind in DepthSurfaceKind.values)
      depthSurfaceEntryName(material, kind),
  };
  final bound = fmatBoundResources(material);
  return {
    if (bound.isNotEmpty)
      for (final entry in entries)
        if (!depthPasses.contains(entry)) entry: bound,
  };
}

/// Emits the fragment entries contributed by [compiled].
Map<String, String> emitFragmentShaderVariants(
  FmatCompilation compiled, {
  required bool generateShadowVariant,
  bool generateLightmapVariant = false,
  bool generateParallaxVariant = false,
  bool generateTriplanarVariant = false,
  bool generateTextVariant = true,
  bool debugViews = false,
  Set<LightingFeature> compiledOutLightingFeatures = const {},
}) {
  final material = compiled.material;
  // A 2D material is one entry per record kind and output its `draws:` and
  // `world_passes:` ask for, with none of a surface's axes.
  if (material.domain == FmatDomain.canvas) {
    return {
      for (final kind in CanvasMaterialKind.values)
        for (final output in canvasMaterialOutputs(material, kind))
          canvasMaterialEntryName(material, output, kind):
              kind == CanvasMaterialKind.quad &&
                  output == CanvasMaterialOutput.color
              ? compiled.glsl
              : emitCanvasGlsl(material, output, kind: kind),
    };
  }
  // The surface debug views and the compiled-out lighting features apply to
  // the shaded entries only; the depth surfaces never light anything.
  final base = fmatBundleDefines(
    debugViews: debugViews,
    compiledOutLighting: compiledOutLightingFeatures,
  );
  // Cutouts emit all depth passes; opaque lit/physical materials emit
  // linearDepthNormal so SSR/SSGI read per-pixel surface properties.
  final depthSurfaces = <String, String>{
    for (final kind in materialDepthSurfaceKinds(material))
      depthSurfaceEntryName(material, kind): emitFragmentGlsl(
        material,
        depthSurface: kind,
      ),
  };
  // Every shaded entry is the material's source under the defines its key
  // gives. A lightmap entry is for materials expected to carry a bake, and
  // custom ambient never reads one, so `environment_lighting: false` gets
  // none. A text entry takes the shadow and radiance axes but never a
  // lightmap, since glyph quads carry no lightmap coordinates.
  // TODO(parallax-lightmap): add the Lightmap axis to the Parallax entries
  // if a baked parallax surface comes up.
  final variants = fmatFragmentVariants(
    material,
    shadowTwins: generateShadowVariant,
    lightmapTwin: generateLightmapVariant && material.environmentLighting,
    parallaxTwin: generateParallaxVariant,
    triplanarTwin: generateTriplanarVariant,
    textTwin: material.text && generateTextVariant,
  );
  return <String, String>{
    ...depthSurfaces,
    for (final variant in variants)
      variant.name: () {
        final text = variant.features.has(ShaderFeature3D.text);
        final defines = {
          ...base,
          ...fmatVariantDefines(material, variant.features),
        };
        return defines.isEmpty && !text
            ? compiled.glsl
            : emitFragmentGlsl(material, defines: defines, text: text);
      }(),
  };
}

// Registers the bundle/sidecar/index outputs and declares the source
// dependencies. Shared by the success path (which also rewrites the index)
// and the kept-last-good failure path (which registers the existing files;
// the index on disk matches them).
void _registerOutputs({
  required BuildInput buildInput,
  required BuildOutputBuilder buildOutput,
  required String bundleName,
  required File bundleFile,
  required File sidecarFile,
  required File indexFile,
  required File? wgslFile,
  required GeneratedAssetTree? tree,
  required String stamp,
  required String owner,
  required String target,
  required bool writeIndex,
  required Map<String, Object?> sidecars,
  required Map<String, String> materialSources,
  required Uri packageRoot,
  required List<String> materialPaths,
  required Uri frameworkShaders,
  List<String> sharedDefines = const [],
  List<String> includePaths = const [],
}) {
  final shaderBundleAssetName = fmatDataAssetName(
    bundleName,
    '$bundleName.shaderbundle',
  );
  final sidecarAssetName = fmatDataAssetName(
    bundleName,
    '$bundleName.fmat.json',
  );
  final indexAssetName = fmatDataAssetName(
    bundleName,
    '$bundleName.index.json',
  );
  if (writeIndex) {
    // The bundle and its sidecar always sit in the same directory as the index,
    // so the registry resolves them from the index's own asset key by file name.
    // That holds for data assets (one directory per bundle) and for the
    // generated tree (one flat directory) alike.
    final index = <String, Object?>{
      'schema': 2,
      'package': owner,
      'bundleName': bundleName,
      'shaderBundleFileName': bundleFile.uri.pathSegments.last,
      if (wgslFile != null && wgslFile.existsSync())
        'wgslFileName': wgslFile.uri.pathSegments.last,
      'sidecarFileName': sidecarFile.uri.pathSegments.last,
      // What a variant built later for one of these materials is compiled
      // under too, so it matches the entries here.
      'defines': sharedDefines,
      if (includePaths.isNotEmpty) 'includeDirectories': includePaths,
      'materials': {
        for (final key in sidecars.keys)
          key: {'entryName': key, 'source': materialSources[key]},
      },
    };
    writeGeneratedString(
      indexFile.uri,
      const JsonEncoder.withIndent('  ').convert(index),
    );
  }

  if (tree != null) {
    tree
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: bundleName,
        uri: indexFile.uri,
        stamp: stamp,
        owner: owner,
        target: target,
      )
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: '$bundleName#shaderbundle',
        uri: bundleFile.uri,
        stamp: stamp,
        owner: owner,
        target: target,
      )
      ..recordFile(
        family: GeneratedAssetFamily.material,
        id: '$bundleName#sidecar',
        uri: sidecarFile.uri,
        stamp: stamp,
        owner: owner,
        target: target,
      );
    if (wgslFile == null || !wgslFile.existsSync()) {
      tree.drop(
        GeneratedAssetFamily.material,
        '$bundleName#wgsl',
        target: target,
      );
    } else {
      tree.recordFile(
        family: GeneratedAssetFamily.material,
        id: '$bundleName#wgsl',
        uri: wgslFile.uri,
        stamp: stamp,
        owner: owner,
        target: target,
      );
    }
    tree.save();
  } else {
    buildOutput.assets.data.addAll([
      DataAsset(
        package: buildInput.packageName,
        name: shaderBundleAssetName,
        file: bundleFile.uri,
      ),
      DataAsset(
        package: buildInput.packageName,
        name: sidecarAssetName,
        file: sidecarFile.uri,
      ),
      DataAsset(
        package: buildInput.packageName,
        name: indexAssetName,
        file: indexFile.uri,
      ),
    ]);
    buildOutput.metadata['flutter_scene.fmat.$bundleName.indexAssetKey'] =
        fmatFlutterAssetKey(
          package: buildInput.packageName,
          name: indexAssetName,
        );
  }

  // Declare the real inputs as dependencies. The compile skips the generated
  // .frag files; the sources that actually drive a rebuild are the
  // .fmat files and the framework GLSL they include. Every source is declared
  // even when one failed to compile, so fixing it retriggers the hook.
  buildOutput.dependencies.addAll(materialPaths.map(packageRoot.resolve));
  buildOutput.dependencies.addAll(
    _frameworkShaderFiles.map(frameworkShaders.resolve),
  );
  buildOutput.dependencies.addAll(materialCompilerSources());
}

// [directory] as an absolute URI with a trailing slash. A missing one throws
// here rather than as an unresolved #include.
Uri _includeDirectory(Uri directory) {
  final dir = Directory.fromUri(directory).absolute;
  if (!dir.existsSync()) {
    throw ArgumentError.value(
      directory,
      'includeDirectories',
      'is not a directory',
    );
  }
  return Uri.directory(dir.path).normalizePath();
}

/// The `.glsl` files under [directory], in a stable order.
@visibleForTesting
List<File> includeDirectorySources(Uri directory) =>
    Directory.fromUri(directory)
        .listSync(recursive: true)
        .whereType<File>()
        .where((file) => file.path.endsWith('.glsl'))
        .toList()
      ..sort((a, b) => a.path.compareTo(b.path));

/// The reference that resolves to [directory] against the directory [root].
@visibleForTesting
String relativeDirectory(Uri directory, Uri root) {
  List<String> segments(Uri uri) => [
    for (final segment in uri.normalizePath().pathSegments)
      if (segment.isNotEmpty) segment,
  ];
  final to = segments(directory);
  final from = segments(root);
  var shared = 0;
  while (shared < to.length &&
      shared < from.length &&
      to[shared] == from[shared]) {
    shared++;
  }
  final up = '../' * (from.length - shared);
  final down = Uri(pathSegments: [...to.skip(shared), '']).path;
  return up.isEmpty ? './$down' : '$up$down';
}
