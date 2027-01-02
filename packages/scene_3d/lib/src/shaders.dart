import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/generated_assets/generated_assets.dart';
import 'package:scene_3d/src/chunked_shader_library.dart';
import 'package:scene_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_3d/src/material/shader_interface.dart'
    show markEngineShaderLibrary;
import 'package:scene_3d/src/shader_chunks.dart';

gpu.ShaderLibrary? _baseShaderLibrary;

/// Why the last [loadBaseShaderLibrary] attempt failed, retained so the
/// synchronous [baseShaderLibrary] getter can name the real cause.
///
/// Without it the getter only knows the library is absent, and says to await
/// `Scene.initializeStaticResources()`, the very call that already failed.
Object? _baseShaderLibraryLoadError;

/// The failure that stopped the last [loadBaseShaderLibrary], or null if it has
/// not run or did not fail. Reported through [baseShaderLibrary] so the cause
/// reaches web, where `dart:developer` `log()` output is not visible.
@visibleForTesting
Object? get baseShaderLibraryLoadError => _baseShaderLibraryLoadError;

/// The shader bundle shipped with `flutter_scene`.
///
/// Contains the vertex and fragment shaders used by the built-in
/// geometries (`UnskinnedVertex`, `SkinnedVertex`) and materials
/// (`StandardFragment`, `UnlitFragment`). Custom [Geometry] or [Material]
/// subclasses can pull additional shaders from this library.
///
/// Reading a shader bundle from an asset is asynchronous on every backend,
/// so the bundle must be loaded ahead of time by awaiting
/// [Scene.initializeStaticResources] (which calls [loadBaseShaderLibrary]);
/// accessing this getter before that completes throws.
/// {@category Assets and loading}
gpu.ShaderLibrary get baseShaderLibrary {
  final cached = _baseShaderLibrary;
  if (cached == null) {
    final cause = _baseShaderLibraryLoadError;
    throw Exception(
      cause == null
          ? 'The base shader bundle has not been loaded yet. Await '
                'Scene.initializeStaticResources() before constructing geometry '
                'or materials that touch the base shader library.'
          // Pointing at initializeStaticResources() would send the developer
          // back to the call that already ran and failed, so lead with why.
          : 'The base shader bundle failed to load, so anything that touches '
                'the base shader library throws. The load reported: $cause',
    );
  }
  return cached;
}

/// Resolves the asset key the base shader bundle shipped under: the app's own
/// generated tree, then flutter_scene's, which its own hook always fills.
@visibleForTesting
Future<String?> resolveBaseShaderBundleKey({AssetSource? bundle}) async {
  return (await loadGeneratedAssetIndex(bundle)).resolveFirstKey(
    GeneratedAssetFamily.shaderBundle,
    'base',
    package: engineAssetPackage,
  );
}

/// The base shader library once it has loaded, else null. For code that may
/// run before [Scene.initializeStaticResources] completes.
@internal
gpu.ShaderLibrary? get loadedBaseShaderLibrary => _baseShaderLibrary;

/// The lighting features the loaded base bundle was built without (the
/// `lighting_features` hook user-define), read from its marker entries. Empty
/// until the bundle loads.
@internal
Set<LightingFeature> get compiledOutLightingFeatures {
  final lib = _baseShaderLibrary;
  if (lib == null) return const {};
  if (!identical(lib, _compiledOutLibrary)) {
    _compiledOutLibrary = lib;
    _compiledOut = {
      for (final f in LightingFeature.values)
        if (lib[f.markerEntryName] != null) f,
    };
  }
  return _compiledOut;
}

/// Whether the app chose the generic shader variants over ones built for it
/// (`shader_variants: generic`), read from the loaded base bundle's marker.
@internal
bool get choseGenericShaderVariants =>
    _baseShaderLibrary?[genericShaderVariantsMarkerEntry] != null;

gpu.ShaderLibrary? _compiledOutLibrary;
Set<LightingFeature> _compiledOut = const {};

/// Asynchronously loads and caches the base shader bundle. Idempotent.
/// Called by [Scene.initializeStaticResources] so the synchronous
/// [baseShaderLibrary] getter has a cached library to return (shader assets
/// can't be read synchronously on any backend).
/// {@category Assets and loading}
Future<void> loadBaseShaderLibrary({AssetSource? bundle}) async {
  if (_baseShaderLibrary != null) {
    return;
  }
  try {
    await _loadBaseShaderLibrary(bundle);
  } catch (error) {
    // Retained for the getter, which is synchronous and otherwise cannot say
    // more than "not loaded yet". Cleared on the next successful load.
    _baseShaderLibraryLoadError = error;
    rethrow;
  }
  _baseShaderLibraryLoadError = null;
}

