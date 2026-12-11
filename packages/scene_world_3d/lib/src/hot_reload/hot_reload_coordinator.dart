import 'dart:convert';
import 'dart:developer' as developer;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/listenable.dart';
import 'package:scene_core/src/base/assets.dart';

import 'package:scene/schema.dart' show encodeComponentSchemas;

import 'package:scene_world_3d/src/fscene/realize/realize.dart'
    show defaultComponentRegistry;
import 'package:scene_world_3d/src/fscene/source/source_scene_loader.dart';
import 'package:scene_core/src/generated_assets/generated_asset_lookup.dart';
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:scene_world_3d/src/hot_reload/fingerprinted_bundle.dart';
import 'package:scene_world_3d/src/hot_reload/hot_reloadable_fmat.dart';
import 'package:scene_world_3d/src/importer/scene_registry.dart'
    show clearSceneRegistryCache;
import 'package:scene_world_3d/src/node.dart';
import 'package:scene_world_3d/src/scene_encoder.dart';

/// Coordinates in-place asset hot reload (debug only).
///
/// `loadFmatMaterial` registers the live [FmatMaterial]s it hands out;
/// a `SceneView` calls [onReassemble] on hot reload, and this:
///
///  * reinitializes any changed `.shaderbundle` in place (so an edit to a
///    `.fmat`'s GLSL body reloads the shader), and
///  * re-reads any changed `.fmat` sidecar and refreshes the affected materials'
///    render state and parameters, and
///  * re-runs any registered scene, texture, or environment load whose asset
///    content changed,
///
/// so a `.fmat` edit shows up without a restart and without app-side wiring.
///
/// The shader reload calls `ShaderLibrary.reinitialize`, the same engine entry
/// point the `ext.ui.gpu.reinitializeShaderLibrary` service extension drives;
/// calling it here means flutter_scene does not depend on flutter_tools
/// dispatching that extension.
///
/// Registration uses [WeakReference]s, so tracking never keeps a material (or
/// its scene) alive. Everything here is gated on [kDebugMode] and tree-shaken
/// from release builds.
class HotReloadCoordinator {
  HotReloadCoordinator._() {
    _registerDevService();
  }

  /// The process-wide coordinator.
  static final HotReloadCoordinator instance = HotReloadCoordinator._();

  /// Registers the debug VM-service dev channel an attached editor drives:
  /// `ext.flutter_scene.reloadScene` refreshes changed assets without a hot
  /// reload (reporting whether scenes load straight from project sources),
  /// and `ext.flutter_scene.componentSchemas` exports the process registry's
  /// component schemas as data, so an out-of-process editor renders
  /// inspectors for component types it was never compiled with.
  void _registerDevService() {
    if (!kDebugMode) return;
    try {
      developer.registerExtension('ext.flutter_scene.reloadScene', (
        method,
        params,
      ) async {
        await refresh();
        return developer.ServiceExtensionResponse.result(
          jsonEncode({
            'type': 'Success',
            'sourceLoading': sceneSourceLoadingActive,
          }),
        );
      });
      developer.registerExtension('ext.flutter_scene.componentSchemas', (
        method,
        params,
      ) async {
        // Read live at call time, so registrations made after startup are
        // always visible without any change notification.
        return developer.ServiceExtensionResponse.result(
          jsonEncode({
            'type': 'Success',
            'schemas': encodeComponentSchemas(
              defaultComponentRegistry().schemas,
            ),
          }),
        );
      });
    } catch (_) {
      // Unsupported embedder, or already registered.
    }
  }

  /// Notifies after each refresh pass so mounted `SceneView`s repaint (an
  /// extension-driven refresh has no reassemble to do it).
  SceneListenable get assetsRefreshed => _assetsRefreshed;
  final _RefreshNotifier _assetsRefreshed = _RefreshNotifier();

  final List<_MaterialRegistration> _materials = <_MaterialRegistration>[];
  final List<_SceneRegistration> _scenes = <_SceneRegistration>[];
  final List<_TextureRegistration> _textures = <_TextureRegistration>[];
  final List<_EnvironmentRegistration> _environments =
      <_EnvironmentRegistration>[];

  /// Content hash of each sidecar / shader bundle / scene / texture /
  /// environment asset last seen, to skip unchanged assets.
  final Map<String, int> _sidecarHashes = <String, int>{};
  final Map<String, int> _shaderBundleHashes = <String, int>{};
  final Map<String, int> _sceneHashes = <String, int>{};
  final Map<String, int> _textureHashes = <String, int>{};
  final Map<String, int> _environmentHashes = <String, int>{};

