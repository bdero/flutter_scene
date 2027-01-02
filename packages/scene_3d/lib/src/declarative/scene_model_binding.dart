import 'dart:async' show Completer;
import 'dart:typed_data' show Uint8List;

import 'package:scene_core/src/base/foundation.dart';
import 'package:scene_core/src/base/host.dart' show sceneHost;
import 'package:scene_core/src/base/listenable.dart';

import 'package:scene_3d/src/animation.dart' show AnimationClip;
import 'package:scene_3d/src/components/materials_variants_component.dart';
import 'package:scene_3d/src/hot_reload/hot_reload_coordinator.dart';
import 'package:scene_3d/src/load_control.dart';
import 'package:scene_3d/src/node.dart';
import 'package:scene_3d/src/resource_group.dart';

/// Describes where a declarative model loads its model bytes from.
///
/// The element diffs sources by
/// [cacheKey], so rebuilding with an equal-keyed source does not reload.
/// Built-in sources are [AssetModelSource] and [MemoryModelSource]; apps
/// with custom transports (network, local cache) subclass this or download
/// bytes themselves and wrap them in a [MemoryModelSource].
/// {@category Widgets}
abstract class SceneModelSource {
  const SceneModelSource();

  /// Identifies the model. A rebuild whose source has the same key keeps the
  /// loaded model; a different key discards it and loads the new source.
  String get cacheKey;

  /// Loads the model's `.glb` bytes.
  Future<Uint8List> load();

  /// Loads and imports the model, producing the shared template node tree.
  ///
  /// The default imports [load]'s bytes as a `.glb`. Override to import
  /// through another pipeline (or, in tests, to produce a hand-built tree
  /// with no GPU).
  ///
  /// A model element calls this inside `runWithLoadControl`, so the
  /// engine's loaders stop when the last element showing the model goes
  /// away, and report progress, with nothing passed here. A source doing
  /// work of its own, a download say, reads [LoadCancelToken.current] to
  /// stop it too.
  Future<Node> createNode() async => Node.fromGlbBytes(await load());
}

/// Loads a `.glb` model through the host's assets: the asset bundle in a
/// Flutter app, a URL under the asset base on a web page.
/// {@category Widgets}
class AssetModelSource extends SceneModelSource {
  const AssetModelSource(this.assetPath);

  /// The asset key of the `.glb`.
  final String assetPath;

  @override
  String get cacheKey => 'asset:$assetPath';

  @override
  Future<Uint8List> load() async {
    final data = await sceneHost.assets.load(assetPath);
    return data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
  }
}

/// Wraps already-loaded `.glb` bytes, for models fetched by the app (a
/// network download, a local cache, generated content).
///
/// [key] must uniquely identify the bytes; the element reloads when the key
/// changes, not when the buffer instance does. The buffer stays referenced
/// while the element is mounted, since an unmount/remount cycle re-imports
/// from it after the shared template is evicted.
/// {@category Widgets}
class MemoryModelSource extends SceneModelSource {
  const MemoryModelSource(this.bytes, {required this.key});

  /// The `.glb` file contents.
  final Uint8List bytes;

  /// Uniquely identifies [bytes] for diffing.
  final String key;

  @override
  String get cacheKey => 'memory:$key';

  @override
  Future<Uint8List> load() async => bytes;
}

/// Declares the playback state of one of a declarative model's imported
/// animations.
///
/// An immutable value: rebuild with different values and the element applies
/// the differences to the underlying [AnimationClip] as plain property
/// writes, so [weight] and [speed] can be driven by ordinary Flutter
/// animations (a `TweenAnimationBuilder` cross-fading two clips' weights,
/// for example). Clips for the same [name] persist across rebuilds; a spec
/// that disappears from the model's animations stops its clip.
///
/// A one-shot spec ([loop] false) whose [playing] flips from false to true
/// restarts from the beginning; a looping spec resumes.
/// {@category Widgets}
@immutable
class SceneAnimationSpec {
  const SceneAnimationSpec(
    this.name, {
    this.playing = true,
    this.loop = true,
    this.weight = 1.0,
    this.speed = 1.0,
  });

  /// The imported animation's name.
  final String name;

  /// Whether the clip advances. Pausing keeps the current playback time.
  final bool playing;

  /// Whether the clip wraps at the end instead of pausing.
  final bool loop;

