// Covers lazy-subtree streaming: a LoadPolicy.lazy instance survives
// composition, realizes as a placeholder, and loads/unloads on demand. Uses
// component-less nodes so realization is GPU-free.

import 'package:scene/scene.dart';
import 'package:scene_3d/src/fscene/realize/realize.dart';
import 'package:scene_3d/src/fscene/stream/stream.dart';
import 'package:flutter_test/flutter_test.dart';

// A single-root prefab: 'content' with a 'leaf' child (no components).
SceneDocument _prefab() {
  final doc = SceneDocument();
  final content = doc.createNode(name: 'content', root: true);
  final leaf = doc.createNode(name: 'leaf');
  content.children.add(leaf.id);
  return doc;
}

void main() {
  test('composeScene leaves a lazy instance unexpanded', () {
    final host = SceneDocument();
    host.createNode(name: 'placeholder', root: true).instance =
        PrefabInstanceSpec(source: const AssetRef('p'), load: LoadPolicy.lazy);

    // The lazy instance is the only one, so nothing is resolved or expanded.
    final composed = composeScene(
      host,
      resolve: (_) => throw StateError('a lazy instance must not resolve'),
    );
    expect(composed.node(host.rootNodes.single.id)!.instance, isNotNull);
  });

  test(
    'a lazy instance realizes as a placeholder, then loads and unloads',
    () async {
      final host = SceneDocument();
      final placeholder = host.createNode(name: 'placeholder', root: true);
      placeholder.instance = PrefabInstanceSpec(
        source: const AssetRef('p'),
        load: LoadPolicy.lazy,
      );

      final live = realizeScene(host).getChildByName('placeholder')!;
      expect(isLazySubtree(live), isTrue);
      expect(isSubtreeLoaded(live), isFalse);
      expect(live.children, isEmpty);

      await loadSubtree(live, load: (_) async => _prefab());
      expect(isSubtreeLoaded(live), isTrue);
      expect(live.getChildByName('leaf'), isNotNull);

      unloadSubtree(live);
      expect(live.children, isEmpty);
      expect(isLazySubtree(live), isTrue); // still a placeholder, reloadable
    },
  );

  test('overlapping loads of one placeholder add its content once', () async {
    final host = SceneDocument();
    host.createNode(name: 'placeholder', root: true).instance =
        PrefabInstanceSpec(source: const AssetRef('p'), load: LoadPolicy.lazy);
    final live = realizeScene(host).getChildByName('placeholder')!;

    await Future.wait([
      loadSubtree(live, load: (_) async => _prefab()),
      loadSubtree(live, load: (_) async => _prefab()),
    ]);
    expect(live.children, hasLength(1));

    unloadSubtree(live);
    await loadSubtree(live, load: (_) async => _prefab());
    expect(live.children, hasLength(1));
  });

  test(
    'an unload while a load is in flight leaves the placeholder empty',
    () async {
      final host = SceneDocument();
      host
          .createNode(name: 'placeholder', root: true)
          .instance = PrefabInstanceSpec(
        source: const AssetRef('p'),
        load: LoadPolicy.lazy,
      );
      final live = realizeScene(host).getChildByName('placeholder')!;

      final stale = loadSubtree(live, load: (_) async => _prefab());
      unloadSubtree(live);
      await stale;
      expect(live.children, isEmpty);

      // A load started after the unload is its own, and the stale one ending
      // does not take it down.
      final first = loadSubtree(live, load: (_) async => _prefab());
      unloadSubtree(live);
      final second = loadSubtree(live, load: (_) async => _prefab());
      await Future.wait([first, second]);
      expect(live.children, hasLength(1));
    },
  );

  test(
    'a failed load reaches every waiting caller and can be retried',
    () async {
      final host = SceneDocument();
      host
          .createNode(name: 'placeholder', root: true)
          .instance = PrefabInstanceSpec(
        source: const AssetRef('p'),
        load: LoadPolicy.lazy,
      );
      final live = realizeScene(host).getChildByName('placeholder')!;

      var loads = 0;
      Future<SceneDocument> failing(AssetRef _) async {
        loads++;
        throw StateError('missing');
      }

      final a = loadSubtree(live, load: failing);
      final b = loadSubtree(live, load: failing);
      await expectLater(a, throwsStateError);
      await expectLater(b, throwsStateError);
      expect(loads, 1);
      expect(live.children, isEmpty);

      await loadSubtree(live, load: (_) async => _prefab());
      expect(live.children, hasLength(1));
    },
  );

  test('eager instances still expand alongside a lazy one', () {
    final prefab = SceneDocument();
    prefab.createNode(name: 'eagerContent', root: true);

    final host = SceneDocument();
    host.createNode(name: 'eager', root: true).instance = PrefabInstanceSpec(
      source: const AssetRef('p'),
    );
    host.createNode(name: 'lazy', root: true).instance = PrefabInstanceSpec(
      source: const AssetRef('p'),
      load: LoadPolicy.lazy,
    );

    final composed = composeScene(host, resolve: (_) => prefab);
    // The eager instance expanded (its instance cleared); the lazy one did not
    // (its instance survives for the streaming layer).
    final lazy = composed.nodes.values.firstWhere((n) => n.name == 'lazy');
    final eager = composed.nodes.values.firstWhere((n) => n.name == 'eager');
    expect(lazy.instance, isNotNull);
    expect(eager.instance, isNull);
  });
}