  bool _refreshing = false;

  /// Registers an `.fmat`-backed [material] (a surface material or a sky)
  /// whose shader bundle is at [shaderBundleAssetKey] and whose per-entry
  /// metadata lives under [entryName] in the sidecar at [sidecarAssetKey].
  /// No-op outside debug.
  void registerFmat(
    HotReloadableFmat material, {
    required String sidecarAssetKey,
    required String shaderBundleAssetKey,
    required String entryName,
  }) {
    if (!kDebugMode) return;
    _materials.add(
      _MaterialRegistration(
        WeakReference<HotReloadableFmat>(material),
        sidecarAssetKey,
        shaderBundleAssetKey,
        entryName,
      ),
    );
    _seedBytesHash(
      shaderBundleAssetKey,
      defaultAssetSource,
      _shaderBundleHashes,
    );
    _seedSidecarHash(sidecarAssetKey);
  }

  /// Registers a scene [root] loaded from the `.fsceneb` asset [assetKey]. On
  /// hot reload, when the content of any asset the scene depends on changes,
  /// [onReload] is invoked to re-read the document and patch the live graph in
  /// place (see `loadScene`). The closure owns the re-read / re-compose /
  /// diff / patch; the coordinator only detects the content change and drops
  /// the registration once [root] is collected. No-op outside debug.
  ///
  /// [dependencies] is the live set of asset keys the scene is composed from
  /// ([assetKey] plus any referenced prefab `.fsceneb`s); the caller may
  /// mutate it in place as references change across reloads. Defaults to just
  /// [assetKey]. [bundle] is the bundle the keys load from (default
  /// [defaultAssetSource]).
  void registerScene(
    Node root, {
    required String assetKey,
    Set<String>? dependencies,
    AssetSource? bundle,
    required Future<void> Function() onReload,
  }) {
    if (!kDebugMode) return;
    final keys = dependencies ?? {assetKey};
    _scenes.add(
      _SceneRegistration(
        WeakReference<Node>(root),
        assetKey,
        keys,
        bundle ?? defaultAssetSource,
        onReload,
      ),
    );
    for (final key in Set<String>.of(keys)) {
      _seedBytesHash(key, bundle ?? defaultAssetSource, _sceneHashes);
    }
  }

  /// Registers a texture [source] loaded from the cooked texture asset
  /// [assetKey]. On hot reload, when the asset's content changes, [onReload]
  /// is invoked with the key to re-read and re-upload it in place (see
  /// `loadTexture`); the registration is dropped once [source] is collected.
  /// [resolveAssetKey] re-resolves the key each pass, so a texture whose
  /// cooked file is renamed (a `buildTextures` encoding switch swaps `.fstex`
  /// and `.ktx2`) keeps reloading. No-op outside debug.
  void registerTexture(
    Object source, {
    required String assetKey,
    AssetSource? bundle,
    Future<String> Function()? resolveAssetKey,
    required Future<void> Function(String assetKey) onReload,
  }) {
    if (!kDebugMode) return;
    _textures.add(
      _TextureRegistration(
        WeakReference<Object>(source),
        assetKey,
        bundle ?? defaultAssetSource,
        resolveAssetKey,
        onReload,
      ),
    );
    _seedBytesHash(assetKey, bundle ?? defaultAssetSource, _textureHashes);
  }

  /// Registers an environment loaded from the equirect image asset [assetKey]
  /// on behalf of [anchor] (the object whose environment it is, typically a
  /// `Scene`). On hot reload, when the asset's content changes, [onReload] is
  /// invoked to re-run the load. The [anchor] is held weakly and one
  /// registration exists per anchor (a later call replaces the earlier one),
  /// so re-loading a scene's environment never stacks registrations. The
  /// closure must not capture [anchor] strongly. No-op outside debug.
  void registerEnvironment(
    Object anchor, {
    required String assetKey,
    AssetSource? bundle,
    required Future<void> Function() onReload,
  }) {
    if (!kDebugMode) return;
    _environments.removeWhere((r) {
      final target = r.anchor.target;
      return target == null || identical(target, anchor);
    });
    _environments.add(
      _EnvironmentRegistration(
        WeakReference<Object>(anchor),
        assetKey,
        bundle ?? defaultAssetSource,
        onReload,
      ),
    );
    _seedBytesHash(assetKey, bundle ?? defaultAssetSource, _environmentHashes);
  }

  /// Seeds [store] with the hash of [key]'s content as of registration, so
  /// the first reassemble only reloads assets that actually changed since
  /// they were loaded (instead of treating every never-hashed asset as
  /// changed and re-reading every registered scene and bundle).
  final Set<String> _seeding = <String>{};