Future<void> _loadBaseShaderLibrary(AssetSource? bundle) async {
  final key = await resolveBaseShaderBundleKey(bundle: bundle);
  if (key == null) {
    final built = (await loadGeneratedAssetIndex(bundle)).targetsOf(
      GeneratedAssetFamily.shaderBundle,
      'base',
      package: engineAssetPackage,
    );
    throw Exception(
      built.isEmpty
          ? baseShaderBundleMissingMessage
          : baseShaderBundleWrongTargetMessage(built),
    );
  }
  final lib = await gpu.loadShaderLibraryAsync(key);
  if (lib == null) {
    throw Exception(baseShaderBundleLoadFailureMessage(key));
  }
  // A bundle the engine cannot unpack still loads; every lookup in it just
  // returns null, which without this check leaves the scene "ready" and drawing
  // nothing. Probe one shader that is always present.
  if (lib[baseShaderBundleProbeName] == null) {
    throw Exception(baseShaderBundleUnusableMessage(key));
  }
  markEngineShaderLibrary(lib);
  // A target that fetches its shaders gets the bundle in chunks.
  final chunkKeys = (await loadGeneratedAssetIndex(bundle)).chunkKeysOf(
    GeneratedAssetFamily.shaderBundle,
    'base',
    package: engineAssetPackage,
  );
  if (chunkKeys.isEmpty) {
    _baseShaderLibrary = lib;
    return;
  }
  final chunked = ChunkedShaderLibrary(
    core: lib,
    chunkKeys: chunkKeys,
    chunkOf: (entry) => engineShaderChunkOf('base', entry),
    onLoaded: markEngineShaderLibrary,
  );
  await chunked.load([
    for (final chunk in chunked.chunks)
      if (!shaderChunkLoadsOnFirstUse('base', chunk)) chunk,
  ]);
  _baseShaderLibrary = chunked;
}

/// Whether the effect shaders of the engine's bundles load when a scene first
/// turns their effect on, instead of with the bundle. Set by `Scene.preload`
/// before the bundles load.
@internal
bool effectShadersLoadOnFirstUse = false;

/// Whether the lit shader variants of the engine's bundles load when a draw
/// first needs one, instead of with the bundle. Set by `Scene.preload` before
/// the bundles load.
@internal
bool litShadersLoadOnFirstUse = false;

/// Whether [chunk] of the engine bundle [bundle] is left to load on first
/// use under the settings above.
@internal
bool shaderChunkLoadsOnFirstUse(String bundle, String chunk) =>
    isLitShaderChunk(bundle, chunk)
    ? litShadersLoadOnFirstUse
    : effectShadersLoadOnFirstUse;

/// The base library's chunks when the build split it, else null.
@internal
ChunkedShaderLibrary? get chunkedBaseShaderLibrary =>
    switch (_baseShaderLibrary) {
      final ChunkedShaderLibrary chunked => chunked,
      _ => null,
    };

/// Starts loading [chunk] of the base bundle if it has yet to arrive, and
/// returns whether it has. True where the bundle is not split.
@internal
bool baseShaderChunkReady(String chunk) {
  final chunked = chunkedBaseShaderLibrary;
  if (chunked == null || chunked.isLoaded(chunk)) return true;
  chunked.request(chunk);
  return false;
}

/// Drops the cached library and any retained load failure, so a test can drive
/// the load path from a known state. With [library], installs it as the one
/// loaded.
@visibleForTesting
void debugResetBaseShaderLibrary([gpu.ShaderLibrary? library]) {
  _baseShaderLibrary = library;
  _baseShaderLibraryLoadError = null;
}

/// A base-bundle entry every build contains, used to tell a bundle this engine
/// can read from one it cannot.
@visibleForTesting
const String baseShaderBundleProbeName = 'UnskinnedVertex';

/// Nothing built the bundle at all, which means flutter_scene's own build hook
/// did not run.
@visibleForTesting
const String baseShaderBundleMissingMessage =
    'The engine shader bundle is missing. flutter_scene\'s build hook compiles '
    'it during the build, so this is a build that ran without hooks. Rebuild '
    'with a Flutter version that runs package build hooks, and clean the build '
    'directory if the app was built before.';

/// The bundle was built, but only for other platforms. A tree shared by builds
/// for several platforms (the pub cache is shared by every project on the
/// machine) holds one bundle per target, and none of them is this one.
@visibleForTesting
String baseShaderBundleWrongTargetMessage(List<String> built) =>
    'The engine shader bundle was trimmed for ${built.join(', ')}, but this '
    'app runs on $currentShaderTarget, and a bundle trimmed to one set of '
    'backends cannot be read by another. The build that should have produced it '
    'did not run or did not finish. Rebuild the app, and delete '
    '$generatedAssetsEntry first if it was written by an older flutter_scene.';

/// The bundle loaded, but this engine cannot unpack anything in it, which the
/// engine also reports per lookup as `Failed to unpack shader "..." from
/// bundle`.
@visibleForTesting
String baseShaderBundleUnusableMessage(String key) =>
    'The engine shader bundle ($key) loaded but holds no shader this build can '
    'read, so every draw would silently produce nothing. Two things cause '
    'that. The build trims every bundle to the backends its target needs, and '
    'this one was trimmed for a different target than the one running (this '
    'app needs $currentShaderTarget), which happens when one '
    '$generatedAssetsEntry tree is shared by builds for different platforms. '
    'Or it was compiled by a different Flutter engine, which the bundle format '
    'is tied to. Both are fixed by rebuilding, so run `flutter clean`, delete '
    '$generatedAssetsEntry, and build again.';

@visibleForTesting
String baseShaderBundleLoadFailureMessage(String key) =>
    'Failed to load the engine shader bundle ($key). It is compiled for the '
    'engine that built the app, so rebuild after changing Flutter versions. '
    'A clean build ($generatedAssetsEntry and the app bundle) resolves a stale '
    'copy.';
