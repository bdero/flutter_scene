/// Turns the calls an app can reach into the list of shader variants to build
/// for it. Pure, so the link hook and its tests share it.
library;

import 'package:scene_core/src/shader_variants/analysis/recorded_calls.dart';
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_world_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_world_3d/src/generated_assets/material_features.dart';
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:scene_world_3d/src/shader_variants/engine_sources.dart';
import 'package:scene_world_3d/src/shader_variants/material_feature_rules.dart';
import 'package:scene_world_3d/src/shader_variants/scene_entry_points.dart';
import 'package:scene_world_3d/src/shader_variants/scene_file_content.dart';
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';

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

/// One shader to build: [defines] ahead of an include of [include].
final class PlannedVariant {
  PlannedVariant({
    required this.entry,
    required this.family,
    required this.features,
    required this.defines,
    required this.include,
  });

  final String entry;
  final String family;
  final ShaderKey features;
  final List<String> defines;
  final String include;

  /// The GLSL source of the variant.
  String get source =>
      '${[for (final define in defines) '#define $define\n'].join()}'
      '#include <$include>\n';

  ShaderVariantIndexEntry toIndexEntry() => ShaderVariantIndexEntry(
    entry: entry,
    family: family,
    features: [
      for (final feature in shaderFeatures3D.featuresOf(features)) feature.name,
    ],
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
  });

  final List<PlannedDefinition> definitions;

  /// The reachable [SceneEntryPoint]s, sorted.
  final List<String> entryPoints;

  /// The scene shader features a draw in this app may need.
  final Set<ShaderFeature3D> sceneFeatures;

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
/// [readFile] gives the content of the scene file a load call names by a
/// constant path, or null when it cannot. Content the plan cannot read may
/// hold anything, so it makes every scene feature a file can carry reachable.
ShaderPlan3D planShaders3D(
  List<RecordedCall> calls, {
  Set<LightingFeature> compiledOutLighting = const {},
  Set<MaterialFeature> compiledOutMaterial = const {},
  SceneFileContent? Function(String path)? readFile,
}) {
  final definitions = <PlannedDefinition>[];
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

  // Which standard families the app's materials draw with.
  var standard = false;
  var lightmap = false;
  var parallax = false;
  void need(List<String> features) {
    if (features.any(PhysicallyBasedFeatureName.extensions.contains)) {
      // TODO(shader-variants-physical): build variants of the physical
      // shaders too. They come from a .fmat, so they need the emitter.
      return;
    }
    standard = true;
    lightmap |= features.contains(PhysicallyBasedFeatureName.lightmap);
    parallax |= features.contains(PhysicallyBasedFeatureName.parallaxOcclusion);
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
  }
  if (compiledOutMaterial.contains(MaterialFeature.parallaxOcclusion)) {
    parallax = false;
  }

  final sceneFeatures = sceneFeaturesReachableFrom(entryPoints);
  var lean = 0;
  var reachableLean = 0;
  // What the build compiled out that no key names, so every variant is
  // built without it as the generic ones are.
  final unkeyedDefines = <String>[];
  for (final feature in LightingFeature.values) {
    final keyed = ShaderFeature3D.of(feature);
    if (compiledOutLighting.contains(feature)) {
      if (keyed == null) unkeyedDefines.add(feature.define);
      continue;
    }
    if (keyed == null) continue;
    lean |= keyed.bit;
    if (sceneFeatures.contains(keyed)) reachableLean |= keyed.bit;
  }

  final variants = <PlannedVariant>[];
  // With none of these features reachable the generic lean variants are
  // already exact, and with all of them the full ones are.
  if (reachableLean != 0 && reachableLean != lean) {
    final all = ShaderKey.of(ShaderFeature3D.values);
    final shadowOptions = sceneFeatures.contains(ShaderFeature3D.shadows)
        ? const [true, false]
        : const [false];
    for (final (family, material) in [
      if (standard) ('Standard', 0),
      if (lightmap) ('StandardLightmap', ShaderFeature3D.lightmap.bit),
      if (parallax) ('StandardParallax', ShaderFeature3D.parallaxOcclusion.bit),
    ]) {
      for (final shadows in shadowOptions) {
        for (final cube in const [false, true]) {
          final bits =
              material |
              reachableLean |
              (shadows ? ShaderFeature3D.shadows.bit : 0) |
              (cube ? ShaderFeature3D.radianceCube.bit : 0);
          final key = ShaderKey.lanes(bits, 0);
          variants.add(
            PlannedVariant(
              entry: '${family}_${bits.toRadixString(16).padLeft(8, '0')}',
              family: family,
              features: key,
              defines: [
                ...shaderFeatures3D.definesFor(key, relevant: all),
                ...unkeyedDefines,
              ],
              include: _standardInclude,
            ),
          );
        }
      }
    }
  }

  return ShaderPlan3D(
    definitions: definitions,
    entryPoints: entryPoints.toList()..sort(),
    sceneFeatures: sceneFeatures,
    loads: loads,
    variants: variants,
    notes: notes,
  );
}