  /// Blend weight in `[0, 1]`; clips driving the same node property are
  /// weight-blended and normalized by the engine when their sum exceeds one.
  final double weight;

  /// Playback rate multiplier (negative plays in reverse).
  final double speed;

  @override
  bool operator ==(Object other) =>
      other is SceneAnimationSpec &&
      other.name == name &&
      other.playing == playing &&
      other.loop == loop &&
      other.weight == weight &&
      other.speed == speed;

  @override
  int get hashCode => Object.hash(name, playing, loop, weight, speed);
}

/// Applies [SceneAnimationSpec]s to a model root's animation clips: creates
/// clips lazily by name, diffs spec fields onto them, and stops clips whose
/// specs disappear. Kept separate from the element so it is testable without
/// a GPU import.
@internal
class SceneAnimationBinder {
  final Map<String, AnimationClip> _clips = {};
  final Set<String> _warnedUnknown = {};
  Map<String, SceneAnimationSpec> _applied = const {};
  Node? _modelRoot;

  /// The clips created so far, keyed by animation name.
  Map<String, AnimationClip> get clips => Map.unmodifiable(_clips);

  /// Targets [modelRoot] (or null to unbind), clearing all clip state.
  void bind(Node? modelRoot) {
    _modelRoot = modelRoot;
    _clips.clear();
    _warnedUnknown.clear();
    _applied = const {};
  }

  /// Diffs [specs] against the previously applied set.
  void apply(List<SceneAnimationSpec> specs) {
    final root = _modelRoot;
    if (root == null) return;
    final wanted = {for (final spec in specs) spec.name};
    for (final entry in _clips.entries) {
      if (!wanted.contains(entry.key)) {
        // Stopping is not enough: the player blends every registered clip
        // regardless of playing, so a lingering clip would keep posing the
        // model at its first frame and dilute the remaining weights.
        entry.value.stop();
        root.removeAnimationClip(entry.value);
      }
    }
    _clips.removeWhere((name, _) => !wanted.contains(name));
    for (final spec in specs) {
      var clip = _clips[spec.name];
      if (clip == null) {
        final animation = root.findAnimationByName(spec.name);
        if (animation == null) {
          if (_warnedUnknown.add(spec.name)) {
            debugPrint(
              'Scene model: unknown animation "${spec.name}" (available: '
              '${root.parsedAnimations.map((a) => a.name).toList()}).',
            );
          }
          continue;
        }
        clip = root.createAnimationClip(animation);
        _clips[spec.name] = clip;
      }
      final previous = _applied[spec.name];
      clip.loop = spec.loop;
      clip.weight = spec.weight;
      clip.playbackTimeScale = spec.speed;
      if (spec.playing) {
        // A one-shot re-triggered after finishing (or after an explicit
        // pause) restarts; a looping clip just resumes.
        final restarted = previous != null && !previous.playing;
        if (restarted && !spec.loop) {
          clip.replay();
        } else {
          clip.play();
        }
      } else {
        clip.pause();
      }
    }
    _applied = {for (final spec in specs) spec.name: spec};
  }
}

/// Ties a declarative model's load into an enclosing view's reveal gate (the
/// `loading`/`warmUp` machinery): [register] arms a completer against the
/// gate group once, and [settle] resolves it, so a gated view stays
/// on its loading widget until declarative models are mounted.
///
/// [settle] only completes the gate when called for the generation that is
/// still current. Without that check, a load whose source changed while it
/// was still in flight could have its stale, superseded attempt complete
/// the gate in a `finally` block after the fact, revealing (or warming up)
/// the view before the replacement load that the element actually settled on
/// has finished. [forceSettle] (used on dispose, where no later generation
/// will ever run) completes it unconditionally.
///
/// Kept separate from the element so this generation-safety invariant is
/// testable without a GPU-backed scene.
@internal
class SceneModelLoadGate {
  Completer<void>? _completer;
  bool _armed = false;

  /// Arms the gate against [group] the first time this is called; later
  /// calls no-op, matching the once-only "first load" gate contract. A null
  /// [group] (no enclosing gated view) also no-ops. [alreadySettled] marks
  /// the gate complete immediately, for a load that resolved before the
  /// gate was armed (a warm cache).
  void register(ResourceGroup? group, {required bool alreadySettled}) {
    if (_armed) return;
    _armed = true;
    if (group == null) return;
    final completer = Completer<void>();
    _completer = completer;
    if (alreadySettled) completer.complete();
    group.add(completer.future);
  }

