/// Turns the calls an app can reach into the list of shader variants to build
/// for it. Pure, so the link hook and its tests share it.
library;

import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene3d/src/fmat/fmat.dart';
import 'package:scene3d/src/fmat/fmat_emitter.dart'
    show
        kDebugViewsDefine,
        lightmapEntryName,
        materialSamplesEnvironment,
        parallaxEntryName;
import 'package:scene3d/src/generated_assets/lighting_features.dart';
import 'package:scene3d/src/generated_assets/material_features.dart';
import 'package:scene3d/src/material/shader_features.dart';
import 'package:scene3d/src/scene_features.dart' show sceneFeatureBits;
import 'package:scene3d/src/shader_variants/engine_sources.dart';
import 'package:scene3d/src/shader_variants/fmat_variants.dart';
import 'package:scene3d/src/shader_variants/material_feature_rules.dart';
import 'package:scene3d/src/shader_variants/scene_entry_points.dart';
import 'package:scene3d/src/shader_variants/scene_file_content.dart';
import 'package:scene3d/src/shader_variants/variant_index.dart';

/// A reachable `FmatMaterial.define` call.
final class PlannedDefinition {
  PlannedDefinition({required this.source, required this.features});

  /// The `.fmat` source path, or null when the call did not pass a constant.
  final String? source;

  /// The feature names, or null when the set was built at run time.
  final List<String>? features;

  Map<String, Object?> toJson() => {'source': source, 'features': features};
}

/// A reachable call that loads content from a file or from bytes.
final class PlannedLoad {
  PlannedLoad({
    required this.function,
    required this.path,
    this.appliesStage = false,
  });

  final String function;

  /// The path the call names in the app, or null when it is not a constant,
  /// names another package's file, or the content arrives as bytes.
  final String? path;

  /// Whether the call may apply the file's stage settings to a scene.
  final bool appliesStage;

  /// Whether the build read the file. Set by the plan.
  bool read = false;

  Map<String, Object?> toJson() => {
    'function': function,
    'path': path,
    'read': read,
  };
}

/// A `.fmat` an app or a package ships, with what the build of its material
/// bundle recorded.
final class BuiltMaterialSource {
  BuiltMaterialSource({
    required this.text,
    required this.package,
    required this.path,
    required this.bundle,
    required this.defines,
    this.includeDirectories = const [],
  });

  /// The `.fmat` text.
  final String text;

  /// The package that owns the bundle.
  final String package;

  /// The source's path in [package].
  final String path;

  /// The id of the bundle holding the material's generic entries.
  final String bundle;

  /// The defines every shaded entry of the bundle was built under.
  final List<String> defines;

  /// The app's own GLSL directories the bundle was built with.
  final List<Uri> includeDirectories;
}

/// One shader to build.
final class PlannedVariant {
  PlannedVariant({
    required this.entry,
    required this.family,
    required this.features,
    required this.defines,
    required this.source,
    this.beside,
    this.besidePackage,
    this.bound = const [],
    this.includeDirectories = const [],
  });

  /// A variant of an engine shader file: [defines] ahead of an include of
  /// [include].
  PlannedVariant.including({
    required this.entry,
    required this.family,
    required this.features,
    required this.defines,
    required String include,
  }) : source =
           '${[for (final define in defines) '#define $define\n'].join()}'
           '#include <$include>\n',
       beside = null,
       besidePackage = null,
       bound = const [],
       includeDirectories = const [];

  final String entry;
  final String family;
  final ShaderKey features;

  /// The defines [source] is built under.
  final List<String> defines;

  /// The GLSL source of the variant.
  final String source;

  /// The id of the material bundle holding the generic variants this one
  /// stands in for, or null for a variant of the engine's base shaders.
  final String? beside;

  /// The package that owns the [beside] bundle, or null for the engine's.
  final String? besidePackage;

  /// Directories [source] includes from besides the engine's shaders.
  final List<Uri> includeDirectories;

  /// The uniform blocks and samplers the runtime binds by name, which the
  /// compiled variant has to declare under those names.
  final List<String> bound;

  ShaderVariantIndexEntry toIndexEntry() => ShaderVariantIndexEntry(
    entry: entry,
    family: family,
    features: [
      for (final feature in shaderFeatures3D.featuresOf(features)) feature.name,
    ],
    beside: beside,
    besidePackage: besidePackage,
  );
}