  void _seedBytesHash(String key, AssetSource bundle, Map<String, int> store) {
    if (store.containsKey(key) || !_seeding.add(key)) return;
    final fingerprint = _fingerprintFor(bundle, key);
    if (fingerprint != null) {
      store[key] = fingerprint;
      return;
    }
    bundle
        .load(key)
        .then((data) {
          store.putIfAbsent(
            key,
            () => _fnv1aBytes(
              data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
            ),
          );
        })
        .catchError((_) {
          // Not loadable right now; the first reassemble hashes it instead.
        });
  }

  void _seedSidecarHash(String key) {
    if (_sidecarHashes.containsKey(key) || !_seeding.add(key)) return;
    defaultAssetSource
        .loadString(key)
        .then((contents) {
          _sidecarHashes.putIfAbsent(key, () => _fnv1a(contents));
        })
        .catchError((_) {});
  }

  /// Called by every mounted `SceneView` on hot reload. Refreshes changed
  /// assets once per reload (callers while a refresh is already in flight are
  /// ignored). No-op outside debug.
  void onReassemble() {
    if (!kDebugMode) return;
    if (_refreshing) return;
    _refreshing = true;
    refresh().whenComplete(() => _refreshing = false);
  }

  /// One full refresh pass, awaitable and serialized (a call while a pass is
  /// in flight runs its own pass after, so a save landing mid-refresh is
  /// never missed). No-op outside debug.
  Future<void> refresh() {
    if (!kDebugMode) return Future.value();
    final run = _refreshChain.then((_) => _refresh());
    _refreshChain = run.catchError((Object _) {});
    return run.whenComplete(_assetsRefreshed.notify);
  }

  Future<void> _refreshChain = Future.value();

  Future<void> _refresh() async {
    // A regenerated source can repoint the manifest, so the cached index must
    // not outlive a reload.
    clearGeneratedAssetIndexCache();
    clearSceneRegistryCache();
    _materials.removeWhere((r) => r.material.target == null);
    _scenes.removeWhere((r) => r.root.target == null);
    _textures.removeWhere((r) => r.source.target == null);
    _environments.removeWhere((r) => r.anchor.target == null);
    if (_materials.isEmpty &&
        _scenes.isEmpty &&
        _textures.isEmpty &&
        _environments.isEmpty) {
      return;
    }

    await _reinitializeChangedShaderBundles();
    await _refreshChangedSidecars();
    await _refreshChangedScenes();
    await _refreshChangedTextures();
    await _refreshChangedEnvironments();
  }

  /// Re-reads any changed `.fsceneb` scene asset and patches the live graph in
  /// place via each registration's reload closure. Hashes every asset a scene
  /// depends on (the host `.fsceneb` plus the prefab `.fsceneb`s it is
  /// composed from), so an edit to a referenced prefab also reloads the
  /// scenes built from it.
  Future<void> _refreshChangedScenes() async {
    if (_scenes.isEmpty) return;
    final bundles = <String, AssetSource>{
      for (final r in _scenes)
        for (final key in r.dependencies) key: r.bundle,
    };
    final changedKeys = <String>{};
    for (final entry in bundles.entries) {
      final key = entry.key;
      // A file-backed key probes by stat instead of read+hash, so a huge
      // payload sidecar does not cost seconds per refresh.
      final fingerprint = _fingerprintFor(entry.value, key);
      if (fingerprint != null) {
        if (_sceneHashes[key] == fingerprint) continue; // unchanged
        _sceneHashes[key] = fingerprint;
        changedKeys.add(key);
        continue;
      }
      entry.value.evict(key);
      List<int> bytes;
      try {
        final data = await entry.value.load(key);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        continue; // not available this reload; try again next time
      }
      final hash = _fnv1aBytes(bytes);
      if (_sceneHashes[key] == hash) continue; // unchanged
      _sceneHashes[key] = hash;
      changedKeys.add(key);
    }
    if (changedKeys.isEmpty) return;

    for (final r in _scenes) {
      if (r.root.target == null) continue;
      if (!r.dependencies.any(changedKeys.contains)) continue;
      try {
        await r.onReload();
        debugPrint('flutter_scene: hot-reloaded scene "${r.assetKey}"');
      } catch (e) {
        debugPrint(
          'flutter_scene: scene reload failed for "${r.assetKey}": $e',
        );
      }
    }
  }