  /// Completes the gate if [generation] is still [currentGeneration];
  /// otherwise a stale generation's completion is silently dropped.
  void settle(int generation, int currentGeneration) {
    if (generation != currentGeneration) return;
    forceSettle();
  }

  /// Completes the gate unconditionally (idempotent).
  void forceSettle() {
    final completer = _completer;
    if (completer != null && !completer.isCompleted) {
      completer.complete();
    }
  }
}

/// A refcounted template per [SceneModelSource.cacheKey]: bytes are loaded
/// and imported once, and each model element mounts a [Node.clone]
/// of the shared template (geometry, textures, and materials stay shared;
/// primitives, skins, and the variants component are per instance). The
/// entry is evicted when the last user releases it.
///
/// [acquire] returns a lease tied to the specific entry it incremented, not
/// just the cache key: after a hot-reload evict + reacquire, an older lease
/// and the current entry can share a cache key while being different
/// objects, and a release must not decrement (or evict) whichever entry a
/// later acquire happened to install under that key.
class _ModelTemplateCache {
  static final Map<String, _ModelTemplateEntry> _entries = {};

  static _ModelTemplateLease acquire(SceneModelSource source) {
    final cacheKey = source.cacheKey;
    final entry = _entries.putIfAbsent(cacheKey, () {
      final newEntry = _ModelTemplateEntry();
      newEntry.template = _import(source, cacheKey, newEntry);
      return newEntry;
    });
    entry.refCount++;
    return _ModelTemplateLease._(entry, cacheKey);
  }

  static Future<Node> _import(
    SceneModelSource source,
    String cacheKey,
    _ModelTemplateEntry entry,
  ) async {
    try {
      return await runWithLoadControl(
        source.createNode,
        cancelToken: entry.cancelToken,
        onProgress: (progress) => entry.progress.value = progress,
      );
    } catch (_) {
      // Evict so a later mount retries instead of caching the failure. Only
      // if this entry is still the one installed for the key: a hot reload
      // may have already evicted and reacquired it, and that replacement
      // must not be torn down by this stale import's failure.
      if (identical(_entries[cacheKey], entry)) {
        _entries.remove(cacheKey);
      }
      rethrow;
    }
  }

  /// Drops the entry for [cacheKey] so the next acquire re-imports. Live
  /// holders keep their clones; their later releases become no-ops.
  static void evict(String cacheKey) => _entries.remove(cacheKey);

  // TODO(model-cache-keepalive): eviction is immediate at refcount zero, so
  // an unmount/remount cycle (a list scrolling a model off and back)
  // re-imports from scratch; add a small keep-alive or unify with the
  // SceneRegistry template cache.
  static void release(_ModelTemplateLease lease) {
    // A lease given up while its import ran is released at once, and again
    // when the import's future settles.
    if (lease._released) return;
    lease._released = true;
    final entry = lease._entry;
    entry.refCount--;
    if (entry.refCount > 0) return;
    // Nobody is left to show it, so an import still running stops. One that
    // already finished ignores the cancel.
    entry.cancelToken.cancel();
    if (identical(_entries[lease._cacheKey], entry)) {
      _entries.remove(lease._cacheKey);
    }
  }
}

/// An [_ModelTemplateCache.acquire] handle bound to the entry it
/// incremented, so [_ModelTemplateCache.release] always affects that same
/// entry even if the cache has since evicted and reacquired a different one
/// under the same cache key.
class _ModelTemplateLease {
  _ModelTemplateLease._(this._entry, this._cacheKey);
  final _ModelTemplateEntry _entry;
  final String _cacheKey;
  bool _released = false;
  Future<Node> get template => _entry.template;
  SceneValueListenable<LoadProgress?> get progress => _entry.progress;
}

class _ModelTemplateEntry {
  late final Future<Node> template;
  int refCount = 0;

  // Cancelled when the last lease is released.
  final LoadCancelToken cancelToken = LoadCancelToken();

  // The import's latest report, shared by every element waiting on it.
  final SceneValueNotifier<LoadProgress?> progress = SceneValueNotifier(null);
}

/// What a declarative model element declares about its model.
/// {@category Widgets}
@immutable
final class SceneModelProps {
  /// Declares a model loaded from [source].
  const SceneModelProps({
    required this.source,
    this.variant,
    this.animations = const [],
    this.onLoaded,
    this.onProgress,
  });

