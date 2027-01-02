/// Level streaming: loading and unloading lazy prefab subtrees on demand.
///
/// A prefab instance authored with `LoadPolicy.lazy` survives composition and
/// realizes as a lightweight placeholder ([lazyInstanceOf] is set, the node has
/// no content). [loadSubtree] instantiates the prefab under the placeholder
/// when needed; [unloadSubtree] detaches it again. A spatial auto-streamer
/// (load/unload by camera distance) can be built on top of these.
library;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/assets.dart';

import 'package:scene/scene.dart';
import 'package:scene/scene.dart' deferred as prefabs show composeSceneAsync;
import 'package:scene_3d/src/fscene/realize/component_codec.dart';
import 'package:scene_3d/src/fscene/realize/lazy_subtree.dart';
import 'package:scene_3d/src/fscene/realize/realize.dart';
import 'package:scene_3d/src/node.dart';

/// Whether [node] is a lazy prefab placeholder.
bool isLazySubtree(Node node) => lazyInstanceOf(node) != null;

/// Whether [node] is a lazy placeholder whose content is currently loaded.
bool isSubtreeLoaded(Node node) =>
    lazyInstanceOf(node) != null && node.children.isNotEmpty;

// The load in flight for a placeholder, which overlapping calls share.
final Expando<Future<void>> _loading = Expando();

// Counts a placeholder's unloads, so a load that was in flight during one
// drops its result.
final Expando<int> _unloads = Expando();

/// Instantiates a lazy placeholder [node]'s prefab content under it.
///
/// [load] resolves the referenced prefab document (the same loader `loadScene`
/// uses). No-op if [node] is not a lazy placeholder or is already loaded.
///
/// Calls that overlap share one load, the first call's. An [unloadSubtree]
/// while a load is in flight cancels it, and the placeholder stays empty.
Future<void> loadSubtree(
  Node node, {
  required AsyncPrefabLoader load,
  FsceneComponentRegistry? registry,
  AssetSource? bundle,
}) {
  final spec = lazyInstanceOf(node);
  if (spec == null) {
    debugPrint('fscene: loadSubtree on a node that is not a lazy placeholder');
    return Future.value();
  }
  if (node.children.isNotEmpty) return Future.value(); // already loaded
  final inFlight = _loading[node];
  if (inFlight != null) return inFlight;
  late final Future<void> future;
  future = _load(node, spec, load, registry, bundle).whenComplete(() {
    if (identical(_loading[node], future)) _loading[node] = null;
  });
  return _loading[node] = future;
}

Future<void> _load(
  Node node,
  PrefabInstanceSpec spec,
  AsyncPrefabLoader load,
  FsceneComponentRegistry? registry,
  AssetSource? bundle,
) async {
  final unloads = _unloads[node] ?? 0;
  // Expand the instance in isolation at identity. The placeholder already
  // carries the placement, and the
  // realized content inherits the placeholder's frame from its ancestors.
  final host = SceneDocument();
  host.addNode(NodeSpec(id: host.newId(), instance: _eager(spec)), root: true);
  await prefabs.loadLibrary();
  final composed = await prefabs.composeSceneAsync(host, load: load);
  final realized = await realizeSceneAsync(
    composed,
    registry: registry,
    bundle: bundle,
  );
  // Unloaded since, or given content some other way.
  if ((_unloads[node] ?? 0) != unloads || node.children.isNotEmpty) return;
  for (final child in List<Node>.of(realized.children)) {
    realized.remove(child);
    node.add(child);
  }
}

/// Detaches a loaded lazy subtree [node]'s content; it can be loaded again with
/// [loadSubtree]. No-op if [node] is not a lazy placeholder.
void unloadSubtree(Node node) {
  if (lazyInstanceOf(node) == null) {
    debugPrint(
      'fscene: unloadSubtree on a node that is not a lazy placeholder',
    );
    return;
  }
  _unloads[node] = (_unloads[node] ?? 0) + 1;
  _loading[node] = null;
  node.removeAll();
}

// The same instance, but eager, so composeScene expands it.
PrefabInstanceSpec _eager(PrefabInstanceSpec spec) =>
    spec.copyWith(load: LoadPolicy.eager);