/// What an app's reachable code needs from the 3D renderer's shaders.
final class ShaderPlan3D {
  ShaderPlan3D({
    required this.definitions,
    required this.entryPoints,
    required this.sceneFeatures,
    required this.loads,
    required this.variants,
    required this.notes,
    this.declaredSceneFeatures = const [],
  });

  final List<PlannedDefinition> definitions;

  /// The reachable [SceneEntryPoint]s, sorted.
  final List<String> entryPoints;

  /// The scene shader features a draw in this app may need.
  final Set<ShaderFeature3D> sceneFeatures;

  /// The sets of scene features the app declared with
  /// `SceneFeatures.define`, which the variants are built for in place of
  /// [sceneFeatures]. Empty when it declared none the build could read.
  final List<List<String>> declaredSceneFeatures;

  final List<PlannedLoad> loads;

  /// The variants to build beside the generic ones. Empty when the generic
  /// variants already fit the app exactly.
  final List<PlannedVariant> variants;

  /// What the plan could not see or chose not to build, for the report.
  final List<String> notes;

  Map<String, Object?> toJson() => {
    'definitions': [for (final definition in definitions) definition.toJson()],
    'entry_points': entryPoints,
    'scene_features': [for (final feature in sceneFeatures) feature.name]
      ..sort(),
    if (declaredSceneFeatures.isNotEmpty)
      'declared_scene_features': declaredSceneFeatures,
    'loads': [for (final load in loads) load.toJson()],
    'variants': [
      for (final variant in variants) variant.toIndexEntry().toJson(),
    ],
    'notes': notes,
  };
}

// The load functions that name a file, and the ones that take bytes.
const Map<(String?, String), bool> _loadFunctions = {
  (null, 'loadScene'): true,
  ('Node', 'fromGlbAsset'): true,
  (null, 'loadFsceneAsset'): true,
  (null, 'loadFscenebAsset'): true,
  ('Node', 'fromGlbBytes'): false,
  ('Node', 'fromGltfBytes'): false,
  (null, 'loadFscenebBytesAsync'): false,
};

// The standard shader's families, by the material feature each is built
// with. Every one is flutter_scene_standard.frag under different defines.
const String _standardInclude = 'flutter_scene_standard.frag';