  /// Re-reads any changed cooked texture asset and re-uploads it in
  /// place via each registration's reload closure, so materials bound to the
  /// live source pick up the new texture on their next frame.
  Future<void> _refreshChangedTextures() async {
    if (_textures.isEmpty) return;
    for (final r in List.of(_textures)) {
      final resolve = r.resolveAssetKey;
      if (resolve == null || r.source.target == null) continue;
      final String key;
      try {
        key = await resolve();
      } catch (_) {
        continue; // unresolvable this reload; keep the last key
      }
      if (key == r.assetKey) continue;
      r.assetKey = key;
      // Dropping the hash makes the pass below treat the new key as changed.
      _textureHashes.remove(key);
    }
    final bundles = <String, AssetSource>{
      for (final r in _textures) r.assetKey: r.bundle,
    };
    final changedKeys = <String>{};
    for (final entry in bundles.entries) {
      final key = entry.key;
      entry.value.evict(key);
      List<int> bytes;
      try {
        final data = await entry.value.load(key);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        continue; // not available this reload; try again next time
      }
      final hash = _fnv1aBytes(bytes);
      if (_textureHashes[key] == hash) continue; // unchanged
      _textureHashes[key] = hash;
      changedKeys.add(key);
    }
    if (changedKeys.isEmpty) return;

    for (final r in _textures) {
      if (r.source.target == null) continue;
      if (!changedKeys.contains(r.assetKey)) continue;
      try {
        await r.onReload(r.assetKey);
        debugPrint('flutter_scene: hot-reloaded texture "${r.assetKey}"');
      } catch (e) {
        debugPrint(
          'flutter_scene: texture reload failed for "${r.assetKey}": $e',
        );
      }
    }
  }

  /// Re-reads any changed environment image asset and re-runs the load via
  /// each registration's reload closure.
  Future<void> _refreshChangedEnvironments() async {
    if (_environments.isEmpty) return;
    final bundles = <String, AssetSource>{
      for (final r in _environments) r.assetKey: r.bundle,
    };
    final changedKeys = <String>{};
    for (final entry in bundles.entries) {
      final key = entry.key;
      entry.value.evict(key);
      List<int> bytes;
      try {
        final data = await entry.value.load(key);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        continue; // not available this reload; try again next time
      }
      final hash = _fnv1aBytes(bytes);
      if (_environmentHashes[key] == hash) continue; // unchanged
      _environmentHashes[key] = hash;
      changedKeys.add(key);
    }
    if (changedKeys.isEmpty) return;

    // Snapshot: a reload closure that re-runs `Scene.loadEnvironment`
    // re-registers, mutating the live list.
    for (final r in _environments.toList()) {
      if (r.anchor.target == null) continue;
      if (!changedKeys.contains(r.assetKey)) continue;
      try {
        await r.onReload();
        debugPrint('flutter_scene: hot-reloaded environment "${r.assetKey}"');
      } catch (e) {
        debugPrint(
          'flutter_scene: environment reload failed for "${r.assetKey}": $e',
        );
      }
    }
  }

  /// Reloads the GLSL of any changed `.shaderbundle` in place. Done before the
  /// sidecar refresh so a parameter-block change is reflected in the shader's
  /// reflection (which the parameter refresh reads for offsets).
  Future<void> _reinitializeChangedShaderBundles() async {
    final keys = <String>{for (final r in _materials) r.shaderBundleAssetKey};
    for (final key in keys) {
      // Drop the cached bytes so the hot-reloaded bundle is re-read.
      defaultAssetSource.evict(key);
      List<int> bytes;
      try {
        final data = await defaultAssetSource.load(key);
        bytes = data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
      } catch (_) {
        continue; // not available this reload; try again next time
      }
      final hash = _fnv1aBytes(bytes);
      if (_shaderBundleHashes[key] == hash) continue; // unchanged
      _shaderBundleHashes[key] = hash;
      try {
        // Re-fetches the bundle and recompiles its shaders in place (through
        // the engine on native, the WebGL2 shim on web), so the next pipeline
        // build uses the new code. The material's existing Shader objects
        // keep their identity; awaiting orders the pipeline eviction below
        // after the web recompile completes.
        await gpu.reinitializeShaderLibraryAsync(key);
        // The Shader objects kept their identity, so the pipeline cache (keyed
        // by the shader pair) still points at pipelines built from the old
        // code. Evict the affected ones so the next draw rebuilds them.
        final affected = <gpu.Shader>{};
        for (final r in _materials) {
          if (r.shaderBundleAssetKey != key) continue;
          final m = r.material.target;
          if (m != null) affected.add(m.fragmentShader);
        }
        evictPipelinesForShaders(affected);
        debugPrint('flutter_scene: hot-reloaded shader bundle "$key"');
      } catch (e) {
        // The running engine may predate in-place shader reload, or the
        // reloaded source failed to compile; the sidecar refresh below still
        // runs either way.
        debugPrint('flutter_scene: shader bundle reload failed for "$key": $e');
      }
    }
  }

