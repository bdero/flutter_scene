import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;

import '../generated_assets/material_features.dart';
import '../shaders.dart';
import 'shader_interface.dart' show markEngineShaderLibrary;

/// Whether the build left [feature] out (the `material_features` hook
/// user-define), read from the base bundle's marker entries. False until the
/// base bundle loads.
@internal
bool materialFeatureCompiledOut(MaterialFeature feature) =>
    loadedBaseShaderLibrary?[feature.markerEntryName] != null;

final Set<MaterialFeature> _warnedCompiledOut = {};

/// Prints, once per feature, that a material asked for [feature] in a build
/// that left it out.
@internal
void warnMaterialFeatureCompiledOut(MaterialFeature feature) {
  if (!_warnedCompiledOut.add(feature)) return;
  debugPrint(
    'flutter_scene: a material uses ${feature.key}, but this build left it '
    'out (material_features: ${feature.key}: false), so it draws without it.',
  );
}

/// An engine shader bundle that holds one optional material feature's
/// shaders and loads the first time a material needs them.
///
/// A build can leave the bundle out through `material_features`. A material
/// asking for it then draws without the feature, as it does while the bundle
/// is on its way or after its load failed.
@internal
final class OnDemandShaderBundle {
  /// A bundle with the generated-tree id [id], built unless [feature] is
  /// left out, that holds the entries whose names start with one of
  /// [entryPrefixes]. [probeEntry] is an entry every build of it contains,
  /// [shaders] names what it holds in an error message ("parallax
  /// occlusion shaders") and [fallback] what its materials draw without.
  OnDemandShaderBundle({
    required this.id,
    required this.feature,
    required this.entryPrefixes,
    required this.probeEntry,
    required this.shaders,
    required this.fallback,
  }) {
    all.add(this);
  }

  /// Every bundle, in the order they were made.
  static final List<OnDemandShaderBundle> all = [];

  /// Counts the libraries that have arrived or been forgotten, so a cache of
  /// what the bundles hold can tell when to start over.
  static int get generation => _generation;
  static int _generation = 0;

  /// Whether any bundle is loading and has not arrived yet.
  static bool get anyPending => all.any((bundle) => bundle.pending);

  /// Completes when every load in flight settles, successfully or not, or
  /// null when none is in flight. Never completes with an error.
  static Future<void>? get pendingLoad {
    final loads = [for (final bundle in all) ?bundle.load];
    return switch (loads) {
      [] => null,
      [final one] => one,
      _ => Future.wait(loads),
    };
  }

  /// Loads again every bundle whose load failed, for a view retrying.
  static void retryFailed() {
    for (final bundle in all) {
      bundle.retry();
    }
  }

  /// The loaded library of the bundle that holds the entry [name], or null
  /// when no bundle holds it or the one that does has not loaded.
  static gpu.ShaderLibrary? libraryHolding(String name) =>
      holding(name)?.library;

  /// The bundle that holds the entry [name], or null when none does.
  static OnDemandShaderBundle? holding(String name) {
    for (final bundle in all) {
      if (bundle.holds(name)) return bundle;
    }
    return null;
  }

  final String id;
  final MaterialFeature feature;
  final List<String> entryPrefixes;
  final String probeEntry;
  final String shaders;
  final String fallback;

  Future<gpu.ShaderLibrary?>? _load;
  gpu.ShaderLibrary? _library;

  // Set when a load a material asked for fails, so the materials that keep
  // asking every frame do not reload and re-report it.
  bool _failed = false;

  // Set once a load completes without a library (the build left it out).
  bool _settledWithout = false;

  /// Whether [name] is an entry of this bundle.
  bool holds(String name) => entryPrefixes.any(name.startsWith);

  /// The bundle's key in the generated tree, or null when nothing built it.
  Future<String?> resolveKey({AssetSource? bundle}) async =>
      (await loadGeneratedAssetIndex(bundle)).resolveFirstKey(
        GeneratedAssetFamily.shaderBundle,
        id,
        package: engineAssetPackage,
      );

  // Completes with null when the build left the bundle out.
  Future<gpu.ShaderLibrary?> _loadLibrary() => _load ??= () async {
    try {
      // The base bundle's markers say whether the build left it out.
      await loadBaseShaderLibrary();
      if (materialFeatureCompiledOut(feature)) {
        throw const _NotBuilt();
      }
      final key = await resolveKey();
      if (key == null) {
        throw StateError(
          'The $shaders are missing. flutter_scene\'s build hook compiles '
          'them unless material_features sets ${feature.key} to false; '
          'rebuild the app.',
        );
      }
      final library = await gpu.loadShaderLibraryAsync(key);
      if (library == null || library[probeEntry] == null) {
        throw StateError(
          'Could not load the shader bundle "$key". It is compiled for the '
          'engine and target that built the app, so rebuild after changing '
          'Flutter versions or platforms.',
        );
      }
      markEngineShaderLibrary(library);
      _generation++;
      return _library = library;
    } on _NotBuilt {
      _settledWithout = true;
      return null;
    } catch (_) {
      _load = null;
      rethrow;
    }
  }();

  /// The bundle's shader library once loaded, else null.
  gpu.ShaderLibrary? get library => _library;

  /// Loads the bundle, for `Scene.preload`. Retries after a failure and
  /// throws it. Does nothing when the build left it out.
  Future<void> initialize() async {
    if (materialFeatureCompiledOut(feature)) return;
    _failed = false;
    await _loadLibrary();
  }

  /// Starts the bundle loading without awaiting it, for a material that has
  /// just started needing it. A failure is reported once and not retried
  /// from here.
  void request() {
    if (_library != null || _load != null || _failed) return;
    _loadLibrary().then<void>(
      (_) {},
      onError: (Object error, StackTrace stack) {
        _failed = true;
        reportEngineError(
          error,
          stack,
          context:
              'while loading the $shaders. Materials that need them draw '
              '$fallback',
        );
      },
    );
  }

  /// Loads the bundle again if a load failed.
  void retry() {
    if (!_failed) return;
    _failed = false;
    request();
  }

  /// Whether the bundle is loading and has not arrived yet.
  bool get pending => _load != null && _library == null && !_settledWithout;

  /// Whether a material that needs the bundle can draw with it now.
  bool get ready => debugReadyOverride ?? _library != null;

  /// Overrides [ready] for tests with no GPU.
  bool? debugReadyOverride;

  /// Completes when an in-flight load settles, successfully or not, or null
  /// when none is in flight. Never completes with an error.
  Future<void>? get load {
    if (!pending) return null;
    final load = _load!;
    if (!identical(load, _settledSource)) {
      _settledSource = load;
      _settled = load.then<void>((_) {}, onError: (Object _) {});
    }
    return _settled;
  }

  Future<gpu.ShaderLibrary?>? _settledSource;
  Future<void>? _settled;

  /// Forgets the loaded bundle and any recorded failure, for tests.
  void resetForTesting() {
    debugReadyOverride = null;
    _load = null;
    _library = null;
    _failed = false;
    _settledWithout = false;
    _generation++;
    _warnedCompiledOut.clear();
  }
}

final class _NotBuilt {
  const _NotBuilt();
}