/// Plans the 3D renderer's shader variants from the [calls] an app can reach
/// into this package.
///
/// [compiledOutLighting] and [compiledOutMaterial] are the features the build
/// leaves out of every shader, which no variant brings back.
///
/// [debugViews] is whether the build compiles the surface debug views into
/// the `.fmat` materials' shaders, which their variants then carry too.
///
/// [readFile] gives the content of the scene file a load call names by a
/// constant path, or null when it cannot. Content the plan cannot read may
/// hold anything, so it makes every scene feature a file can carry reachable.
///
/// [readMaterial] gives the text of one of the engine's `.fmat` sources by
/// its path, and [locateMaterial] an app's or a package's own with the bundle
/// it was built into. Either gives null when it cannot, and no variants of
/// that material are planned then.
ShaderPlan3D planShaders3D(
  List<RecordedCall> calls, {
  Set<LightingFeature> compiledOutLighting = const {},
  Set<MaterialFeature> compiledOutMaterial = const {},
  bool debugViews = false,
  SceneFileContent? Function(String path)? readFile,
  String? Function(String path)? readMaterial,
  BuiltMaterialSource? Function(String path)? locateMaterial,
}) {
  final definitions = <PlannedDefinition>[];
  // The scene feature sets the app declared, null for one whose set is not
  // a constant.
  final declaredSets = <List<String>?>[];
  final loadedMaterials = <String?>[];
  final entryPoints = <String>{};
  final loads = <PlannedLoad>[];
  final notes = <String>[];
  for (final call in calls) {
    if (call.scope == 'FmatMaterial' && call.name == 'define') {
      definitions.add(
        PlannedDefinition(
          source: call.stringAt(0),
          features: call.stringsNamed('features', fallback: const []),
        ),
      );
    } else if (call.scope == 'SceneFeatures' && call.name == 'define') {
      final features = call.positional.isEmpty ? null : call.positional.first;
      declaredSets.add(
        features is List && features.every((feature) => feature is String)
            ? features.cast<String>()
            : null,
      );
    } else if (call.scope == null && call.name == 'loadFmatMaterial') {
      // A material loaded by its path draws with none of its features until
      // it is given a definition, which is a define call of its own.
      loadedMaterials.add(_loadedMaterialSource(call));
    } else if (call.scope == null && call.name == 'markSceneEntryPoint') {
      final entryPoint = call.stringAt(0);
      // A marker the build cannot read could be any of them.
      entryPoints.addAll(
        entryPoint == null ? SceneEntryPoint.values : [entryPoint],
      );
    } else if (_loadFunctions[(call.scope, call.name)] case final namesFile?) {
      loads.add(
        PlannedLoad(
          function: call.scope == null
              ? call.name
              : '${call.scope}.${call.name}',
          // A file in another package is found another way.
          // TODO(shader-variants-package-loads): read those too.
          path: namesFile && call.named['package'] == null
              ? call.stringAt(0)
              : null,
          appliesStage: call.named['applyStageTo'] != null,
        ),
      );
    }
  }

  // Which standard families the app's materials draw with, and which of the
  // physical shaders with which sets of extensions. A definition listing an
  // extension draws with the opaque physical shader whatever its values are,
  // and one listing transmission with the transmissive one while the value
  // is set. Either is built with the extensions the definition lists.
  var standard = false;
  var lightmap = false;
  var parallax = false;
  final opaque = <int>{};
  final opaqueLightmap = <int>{};
  final opaqueParallax = <int>{};
  final transmissive = <int>{};
  void need(List<String> features) {
    final baked = features.contains(PhysicallyBasedFeatureName.lightmap);
    final marched = features.contains(
      PhysicallyBasedFeatureName.parallaxOcclusion,
    );
    final extensions = physicalExtensionBitsOf(features);
    if (features.contains(PhysicallyBasedFeatureName.transmission)) {
      transmissive.add(extensions);
    }
    if (features.any(PhysicallyBasedFeatureName.extensions.contains)) {
      opaque.add(extensions);
      if (baked) opaqueLightmap.add(extensions);
      if (marched) opaqueParallax.add(extensions);
      return;
    }
    standard = true;
    lightmap |= baked;
    parallax |= marched;
  }

  // A definition the build cannot read may list any extension.
  void needAnyPhysical({bool lightmapped = true}) {
    opaque.add(physicalExtensionFeatureBits);
    if (lightmapped) opaqueLightmap.add(physicalExtensionFeatureBits);
    opaqueParallax.add(physicalExtensionFeatureBits);
    transmissive.add(physicalExtensionFeatureBits);
  }

  for (final source in loadedMaterials) {
    if (source == null) {
      notes.add(
        'A material is loaded by a path made at run time, so its shaders '
        'cannot be planned. Write the path and package as constants.',
      );
      continue;
    }
    definitions.add(PlannedDefinition(source: source, features: const []));
  }
  for (final definition in definitions) {
    final source = definition.source;
    if (source != null && source != physicallyBasedSourcePath) continue;
    final features = definition.features;
    if (source == null || features == null) {
      notes.add(
        'A material definition is built at run time, so its shaders cannot '
        'be planned. Write the source and features as constants.',
      );
      standard = lightmap = parallax = true;
      needAnyPhysical();
      continue;
    }
    need(features);
  }
  final unread = <String>[];
  for (final load in loads) {
    final path = load.path;
    final content = path == null ? null : readFile?.call(path);
    if (content == null) {
      unread.add(path == null ? load.function : '${load.function}("$path")');
      continue;
    }
    load.read = true;
    entryPoints.addAll(content.entryPoints);
    content.physicallyBasedFeatures.forEach(need);
    // A stage can switch any effect on.
    // TODO(shader-variants-stage): read the stage's own settings.
    if (load.appliesStage) entryPoints.add(SceneEntryPoint.environmentSettings);
  }
  if (unread.isNotEmpty) {
    notes.add(
      'The build cannot read the content of ${unread.join(', ')}, so every '
      'scene feature a file could hold counts as reachable. Load by a '
      'constant path to a file in the app to plan for what it holds.',
    );
    entryPoints.addAll(SceneEntryPoint.values);
    standard = parallax = true;
    // A file never carries a lightmap.
    needAnyPhysical(lightmapped: false);
  }
  if (compiledOutMaterial.contains(MaterialFeature.parallaxOcclusion)) {
    parallax = false;
    opaqueParallax.clear();
  }

  final sceneFeatures = sceneFeaturesReachableFrom(entryPoints);
  // The lighting features this build has that a variant can leave out, and
  // the ones of them the app can reach. The first six are what a lean
  // generic variant leaves out, and the paths are the parts of shadow
  // sampling, which exist only in a variant that samples the shadow atlas.
  var lean = 0;
  var reachableLean = 0;
  var paths = 0;
  var reachablePaths = 0;
  // What the build compiled out, which every variant is built without as
  // the generic ones are.
  final compiledOutDefines = <String>[];
  for (final feature in LightingFeature.values) {
    if (compiledOutLighting.contains(feature)) {
      compiledOutDefines.add(feature.define);
      continue;
    }
    final keyed = ShaderFeature3D.of(feature);
    if (keyed == null) continue;
    final reachable = sceneFeatures.contains(keyed);
    if (keyed.bit & shadowPathFeatureBits != 0) {
      paths |= keyed.bit;
      if (reachable) reachablePaths |= keyed.bit;
    } else {
      lean |= keyed.bit;
      if (reachable) reachableLean |= keyed.bit;
    }
  }
  // The lighting each variant is built for: what the app declared, one set
  // for each kind of scene it shows, or else everything it can reach.
  // The base is what every lit generic variant has, lean ones included.
  final base = baseLightingFeatureBits;
  final blending = ShaderFeature3D.cascadeBlending.bit;
  final lightingSets =
      <
        ({
          int lean,
          int paths,
          int base,
          bool shadows,
          List<bool> shadowOptions,
        })
      >[];
  void addLightingSet(int bits, {required bool declared}) {
    final shadows = bits & ShaderFeature3D.shadows.bit != 0;
    lightingSets.add((
      lean: bits & lean,
      paths: bits & paths,
      base: bits & base,
      shadows: shadows,
      // A scene that can cast may also have nothing casting this frame. One
      // the app declared as casting draws that frame with the same shader,
      // and says so with a second set when it wants one without shadows.
      shadowOptions: !shadows
          ? const [false]
          : (declared ? const [true] : const [true, false]),
    ));
  }

  if (declaredSets.contains(null)) {
    notes.add(
      'A SceneFeatures.define is given a set built at run time, so the '
      'declared sets are not used and the plan covers every feature the app '
      'can reach. Write each set as a constant.',
    );
  }
  if (declaredSets.isEmpty || declaredSets.contains(null)) {
    final reachable =
        reachableLean |
        reachablePaths |
        (sceneFeatures.contains(ShaderFeature3D.punctualLights) ? base : 0) |
        (sceneFeatures.contains(ShaderFeature3D.shadows)
            ? ShaderFeature3D.shadows.bit
            : 0);
    // Blending cascades is off by default and makes every shadowed fragment
    // dearer on some GPUs, so a light that could do it gets a shadowed
    // variant with it beside the one without.
    addLightingSet(reachable & ~blending, declared: false);
    if (reachable & blending != 0) addLightingSet(reachable, declared: true);
  } else {
    for (final declared in declaredSets) {
      addLightingSet(sceneFeatureBits(declared!), declared: true);
    }
  }

  final variants = <PlannedVariant>[];
  final entries = <String>{};
  for (final (family, material) in [
    if (standard) ('Standard', 0),
    if (lightmap) ('StandardLightmap', ShaderFeature3D.lightmap.bit),
    if (parallax) ('StandardParallax', ShaderFeature3D.parallaxOcclusion.bit),
    // TODO(shader-variants-triplanar): plan the triplanar families too, the
    // standard one here and PhysicalOpaque's twins below, from a material
    // with triplanarScale set (scene_file_content reads it already). Until
    // then a triplanar draw uses the generic triplanar entries.
  ]) {
    for (final set in lightingSets) {
      for (final shadows in set.shadowOptions) {
        final lighting = set.lean | set.base | (shadows ? set.paths : 0);
        // The generic lean variant has none of the six and the full one all
        // of them, each with the base and every part of shadow sampling, so
        // either may be this variant already.
        final rest = base | (shadows ? paths : 0);
        if (lighting == (rest & ~blending) || lighting == (lean | rest)) {
          continue;
        }
        for (final cube in const [false, true]) {
          final bits =
              material |
              lighting |
              (shadows ? ShaderFeature3D.shadows.bit : 0) |
              (cube ? ShaderFeature3D.radianceCube.bit : 0);
          final entry = _entryName(family, bits);
          // Two declared sets can ask for the same variant.
          if (!entries.add(entry)) continue;
          final key = ShaderKey.lanes(bits, 0);
          variants.add(
            PlannedVariant.including(
              entry: entry,
              family: family,
              features: key,
              defines: <String>{
                ...standardVariantDefines(key),
                ...compiledOutDefines,
              }.toList(),
              include: _standardInclude,
            ),
          );
        }
      }
    }
  }

  // The physical shaders have no lean generic variants, so one is built for
  // them whenever the app cannot reach every lighting feature they carry or
  // a definition leaves an extension out.
  // TODO(shader-variants-text): build text variants too. Glyph quads draw
  // with the generic ones.
  // TODO(shader-variants-shadow-catcher): plan the shadow catcher's too.
  final unreadMaterials = <String>[];
  for (final (path, material, families) in [
    (
      physicalOpaqueSourcePath,
      0,
      [
        for (final extensions in opaque)
          (lightmapTwin: false, parallaxTwin: false, extensions: extensions),
        for (final extensions in opaqueLightmap)
          (lightmapTwin: true, parallaxTwin: false, extensions: extensions),
        for (final extensions in opaqueParallax)
          (lightmapTwin: false, parallaxTwin: true, extensions: extensions),
      ],
    ),
    (
      physicalTransmissionSourcePath,
      ShaderFeature3D.transmission.bit,
      [
        for (final extensions in transmissive)
          (lightmapTwin: false, parallaxTwin: false, extensions: extensions),
      ],
    ),
  ]) {
    if (families.isEmpty) continue;
    final source = readMaterial?.call(path);
    if (source == null) {
      unreadMaterials.add(path);
      continue;
    }
    final document = compileFmat(source, fileName: path).material;
    final carried =
        lean &
        fmatLightingFeatureBits(
          lit: true,
          skipsOcclusion: fmatSkipsOcclusion(document),
        );
    for (final (:lightmapTwin, :parallaxTwin, :extensions) in families) {
      final family = lightmapTwin
          ? lightmapEntryName(document.name)
          : parallaxTwin
          ? parallaxEntryName(document.name)
          : document.name;
      final layout =
          material |
          extensions |
          (lightmapTwin ? ShaderFeature3D.lightmap.bit : 0) |
          (parallaxTwin ? ShaderFeature3D.parallaxOcclusion.bit : 0);
      for (final (set, shadows) in [
        for (final set in lightingSets)
          for (final shadows in set.shadowOptions) (set, shadows),
      ]) {
        final lighting =
            (set.lean & carried) | set.base | (shadows ? set.paths : 0);
        // The generic entry with or without shadows is this one already.
        if (extensions == physicalExtensionFeatureBits &&
            lighting == (carried | base | (shadows ? paths : 0))) {
          continue;
        }
        for (final cube
            in materialSamplesEnvironment(document)
                ? const [false, true]
                : const [false]) {
          final bits =
              layout |
              lighting |
              (shadows ? ShaderFeature3D.shadows.bit : 0) |
              (cube ? ShaderFeature3D.radianceCube.bit : 0);
          final entry = _entryName(family, bits);
          if (!entries.add(entry)) continue;
          final key = ShaderKey.lanes(bits, 0);
          // The defines every entry of the material bundle is built under,
          // then the key's.
          final defines = <String>{
            if (debugViews) kDebugViewsDefine,
            for (final feature in LightingFeature.values)
              if (compiledOutLighting.contains(feature)) feature.define,
            ...fmatVariantDefines(document, key),
          }.toList();
          variants.add(
            PlannedVariant(
              entry: entry,
              family: family,
              features: key,
              defines: defines,
              source: emitFragmentGlsl(document, defines: defines),
              beside: physicalMaterialBundleId,
              bound: fmatBoundResources(document),
            ),
          );
        }
      }
    }
  }
  // An app's or a package's own surface materials, one family for each
  // definition, with its features compiled in and the rest out.
  // TODO(shader-variants-scene-fmat): plan the `.fmat` materials a scene
  // file names too. They draw with the generic entries.
  final planned = <String>{};
  for (final definition in definitions) {
    final source = definition.source;
    final features = definition.features;
    if (source == null || _engineSources.contains(source)) continue;
    if (compiledOutMaterial.contains(MaterialFeature.terrain) &&
        (source == terrainSourcePath || source == terrainCutoutSourcePath)) {
      continue;
    }
    if (features == null) {
      notes.add(
        'A definition of $source has features built at run time, so it gets '
        'no variants. Write the set as a constant.',
      );
      continue;
    }
    // The loader takes a path with or without its extension.
    final built = locateMaterial?.call(
      source.endsWith('.fmat') ? source : '$source.fmat',
    );
    if (built == null) {
      if (!unreadMaterials.contains(source)) unreadMaterials.add(source);
      continue;
    }
    final FmatDocument document;
    try {
      document = compileFmat(built.text, fileName: source).material;
    } on FmatException {
      // The build of its bundle reports the error.
      continue;
    }
    if (document.domain != FmatDomain.surface) continue;
    final undeclared = [
      for (final feature in features)
        if (!document.features.contains(feature)) feature,
    ];
    if (undeclared.isNotEmpty) {
      notes.add(
        'A definition of $source names ${undeclared.join(', ')}, which the '
        'material does not declare, so it gets no variants. Add it to '
        '`features:` in the .fmat.',
      );
      continue;
    }
    final family = fmatVariantFamily(built.package, built.path, features);
    if (!planned.add(family)) continue;
    // Two materials can share a name, so the entries are told apart by the
    // family's place in the plan.
    final ordinal = planned.length - 1;
    final lit = document.shadingModel != FmatShadingModel.unlit;
    final carried =
        lean &
        fmatLightingFeatureBits(
          lit: lit,
          skipsOcclusion: fmatSkipsOcclusion(document),
        );
    for (final (set, shadows) in [
      for (final set in lightingSets)
        for (final shadows in lit ? set.shadowOptions : const [false])
          (set, shadows),
    ]) {
      final lighting = lit
          ? (set.lean & carried) | set.base | (shadows ? set.paths : 0)
          : 0;
      // The bundle's one lit entry samples the shadow atlas, and with no
      // feature to fix and every lighting feature reachable that entry is
      // already this variant.
      final generic = lit ? shadows : true;
      if (generic &&
          document.features.isEmpty &&
          lighting == (lit ? carried | base | (shadows ? paths : 0) : 0)) {
        continue;
      }
      for (final cube
          in materialSamplesEnvironment(document)
              ? const [false, true]
              : const [false]) {
        // A physical source may read any extension, so it keeps them all.
        final bits =
            lighting |
            fmatExtensionFeatureBits(document) |
            (shadows ? ShaderFeature3D.shadows.bit : 0) |
            (cube ? ShaderFeature3D.radianceCube.bit : 0);
        final entry = _entryName('${document.name}_d$ordinal', bits);
        if (!entries.add(entry)) continue;
        final key = ShaderKey.lanes(bits, 0);
        final defines = <String>{
          ...built.defines,
          ...fmatVariantDefines(document, key),
        }.toList();
        variants.add(
          PlannedVariant(
            entry: entry,
            family: family,
            features: key,
            defines: defines,
            source: emitFragmentGlsl(
              document,
              defines: defines,
              fixedFeatures: features.toSet(),
            ),
            beside: built.bundle,
            besidePackage: built.package,
            includeDirectories: built.includeDirectories,
            bound: fmatBoundResources(document),
          ),
        );
      }
    }
  }
  if (unreadMaterials.isNotEmpty) {
    notes.add(
      'The build cannot read ${unreadMaterials.join(', ')}, so the materials '
      'drawn with them use the generic variants.',
    );
  }

  return ShaderPlan3D(
    definitions: definitions,
    entryPoints: entryPoints.toList()..sort(),
    sceneFeatures: sceneFeatures,
    loads: loads,
    variants: variants,
    notes: notes,
    declaredSceneFeatures: declaredSets.contains(null)
        ? const []
        : [for (final declared in declaredSets) declared!],
  );
}

// The engine's own material sources, which are planned by name above.
const Set<String> _engineSources = {
  physicallyBasedSourcePath,
  unlitSourcePath,
  shadowCatcherSourcePath,
  physicalOpaqueSourcePath,
  physicalTransmissionSourcePath,
};

// The source a `loadFmatMaterial` call names, as a definition would write
// it, or null when its path or package is not a constant.
String? _loadedMaterialSource(RecordedCall call) {
  final path = call.stringAt(0);
  if (path == null) return null;
  final file = path.endsWith('.fmat') ? path : '$path.fmat';
  if (!call.named.containsKey('package') || call.named['package'] == null) {
    return file;
  }
  final package = call.named['package'];
  return package is String ? 'packages/$package/$file' : null;
}

String _entryName(String family, int bits) =>
    '${family}_${bits.toRadixString(16).padLeft(8, '0')}';