  /// Where the model bytes come from. Diffed by [SceneModelSource.cacheKey].
  final SceneModelSource source;

  /// The `KHR_materials_variants` variant to select, or null for the
  /// model's default materials. Unknown names log a warning and keep the
  /// defaults.
  final String? variant;

  /// The animations to play, declared by name. See [SceneAnimationSpec].
  final List<SceneAnimationSpec> animations;

  /// Called with the imported model root after it mounts.
  final void Function(Node modelRoot)? onLoaded;

  /// Called as the model loads, with the stage it is in and how far along
  /// it is. Elements showing the same model share one load and hear the
  /// same reports.
  final LoadProgressCallback? onProgress;
}

/// The retained half of a declarative model element, with no UI framework.
///
/// Loads the model a [SceneModelProps] names, mounts a clone of the shared
/// template under [node], and applies the declared variant and animations.
/// Equal-keyed sources load and import once: each binding mounts its own
/// clone (geometry, textures, and materials stay shared on the GPU), and
/// the template is evicted when the last binding using it is disposed.
///
/// An element forwards [update] when it is created and whenever it is
/// rebuilt, [registerLoadGate] from its build, and [dispose] when it is
/// gone. [onChanged] asks the element to rebuild, since [isLoading] or
/// [error] moved.
/// {@category Widgets}
class SceneModelBinding {
  /// Mounts loaded content under [node], the wrapper the element's node
  /// binding owns.
  SceneModelBinding({required this.node, required this.onChanged});

  /// The wrapper node the imported content mounts under.
  final Node node;

  /// Called when [isLoading] or [error] changes, while not disposed.
  final void Function() onChanged;

  SceneModelProps? _props;
  Node? _modelRoot;
  Object? _loadError;
  int _loadGeneration = 0;
  _ModelTemplateLease? _heldTemplateLease;
  _ModelTemplateLease? _pendingTemplateLease;
  bool _warnedUnknownVariant = false;
  bool _disposed = false;
  final SceneAnimationBinder _animations = SceneAnimationBinder();
  final SceneModelLoadGate _loadGate = SceneModelLoadGate();

  /// The mounted model content, or null until a load completes.
  Node? get modelRoot => _modelRoot;

  /// What the last load failed with, or null.
  Object? get error => _loadError;

  /// Whether a load is in flight, the time to show a placeholder.
  bool get isLoading => _modelRoot == null && _loadError == null;

  /// Applies what changed between the last props and [props], starting a
  /// load when the source's cache key is new.
  void update(SceneModelProps props) {
    final old = _props;
    _props = props;
    if (old == null) {
      _load();
      return;
    }
    if (props.source.cacheKey != old.source.cacheKey) {
      _resetModel();
      onChanged();
      _load();
      return;
    }
    if (props.variant != old.variant) {
      _warnedUnknownVariant = false;
      _applyVariant();
    }
    if (!listEquals(props.animations, old.animations)) {
      _animations.apply(props.animations);
    }
  }

  /// Ties this model's first load into a view's reveal gate, so a gated
  /// view stays on its loading state until the model is mounted. Later
  /// calls do nothing, and so does a null [group].
  void registerLoadGate(ResourceGroup? group) {
    // An already settled load (a warm cache) registers a completed future,
    // so the gate never waits on it.
    _loadGate.register(
      group,
      alreadySettled: _modelRoot != null || _loadError != null,
    );
  }

