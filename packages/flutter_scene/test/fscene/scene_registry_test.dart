import 'package:flutter_scene_core/src/flutter/asset_bundle_source.dart';
import 'dart:async';
import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:scene/scene.dart';
import 'package:scene_world_3d/src/components/component.dart';
import 'package:scene_world_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_world_3d/src/fscene/stream/stream.dart'
    show unloadSubtree;
import 'package:scene_world_3d/src/hot_reload/hot_reload_coordinator.dart';
import 'package:scene_world_3d/src/importer/scene_registry.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  group('SceneRegistry', () {
    test('isSceneAssetKey matches only .fsceneb DataAsset keys', () {
      expect(
        SceneRegistry.isSceneAssetKey(
          'packages/app/flutter_scene/scene/assets/forest.fsceneb',
        ),
        isTrue,
      );
      expect(SceneRegistry.isSceneAssetKey('assets/forest.fsceneb'), isFalse);
      expect(
        SceneRegistry.isSceneAssetKey('packages/app/flutter_scene/other/x.bin'),
        isFalse,
      );
    });

    test('resolves a scene by source path, ignoring extension', () async {
      final registry = await SceneRegistry.load(
        assetKeys: const [
          'packages/app/flutter_scene/scene/assets/levels/forest.fsceneb',
          'assets/other.txt',
        ],
      );

      const key =
          'packages/app/flutter_scene/scene/assets/levels/forest.fsceneb';
      expect(registry.resolveKey('assets/levels/forest.glb'), key);
      expect(registry.resolveKey('assets/levels/forest.fsceneb'), key);
      expect(registry.resolveKey('assets/levels/forest'), key);
    });

    test('same file name in different directories does not collide', () async {
      final registry = await SceneRegistry.load(
        assetKeys: const [
          'packages/app/flutter_scene/scene/assets/a/forest.fsceneb',
          'packages/app/flutter_scene/scene/assets/b/forest.fsceneb',
        ],
      );
      expect(
        registry.resolveKey('assets/a/forest.glb'),
        'packages/app/flutter_scene/scene/assets/a/forest.fsceneb',
      );
      expect(
        registry.resolveKey('assets/b/forest.glb'),
        'packages/app/flutter_scene/scene/assets/b/forest.fsceneb',
      );
    });

    test('throws when a source path is not found', () async {
      final registry = await SceneRegistry.load(assetKeys: const []);
      expect(
        () => registry.resolveKey('assets/missing.glb'),
        throwsA(isA<StateError>()),
      );
    });

    test('top-level loads scan each asset bundle once', () async {
      clearSceneTemplateCache();
      const key = 'packages/app/flutter_scene/scene/assets/shared.fsceneb';
      final document = SceneDocument()
        ..addNode(NodeSpec(id: const LocalId(9, 1), name: 'root'), root: true);
      final bundle = _BytesAssetBundle({key: writeFsceneb(document)});

      try {
        await loadScene('assets/shared', bundle: bundle.assetSource);
        await loadScene('assets/shared', bundle: bundle.assetSource);

        expect(bundle.manifestLoads, 1);
      } finally {
        clearSceneTemplateCache();
      }
    });

    test(
      'hot reload and clearSceneTemplateCache re-scan the asset manifest',
      () async {
        clearSceneTemplateCache();
        const keyA = 'packages/app/flutter_scene/scene/assets/a.fsceneb';
        const keyB = 'packages/app/flutter_scene/scene/assets/b.fsceneb';
        final docA = SceneDocument()
          ..addNode(NodeSpec(id: const LocalId(1, 1), name: 'a'), root: true);
        final docB = SceneDocument()
          ..addNode(NodeSpec(id: const LocalId(2, 1), name: 'b'), root: true);
        final bundle = _BytesAssetBundle({keyA: writeFsceneb(docA)});

        try {
          final nodeA = await loadScene('assets/a', bundle: bundle.assetSource);
          expect(nodeA.getChildByName('a'), isNotNull);
          expect(bundle.manifestLoads, 1);

          bundle.assets[keyB] = writeFsceneb(docB);
          bundle.clear();
          clearSceneTemplateCache();

          final nodeB = await loadScene('assets/b', bundle: bundle.assetSource);
          expect(nodeB.getChildByName('b'), isNotNull);
          expect(bundle.manifestLoads, 2);
        } finally {
          clearSceneTemplateCache();
        }
      },
    );

    test(
      'requires package disambiguation for duplicate source paths',
      () async {
        final registry = await SceneRegistry.load(
          assetKeys: const [
            'packages/a/flutter_scene/scene/assets/forest.fsceneb',
            'packages/b/flutter_scene/scene/assets/forest.fsceneb',
          ],
        );
        expect(
          () => registry.resolveKey('assets/forest.glb'),
          throwsA(
            isA<StateError>().having(
              (error) => error.message,
              'message',
              contains('Pass package to disambiguate'),
            ),
          ),
        );
        expect(
          registry.resolveKey('assets/forest.glb', package: 'b'),
          'packages/b/flutter_scene/scene/assets/forest.fsceneb',
        );
      },
    );
  });

  group('prefab hot reload', () {
    const hostKey = 'packages/app/flutter_scene/scene/assets/host.fsceneb';
    const prefabKey = 'packages/app/flutter_scene/scene/assets/prefab.fsceneb';

    Uint8List prefabBytes(String detailName) {
      final prefab = SceneDocument();
      final root = prefab.createNode(name: 'prefabRoot', root: true);
      final detail = prefab.createNode(name: detailName);
      root.children.add(detail.id);
      return writeFsceneb(prefab);
    }

    Uint8List hostBytes() {
      final host = SceneDocument();
      host.createNode(name: 'inst', root: true).instance = PrefabInstanceSpec(
        source: const AssetRef('assets/prefab'),
        load: LoadPolicy.eager,
      );
      return writeFsceneb(host);
    }

    test('an edit to a referenced prefab patches the host scene', () async {
      final bundle = _BytesAssetBundle({
        hostKey: hostBytes(),
        prefabKey: prefabBytes('detail'),
      });
      final registry = await SceneRegistry.load(
        assetKeys: const [hostKey, prefabKey],
      );

      var reloads = 0;
      final root = await registry.loadScene(
        'assets/host',
        bundle: bundle.assetSource,
        onReload: (_) => reloads++,
      );
      final inst = root.getChildByName('inst')!;
      expect(root.getChildByName('detail'), isNotNull);

      // Baseline pass so the coordinator has hashes for both assets.
      HotReloadCoordinator.instance.onReassemble();
      await _settle(() => false);
      final baselineReloads = reloads;

      // Edit only the prefab; the host bytes are untouched.
      bundle.assets[prefabKey] = prefabBytes('renamed');
      HotReloadCoordinator.instance.onReassemble();
      await _settle(() => root.getChildByName('renamed') != null);

      expect(root.getChildByName('renamed'), isNotNull);
      expect(root.getChildByName('detail'), isNull);
      // The instance node is host-owned and keeps its identity.
      expect(root.getChildByName('inst'), same(inst));
      // The app callback ran after the patch.
      expect(reloads, greaterThan(baselineReloads));
    });

    test('stable prefab ids patch prefab nodes fine-grained', () async {
      // Authored documents with fixed ids: recomposing after an edit derives
      // the same per-instance ids, so the diff patches the existing live
      // nodes instead of rebuilding the subtree.
      const stableHostKey =
          'packages/app/flutter_scene/scene/assets/stable_host.fsceneb';
      const stablePrefabKey =
          'packages/app/flutter_scene/scene/assets/stable_prefab.fsceneb';

      Uint8List prefabNamed(String detailName) {
        final doc = SceneDocument(
          documentId: DocumentId(Uint8List(16)..[0] = 7),
        );
        doc.addNode(
          NodeSpec(
            id: const LocalId(4, 1),
            name: 'prefabRoot',
            children: [const LocalId(4, 2)],
          ),
          root: true,
        );
        doc.addNode(NodeSpec(id: const LocalId(4, 2), name: detailName));
        return writeFsceneb(doc);
      }

      Uint8List hostDoc() {
        final doc = SceneDocument(
          documentId: DocumentId(Uint8List(16)..[0] = 8),
        );
        doc.addNode(
          NodeSpec(
            id: const LocalId(5, 1),
            name: 'inst',
            instance: PrefabInstanceSpec(
              source: const AssetRef('assets/stable_prefab'),
            ),
          ),
          root: true,
        );
        return writeFsceneb(doc);
      }

      final bundle = _BytesAssetBundle({
        stableHostKey: hostDoc(),
        stablePrefabKey: prefabNamed('detail'),
      });
      final registry = await SceneRegistry.load(
        assetKeys: const [stableHostKey, stablePrefabKey],
      );

      final root = await registry.loadScene(
        'assets/stable_host',
        bundle: bundle.assetSource,
      );
      final detail = root.getChildByName('detail')!;

      bundle.assets[stablePrefabKey] = prefabNamed('renamed');
      HotReloadCoordinator.instance.onReassemble();
      await _settle(() => root.getChildByName('renamed') != null);

      // The same live node was renamed in place rather than replaced.
      expect(root.getChildByName('renamed'), same(detail));
    });
  });

  test('nested prefab references resolve relative to each document', () async {
    const hostKey =
        'packages/app/flutter_scene/scene/assets/levels/host.fsceneb';
    const wrapperKey =
        'packages/app/flutter_scene/scene/assets/levels/parts/wrapper.fsceneb';
    const modelKey =
        'packages/app/flutter_scene/scene/assets/levels/models/model.fsceneb';

    final model = SceneDocument();
    final modelRoot = model.createNode(name: 'modelRoot', root: true);
    final detail = model.createNode(name: 'model');
    modelRoot.children.add(detail.id);
    final wrapper = SceneDocument();
    wrapper.createNode(name: 'wrapper', root: true).instance =
        PrefabInstanceSpec(source: const AssetRef('../models/model.glb'));
    final host = SceneDocument();
    host.createNode(name: 'host', root: true).instance = PrefabInstanceSpec(
      source: const AssetRef('parts/wrapper.fscene'),
    );

    final bundle = _BytesAssetBundle({
      hostKey: writeFsceneb(host),
      wrapperKey: writeFsceneb(wrapper),
      modelKey: writeFsceneb(model),
    });
    final registry = await SceneRegistry.load(
      assetKeys: const [hostKey, wrapperKey, modelKey],
    );

    final root = await registry.loadScene(
      'assets/levels/host.fscene',
      bundle: bundle.assetSource,
    );

    expect(root.getChildByName('model'), isNotNull);
  });

  group('streamed subtrees', () {
    test(
      'loadSubtree streams by source path and hot-reloads in place',
      () async {
        const hostKey =
            'packages/app/flutter_scene/scene/assets/stream_host.fsceneb';
        const prefabKey =
            'packages/app/flutter_scene/scene/assets/stream_prefab.fsceneb';

        Uint8List prefabNamed(String name) {
          final doc = SceneDocument();
          doc.createNode(name: name, root: true);
          return writeFsceneb(doc);
        }

        Uint8List hostDoc() {
          final doc = SceneDocument();
          doc
              .createNode(name: 'spot', root: true)
              .instance = PrefabInstanceSpec(
            source: const AssetRef('assets/stream_prefab'),
            load: LoadPolicy.lazy,
          );
          return writeFsceneb(doc);
        }

        final bundle = _BytesAssetBundle({
          hostKey: hostDoc(),
          prefabKey: prefabNamed('tree'),
        });
        final registry = await SceneRegistry.load(
          assetKeys: const [hostKey, prefabKey],
        );

        final root = await registry.loadScene(
          'assets/stream_host',
          bundle: bundle.assetSource,
        );
        final placeholder = root.getChildByName('spot')!;
        expect(placeholder.children, isEmpty);

        await registry.loadSubtree(placeholder, bundle: bundle.assetSource);
        expect(root.getChildByName('tree'), isNotNull);

        // Editing the streamed prefab re-streams the loaded subtree in place.
        bundle.assets[prefabKey] = prefabNamed('bush');
        HotReloadCoordinator.instance.onReassemble();
        await _settle(() => root.getChildByName('bush') != null);
        expect(root.getChildByName('bush'), isNotNull);
        expect(root.getChildByName('tree'), isNull);

        // An unloaded placeholder is left alone by further edits.
        unloadSubtree(placeholder);
        bundle.assets[prefabKey] = prefabNamed('rock');
        HotReloadCoordinator.instance.onReassemble();
        await _settle(() => false);
        expect(placeholder.children, isEmpty);
      },
    );
  });

  group('scene templates', () {
    test('does not retain a claim when realization throws', () async {
      clearSceneTemplateCache();
      const key = 'packages/app/flutter_scene/scene/assets/throwing.fsceneb';
      final document = SceneDocument();
      document.addNode(
        NodeSpec(
          id: const LocalId(3, 3),
          name: 'throwing-root',
          components: [ComponentSpec('throwing')],
        ),
        root: true,
      );
      final bundle = _BytesAssetBundle({key: writeFsceneb(document)});
      final registry = await SceneRegistry.load(assetKeys: const [key]);
      final codecs = FsceneComponentRegistry()..register(_ThrowingCodec());

      try {
        await expectLater(
          registry.loadScene(
            'assets/throwing',
            bundle: bundle.assetSource,
            registry: codecs,
          ),
          throwsA(isA<StateError>()),
        );

        expect(
          await releaseScene('assets/throwing', bundle: bundle.assetSource),
          isFalse,
        );
        expect(sceneTemplateCacheCount(), 0);
      } finally {
        clearSceneTemplateCache();
      }
    });

    test('a failed load leaves nothing cached for the next one', () async {
      clearSceneTemplateCache();
      const key = 'packages/app/flutter_scene/scene/assets/retry.fsceneb';
      Uint8List named(String name) {
        final doc = SceneDocument();
        doc.addNode(NodeSpec(id: const LocalId(3, 5), name: name), root: true);
        return writeFsceneb(doc);
      }

      final bundle = _BytesAssetBundle({key: named('one')});
      final registry = await SceneRegistry.load(assetKeys: const [key]);

      try {
        final root = await registry.loadScene(
          'assets/retry',
          bundle: bundle.assetSource,
        );
        expect(root.getChildByName('one'), isNotNull);

        // A hot reload replaces the cached template with the freshly re-read
        // one, so a later load of the same scene shares the reloaded
        // resources instead of rebuilding them.
        bundle.assets[key] = named('two');
        HotReloadCoordinator.instance.onReassemble();
        await _settle(() => root.getChildByName('two') != null);
        expect(sceneTemplateCacheCount(), 1);

        // With the cache emptied, a failing read must not cache the failure.
        clearSceneTemplateCache();
        bundle.failLoads = true;
        Object? error;
        try {
          await registry.loadScene('assets/retry', bundle: bundle.assetSource);
        } catch (e) {
          error = e;
        }
        expect(error, isA<StateError>());
        expect(sceneTemplateCacheCount(), 0);

        // The read succeeds again, so the next load retries rather than
        // replaying the cached failure.
        bundle.failLoads = false;
        final fresh = await registry.loadScene(
          'assets/retry',
          bundle: bundle.assetSource,
        );
        expect(fresh.getChildByName('two'), isNotNull);
      } finally {
        clearSceneTemplateCache();
      }
    });

    test('release during another load keeps the shared template', () async {
      clearSceneTemplateCache();
      const key = 'packages/app/flutter_scene/scene/assets/pending.fsceneb';
      final document = SceneDocument();
      document.addNode(
        NodeSpec(id: const LocalId(3, 4), name: 'pending-root'),
        root: true,
      );
      final bundle = _DeferredSceneBundle(key);
      final registry = await SceneRegistry.load(assetKeys: const [key]);

      try {
        final first = registry.loadScene(
          'assets/pending',
          bundle: bundle.assetSource,
        );
        await bundle.waitUntilSceneRead();
        final second = registry.loadScene(
          'assets/pending',
          bundle: bundle.assetSource,
        );

        expect(
          await releaseScene('assets/pending', bundle: bundle.assetSource),
          isFalse,
        );
        bundle.completeScene(writeFsceneb(document));
        await Future.wait([first, second]);

        expect(sceneTemplateCacheCount(), 1);
        expect(
          await releaseScene('assets/pending', bundle: bundle.assetSource),
          isTrue,
        );
      } finally {
        clearSceneTemplateCache();
      }
    });

    test('repeat loads share the cached template', () async {
      const key = 'packages/app/flutter_scene/scene/assets/shared.fsceneb';
      final doc = SceneDocument();
      doc.addNode(NodeSpec(id: const LocalId(3, 1), name: 'thing'), root: true);
      final bundle = _BytesAssetBundle({key: writeFsceneb(doc)});
      final registry = await SceneRegistry.load(assetKeys: const [key]);

      final a = await registry.loadScene(
        'assets/shared',
        bundle: bundle.assetSource,
      );
      final b = await registry.loadScene(
        'assets/shared',
        bundle: bundle.assetSource,
      );

      // Two independent instances of the same scene.
      expect(identical(a, b), isFalse);
      expect(a.getChildByName('thing'), isNotNull);
      expect(b.getChildByName('thing'), isNotNull);
      expect(
        identical(a.getChildByName('thing'), b.getChildByName('thing')),
        isFalse,
      );
      // The asset was read once for the template (composed once) and once
      // by the hot-reload coordinator seeding its content hash.
      expect(bundle.loadCounts[key], lessThanOrEqualTo(2));
    });

    test('hot reload invalidates the cached template', () async {
      const key = 'packages/app/flutter_scene/scene/assets/inval.fsceneb';
      Uint8List named(String name) {
        final doc = SceneDocument();
        doc.addNode(NodeSpec(id: const LocalId(3, 2), name: name), root: true);
        return writeFsceneb(doc);
      }

      final bundle = _BytesAssetBundle({key: named('one')});
      final registry = await SceneRegistry.load(assetKeys: const [key]);

      final root = await registry.loadScene(
        'assets/inval',
        bundle: bundle.assetSource,
      );
      expect(root.getChildByName('one'), isNotNull);

      bundle.assets[key] = named('two');
      HotReloadCoordinator.instance.onReassemble();
      await _settle(() => root.getChildByName('two') != null);
      expect(root.getChildByName('two'), isNotNull); // patched in place

      // A fresh load sees the edited content, not the stale template.
      final fresh = await registry.loadScene(
        'assets/inval',
        bundle: bundle.assetSource,
      );
      expect(fresh.getChildByName('two'), isNotNull);
      expect(fresh.getChildByName('one'), isNull);
    });
  });
}

