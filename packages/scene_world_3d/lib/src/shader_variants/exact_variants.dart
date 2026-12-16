import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/generated_assets/generated_asset_fetch.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_core/src/shader_variants/shader_key.dart';
import 'package:scene_core/src/shader_variants/shader_variant_set.dart';
import 'package:scene_world_3d/src/material/shader_features.dart';
import 'package:scene_world_3d/src/material/shader_interface.dart'
    show markEngineShaderLibrary;
import 'package:scene_world_3d/src/shader_variants/variant_index.dart';

/// The id the link hook records the variants bundle and its index under.
const String _variantsId = 'variants';

/// The shader variants a link hook built for this app, loaded beside the
/// generic ones.
@internal
final class ExactShaderVariants {
  ExactShaderVariants._(this.library, this._byFamily, this._names);

  /// The bundle holding the variants.
  final gpu.ShaderLibrary library;

  final Map<String, List<(String, ShaderKey)>> _byFamily;
  final Set<String> _names;

  /// How many variants loaded.
  int get count => _names.length;

  /// Whether [entry] names one of these variants.
  bool holds(String entry) => _names.contains(entry);

  /// The distinct first-lane bits the variants hold out of [mask].
  Set<int> featureBitSets(int mask) => {
    for (final variants in _byFamily.values)
      for (final (_, features) in variants) features.lane0 & mask,
  };

  /// The variants of [family], each a fresh [ShaderVariant], since one
  /// belongs to a single set.
  List<ShaderVariant> variantsOf(String family) => [
    for (final (name, features)
        in _byFamily[family] ?? const <(String, ShaderKey)>[])
      ShaderVariant(name, features),
  ];
}

ExactShaderVariants? _loaded;

/// The app's own shader variants once they have loaded, or null when the app
/// ships none or they are still loading.
@internal
ExactShaderVariants? get loadedExactShaderVariants => _loaded;

/// Forgets the loaded variants, so a test can load from a known state.
@visibleForTesting
void resetExactShaderVariantsForTesting([ExactShaderVariants? variants]) {
  _loaded = variants;
}

/// Builds the loaded form of [index] over [library], for [load] and tests.
/// A variant naming a feature this build does not know is skipped, and so
/// is one built beside a material bundle whose key is in
/// [staleMaterialBundles].
@internal
ExactShaderVariants exactShaderVariantsFrom(
  ShaderVariantIndex index,
  gpu.ShaderLibrary library, {
  Set<String> staleMaterialBundles = const {},
}) {
  final byName = {
    for (final feature in ShaderFeature3D.values) feature.name: feature,
  };
  final byFamily = <String, List<(String, ShaderKey)>>{};
  final names = <String>{};
  variants:
  for (final variant in index.variants) {
    if (staleMaterialBundles.contains(variant.besideKey)) continue;
    var key = ShaderKey.empty;
    for (final name in variant.features) {
      final feature = byName[name];
      if (feature == null) continue variants;
      key = key.withFeature(feature);
    }
    (byFamily[variant.family] ??= []).add((variant.entry, key));
    names.add(variant.entry);
  }
  return ExactShaderVariants._(library, byFamily, names);
}

// Says once, in a profile build, what the build that made the variants could
// not cover. Nothing shows it otherwise, since a build that succeeds prints
// none of what its hooks wrote.
void _reportAttention(ShaderVariantIndex index) {
  if (!kProfileMode || index.attention.isEmpty) return;
  debugPrint(
    'flutter_scene: the build could not make a shader variant for everything '
    'this app draws, so some draws use larger generic shaders.\n'
    '${[for (final line in index.attention) '  $line\n'].join()}'
    'Run `dart run flutter_scene:shaders` for the whole plan.',
  );
}

/// Loads the shader variants a link hook built for this app, if it ships any.
///
/// They are extra. Whatever goes wrong here, the app draws with the generic
/// variants, so this never throws.
@internal
Future<void> loadExactShaderVariants({AssetSource? bundle}) async {
  if (_loaded != null) return;
  // A debug build draws with the generic variants. Ones a profile or release
  // build left in the app's tree match until a `.fmat` is edited and hot
  // reloaded, and would then go on drawing the code from before the edit.
  if (kDebugMode) return;
  try {
    final assets = await loadGeneratedAssetIndex(bundle);
    final indexKey = assets.resolveFirstKey(
      GeneratedAssetFamily.shaderVariants,
      _variantsId,
      package: engineAssetPackage,
    );
    final bundleKey = assets.resolveFirstKey(
      GeneratedAssetFamily.shaderBundle,
      _variantsId,
      package: engineAssetPackage,
    );
    if (indexKey == null || bundleKey == null) return;
    final index = ShaderVariantIndex.decode(
      await loadGeneratedAssetString(indexKey, bundle: bundle),
    );
    if (index == null) return;
    // Variants built beside other generic shaders than the ones this app
    // loaded (a build from before a source or engine change, left in the
    // tree) would draw differently, so they are left alone.
    final generic = assets.lookup(
      GeneratedAssetFamily.shaderBundle,
      'base',
      package: engineAssetPackage,
    );
    if (generic.isEmpty || generic.first.entry.stamp != index.genericStamp) {
      return;
    }
    _reportAttention(index);
    // The same goes for a variant standing in for a material bundle's
    // entries, checked against that bundle.
    final stale = <String>{
      for (final variant in index.variants)
        if (variant.besideKey case final key?)
          if (assets
                  .lookup(
                    GeneratedAssetFamily.material,
                    '${variant.beside}#shaderbundle',
                    package: variant.besidePackage ?? engineAssetPackage,
                  )
                  .firstOrNull
                  ?.entry
                  .stamp !=
              index.materialStamps[key])
            key,
    };
    final library = await gpu.loadShaderLibraryAsync(bundleKey);
    if (library == null) return;
    markEngineShaderLibrary(library);
    _loaded = exactShaderVariantsFrom(
      index,
      library,
      staleMaterialBundles: stale,
    );
  } catch (error) {
    debugPrint(
      'flutter_scene: the shader variants built for this app did not load, '
      'so it draws with the generic ones. $error',
    );
  }
}