  Future<void> _load() async {
    final generation = ++_loadGeneration;
    final props = _props!;
    final source = props.source;
    final lease = _ModelTemplateCache.acquire(source);
    void reportProgress() {
      final progress = lease.progress.value;
      if (progress == null || generation != _loadGeneration) return;
      _props!.onProgress?.call(progress);
    }

    lease.progress.addListener(reportProgress);
    // An import already under way has reported before this binding listened.
    reportProgress();
    _pendingTemplateLease = lease;
    try {
      final template = await lease.template;
      if (identical(_pendingTemplateLease, lease)) _pendingTemplateLease = null;
      if (_disposed || generation != _loadGeneration) {
        _ModelTemplateCache.release(lease);
        return;
      }
      // Each binding mounts its own clone of the shared template; heavy GPU
      // resources stay shared, primitives/skins are per instance, and
      // components come along through Component.cloneFor plus the variants
      // rebind.
      final modelRoot = template.clone();
      MaterialsVariantsComponent.rebindClone(template, modelRoot);
      node.add(modelRoot);
      _heldTemplateLease = lease;
      _modelRoot = modelRoot;
      _loadError = null;
      onChanged();
      _applyVariant();
      _animations.bind(modelRoot);
      _animations.apply(_props!.animations);
      _registerHotReload(source, modelRoot);
      _props!.onLoaded?.call(modelRoot);
    } catch (e) {
      // A throw before the handoff to _heldTemplateLease means nothing else
      // will ever release this lease (_import's evict only removes the
      // entry, never this refcount). A throw after the handoff (post-mount
      // work like an onLoaded callback) lands here too, and there dispose
      // releases the held lease, so releasing again would double-count a
      // shared entry.
      if (identical(_pendingTemplateLease, lease)) _pendingTemplateLease = null;
      if (!identical(_heldTemplateLease, lease)) {
        _ModelTemplateCache.release(lease);
      }
      // A cancelled load is one this binding gave up on, not a failure.
      if (_disposed || generation != _loadGeneration) {
        return;
      }
      _loadError = e;
      onChanged();
    } finally {
      lease.progress.removeListener(reportProgress);
      // Only the generation that is still current settles the once-only
      // gate: a stale generation finishing after a source change (or
      // dispose, which bumps the generation itself) must not complete the
      // gate on the current generation's behalf and reveal the view early.
      _loadGate.settle(generation, _loadGeneration);
    }
  }

  // Asset-sourced models participate in asset hot reload: when the .glb's
  // bytes change, the shared template is evicted and this instance reloads
  // in place. Debug only (the coordinator no-ops otherwise). The closure
  // holds this binding weakly so a dead element cannot pin itself (the
  // registration itself is dropped once the model root is collected).
  void _registerHotReload(SceneModelSource source, Node modelRoot) {
    if (source is! AssetModelSource) return;
    final weakBinding = WeakReference<SceneModelBinding>(this);
    HotReloadCoordinator.instance.registerScene(
      modelRoot,
      assetKey: source.assetPath,
      onReload: () async {
        _ModelTemplateCache.evict(source.cacheKey);
        final binding = weakBinding.target;
        if (binding == null || binding._disposed) return;
        binding._resetModel();
        binding.onChanged();
        await binding._load();
      },
    );
  }

  void _releaseTemplate() {
    final held = _heldTemplateLease;
    if (held != null) {
      _ModelTemplateCache.release(held);
      _heldTemplateLease = null;
    }
    // A load still running is given up now, not when it finishes, so an
    // import nobody else waits on stops.
    final pending = _pendingTemplateLease;
    if (pending != null) {
      _ModelTemplateCache.release(pending);
      _pendingTemplateLease = null;
    }
  }

  void _resetModel() {
    _loadGeneration++;
    final modelRoot = _modelRoot;
    if (modelRoot != null) {
      node.remove(modelRoot);
    }
    _releaseTemplate();
    _animations.bind(null);
    _modelRoot = null;
    _loadError = null;
  }

  void _applyVariant() {
    final modelRoot = _modelRoot;
    if (modelRoot == null) return;
    final variant = _props!.variant;
    for (final component in MaterialsVariantsComponent.allOf(modelRoot)) {
      if (variant != null && !component.variants.contains(variant)) {
        if (!_warnedUnknownVariant) {
          _warnedUnknownVariant = true;
          debugPrint(
            'Scene model: unknown material variant "$variant" '
            '(available: ${component.variants}); keeping defaults.',
          );
        }
        component.select(null);
        continue;
      }
      component.select(variant);
    }
  }

  /// Unmounts the model and releases its share of the template.
  void dispose() {
    _disposed = true;
    _resetModel();
    // Unconditional: disposal means no later generation will ever run to
    // settle the gate itself, so it must complete now regardless of which
    // generation was in flight.
    _loadGate.forceSettle();
  }

  /// Clears the shared model template cache (tests only).
  @visibleForTesting
  static void debugClearTemplateCache() => _ModelTemplateCache._entries.clear();

  /// Evicts the shared template for [cacheKey], as a hot reload would,
  /// without going through the asset hot-reload machinery (tests only).
  /// Live holders keep their clones; a later acquire under the same key
  /// installs a new entry alongside them.
  @visibleForTesting
  static void debugEvictTemplate(String cacheKey) =>
      _ModelTemplateCache.evict(cacheKey);
}