// Waits for the coordinator's fire-and-forget refresh to settle (or [done] to
// turn true).
Future<void> _settle(bool Function() done) async {
  for (var i = 0; i < 100 && !done(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
}

/// The asset manifest keys: the binary one, and the web's, which wraps the
/// same bytes as a base64 JSON string.
bool _isManifest(String key) =>
    key == 'AssetManifest.bin' || key == 'AssetManifest.bin.json';

ByteData _manifest(String key, Map<String, Object> entries) {
  final bin = const StandardMessageCodec().encodeMessage(entries)!;
  if (key == 'AssetManifest.bin') return bin;
  final json = jsonEncode(
    base64.encode(bin.buffer.asUint8List(bin.offsetInBytes, bin.lengthInBytes)),
  );
  return ByteData.sublistView(utf8.encode(json));
}

final class _BytesAssetBundle extends CachingAssetBundle {
  _BytesAssetBundle(this.assets);

  final Map<String, Uint8List> assets;

  /// Successful [load] calls per key.
  final Map<String, int> loadCounts = {};
  int manifestLoads = 0;

  /// Fails every scene read while set, standing in for a transient asset
  /// read error.
  bool failLoads = false;

  @override
  Future<ByteData> load(String key) async {
    if (_isManifest(key)) {
      manifestLoads++;
      return _manifest(key, {
        for (final asset in assets.keys) asset: <Object>[],
      });
    }
    if (failLoads) throw StateError('Asset read failed: $key');
    final bytes = assets[key];
    if (bytes == null) {
      throw StateError('Missing test asset: $key');
    }
    loadCounts[key] = (loadCounts[key] ?? 0) + 1;
    return ByteData.sublistView(bytes);
  }
}

final class _ThrowingCodec extends ComponentCodec {
  @override
  String get type => 'throwing';

  @override
  Component? realize(ComponentSpec spec, RealizeContext context) {
    throw StateError('intentional realization failure');
  }

  @override
  ComponentSpec? serialize(Component component, SerializeContext context) =>
      null;
}

final class _DeferredSceneBundle extends CachingAssetBundle {
  _DeferredSceneBundle(this.sceneKey);

  final String sceneKey;
  final _sceneRead = Completer<void>();
  final _sceneBytes = Completer<ByteData>();

  Future<void> waitUntilSceneRead() => _sceneRead.future;

  void completeScene(Uint8List bytes) {
    _sceneBytes.complete(ByteData.sublistView(bytes));
  }

  @override
  Future<ByteData> load(String key) async {
    if (_isManifest(key)) return _manifest(key, {sceneKey: <Object>[]});
    if (key != sceneKey) throw StateError('Unknown test asset: $key');
    _sceneRead.complete();
    return _sceneBytes.future;
  }
}