  Future<void> _refreshChangedSidecars() async {
    final bySidecar = <String, List<_MaterialRegistration>>{};
    for (final r in _materials) {
      bySidecar.putIfAbsent(r.sidecarAssetKey, () => []).add(r);
    }

    for (final entry in bySidecar.entries) {
      final key = entry.key;
      // Drop the cached bytes so the hot-reloaded sidecar is re-read.
      defaultAssetSource.evict(key);
      String contents;
      try {
        contents = await defaultAssetSource.loadString(key);
      } catch (_) {
        continue; // not available this reload; try again next time
      }
      final hash = _fnv1a(contents);
      if (_sidecarHashes[key] == hash) continue; // unchanged
      _sidecarHashes[key] = hash;

      final Map<String, Object?> sidecar;
      try {
        sidecar = (jsonDecode(contents) as Map).cast<String, Object?>();
      } catch (_) {
        continue;
      }
      // The build hook leaves this marker when a .fmat failed to compile and
      // the last good shaders were kept; surface it in the console so the
      // silent "nothing changed" reload is explained.
      final compileError = sidecar['#compile_error'];
      if (compileError is String) {
        debugPrint(
          'flutter_scene: a .fmat shader failed to compile; the last good '
          'shaders are still active:\n$compileError',
        );
      }
      for (final r in entry.value) {
        final material = r.material.target;
        if (material == null) continue;
        final meta = (sidecar[r.entryName] as Map?)?.cast<String, Object?>();
        if (meta == null) continue;
        // Reuse the material's existing shader handle: it keeps its identity
        // across a shader reinitialize, so reflection offsets are current.
        try {
          material.updateFromMetadata(material.fragmentShader, meta);
          debugPrint(
            'flutter_scene: hot-reloaded .fmat material "${r.entryName}" '
            '(culling: ${meta['culling']}, blending: ${meta['blending']})',
          );
        } catch (_) {
          // A transient bundle/metadata mismatch mid-reload. Forgetting the
          // sidecar's hash has the next reload read it again.
          _sidecarHashes.remove(key);
        }
      }
    }
  }

  static int? _fingerprintFor(AssetSource bundle, String key) =>
      bundle is FingerprintedAssetBundle ? bundle.fingerprintFor(key) : null;

  static int _fnv1a(String s) => _fnv1aBytes(s.codeUnits);

  static int _fnv1aBytes(List<int> units) {
    var hash = 0x811c9dc5;
    for (final unit in units) {
      hash = (hash ^ unit) & 0xffffffff;
      hash = (hash * 0x01000193) & 0xffffffff;
    }
    return hash;
  }
}

class _RefreshNotifier extends SceneNotifier {
  void notify() => notifyListeners();
}

class _MaterialRegistration {
  _MaterialRegistration(
    this.material,
    this.sidecarAssetKey,
    this.shaderBundleAssetKey,
    this.entryName,
  );

  final WeakReference<HotReloadableFmat> material;
  final String sidecarAssetKey;
  final String shaderBundleAssetKey;
  final String entryName;
}

class _TextureRegistration {
  _TextureRegistration(
    this.source,
    this.assetKey,
    this.bundle,
    this.resolveAssetKey,
    this.onReload,
  );

  final WeakReference<Object> source;
  String assetKey;
  final AssetSource bundle;
  final Future<String> Function()? resolveAssetKey;
  final Future<void> Function(String assetKey) onReload;
}

class _SceneRegistration {
  _SceneRegistration(
    this.root,
    this.assetKey,
    this.dependencies,
    this.bundle,
    this.onReload,
  );

  final WeakReference<Node> root;
  final String assetKey;

  /// The asset keys the scene is composed from (the host plus referenced
  /// prefabs). Shared with the registering loader, which updates it in place
  /// when a reload changes the reference set.
  final Set<String> dependencies;
  final AssetSource bundle;
  final Future<void> Function() onReload;
}

class _EnvironmentRegistration {
  _EnvironmentRegistration(
    this.anchor,
    this.assetKey,
    this.bundle,
    this.onReload,
  );

  final WeakReference<Object> anchor;
  final String assetKey;
  final AssetSource bundle;
  final Future<void> Function() onReload;
}
