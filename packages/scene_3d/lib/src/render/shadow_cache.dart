import 'dart:math' as math;
import 'dart:typed_data';

import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';

import 'package:scene_3d/src/components/point_light_component.dart';
import 'package:scene_3d/src/components/spot_light_component.dart';
import 'package:scene_3d/src/light.dart';
import 'package:scene_3d/src/clipping.dart' show clipInUse;
import 'package:scene_3d/src/render/clip_state.dart';
import 'package:scene_3d/src/render/point_shadow.dart'
    show PointShadowFrame, kMaxPointShadows, kPointShadowTilesPerLight;
import 'package:scene_3d/src/render/render_scene.dart' show RenderItem;
import 'package:scene_3d/src/render/shadow_encoder.dart'
    show materialCastsDepthShadow;
import 'package:scene_3d/src/render/spot_shadow.dart'
    show SpotShadowFrame, kMaxSpotShadows;

void _releaseTexture(gpu.Texture? texture) {
  if (texture != null) {
    gpu.gpuHost.releaseTexture(texture);
  }
}

/// One cascade's cached static-caster shadow tile: the persistent texture the
/// static geometry was rendered into, the light-space matrix it was rendered
/// with, and the coverage it was fit to.
class ShadowCascadeCacheEntry {
  /// The persistent tile texture, allocated lazily by the shadow pass on the
  /// entry's first refresh (kept out of [DirectionalShadowCache.plan] so the
  /// planning logic stays GPU-free).
  gpu.Texture? tile;

  /// World -> light-clip matrix the tile's content was rendered with. Every
  /// consumer (dynamic casters, the lit shader, custom passes) samples through
  /// this matrix, not the frame's ideal one, so the cached content stays
  /// correct while it is reused.
  final Matrix4 matrix = Matrix4.zero();

  /// The ideal bounding-sphere the slack box was built around.
  final Vector3 center = Vector3.zero();
  double radius = 0.0;

  /// Side length of the slack-enlarged orthographic box in world units.
  double boxSize = 0.0;

  /// The static-content signature the tile was rendered with; a mismatch
  /// marks the tile stale (refreshed amortized).
  int renderedSignature = 0;

  /// The normalized light direction the tile was rendered with; a mismatch
  /// marks the tile stale (refreshed amortized).
  final Vector3 direction = Vector3.zero();

  /// Whether the tile has ever been rendered with the current parameters.
  bool hasContent = false;

  /// The plan that last rendered the tile, counted by its cache.
  int renderedPlan = 0;
}

/// A static tile the shadow pass must (re)render this frame.
class ShadowTileRefresh {
  ShadowTileRefresh(this.cascadeIndex, this.entry);

  final int cascadeIndex;
  final ShadowCascadeCacheEntry entry;
}

/// One frame's cached-shadow decisions: the cascades every consumer samples
/// with (cached matrices, this frame's split distances) and the tiles to
/// re-render.
class ShadowCachePlan {
  ShadowCachePlan(this.cascades, this.refreshes, this.entries, this.cache);

  /// Effective cascades. Matrices and box sizes describe the cached tiles;
  /// split distances are the frame's ideal ones (they only select which
  /// cascade a fragment samples).
  final List<ShadowCascade> cascades;

  /// Tiles to render static casters into this frame, in cascade order.
  final List<ShadowTileRefresh> refreshes;

  /// All cache entries, indexed by cascade.
  final List<ShadowCascadeCacheEntry> entries;

  /// The cache that made this plan (owns the shared tile depth).
  final DirectionalShadowCache cache;
}

/// Cross-frame cache for the directional light's cascaded shadow tiles.
///
/// Static casters ([RenderItem.shadowStatic]) render into persistent per
/// cascade tiles that are reused while they still cover the view; the shadow
/// pass composites them into each frame's atlas and draws only the dynamic
/// casters on top. Tiles are fit with [slackFactor] extra radius so the
/// camera can move and turn inside the slack before a cascade must
/// re-render. Stale tiles (a static caster appeared or vanished, or the light
/// turned by up to [maxDirectionLagDegrees]) refresh at most
/// [maxAmortizedRefreshes] per frame, the tile that has waited longest first
/// and the nearest of those, so streaming worlds and a moving sun never pay
/// for every cascade at once and no cascade is passed over while the sun keeps
/// moving. A stale tile keeps sampling through the matrix it was rendered with
/// until it refreshes.
class DirectionalShadowCache {
  /// How much larger than the ideal bounding sphere each tile is rendered.
  /// Costs ~13% effective resolution; buys re-render-free camera movement
  /// within the slack.
  // TODO(directional-shadow-cache-scrolling): scroll cached cascades with the
  // camera, rendering only the exposed edge, instead of a fixed slack.
  static const double slackFactor = 1.15;

  /// Upper bound on stale-but-usable tile refreshes per frame.
  static const int maxAmortizedRefreshes = 1;

  /// How far the light may turn from a tile's direction before that tile
  /// re-renders immediately instead of amortized.
  static const double maxDirectionLagDegrees = 5.0;

  static final double _minDirectionLagCos = math.cos(
    maxDirectionLagDegrees * math.pi / 180.0,
  );

  final List<ShadowCascadeCacheEntry> _entries = [];
  int _resolution = 0;
  ShadowCasterFaces _casterFaces = ShadowCasterFaces.front;
  int _casterChannelMask = 0xFF;
  int _renderedShadowRevision = -1;
  ShadowRefreshMode _refreshMode = ShadowRefreshMode.everyFrame;
  int _plans = 0;

  /// The depth attachment every tile refresh renders with, allocated lazily by
  /// the shadow pass and dropped with the tiles on a resolution change.
  ///
  /// Backends cache a framebuffer per color texture (flutter/flutter#192538),
  /// so a tile must keep the depth it was first rendered with for as long as
  /// it lives. A pooled depth rotates and is freed on resize or memory
  /// pressure, leaving the cached framebuffer attached to a released texture.
  gpu.Texture? tileDepth;

  /// Releases all persistent tile textures and resets cached state.
  void dispose() {
    for (final entry in _entries) {
      _releaseTexture(entry.tile);
      entry.tile = null;
      entry.hasContent = false;
    }
    _entries.clear();
    _releaseTexture(tileDepth);
    tileDepth = null;
    _resolution = 0;
  }

  /// Decides which tiles to re-render for this frame's [idealCascades] and
  /// returns the effective cascades to sample with.
  ///
  /// [staticSignature] fingerprints the static caster set; any change marks
  /// every tile stale, as does a small turn of [lightDirection]. A larger turn
  /// or a change to the shadow parameters re-renders every tile this frame,
  /// keeping the tile textures unless the resolution changed.
  ShadowCachePlan plan({
    required DirectionalLight light,
    required Vector3 lightDirection,
    required List<ShadowCascade> idealCascades,
    required int staticSignature,
    int? tileResolution,
  }) {
    final resolution = tileResolution ?? light.shadowMapResolution;
    final dir = lightDirection.normalized();
    final onDemand = light.shadowRefreshMode == ShadowRefreshMode.onDemand;
    final revisionChanged =
        onDemand && light.shadowRevision != _renderedShadowRevision;
    final paramsChanged =
        resolution != _resolution ||
        light.shadowCasterFaces != _casterFaces ||
        light.shadowCasterChannelMask != _casterChannelMask ||
        light.shadowRefreshMode != _refreshMode ||
        revisionChanged ||
        _entries.length != idealCascades.length;
    if (paramsChanged) {
      if (resolution != _resolution) {
        for (final entry in _entries) {
          _releaseTexture(entry.tile);
          entry.tile = null;
        }
        _releaseTexture(tileDepth);
        tileDepth = null;
      }
      // Kept entries keep their tile textures, which still pair with
      // [tileDepth].
      if (_entries.length > idealCascades.length) {
        for (var i = idealCascades.length; i < _entries.length; i++) {
          _releaseTexture(_entries[i].tile);
          _entries[i].tile = null;
        }
        _entries.length = idealCascades.length;
      }
      for (final entry in _entries) {
        entry.hasContent = false;
      }
      while (_entries.length < idealCascades.length) {
        _entries.add(ShadowCascadeCacheEntry());
      }
      _resolution = resolution;
      _casterFaces = light.shadowCasterFaces;
      _casterChannelMask = light.shadowCasterChannelMask;
      _refreshMode = light.shadowRefreshMode;
      _renderedShadowRevision = light.shadowRevision;
    }

    _plans++;
    final count = idealCascades.length;
    final refresh = List<bool>.filled(count, false);
    final waiting = <int>[];
    for (var i = 0; i < count; i++) {
      final ideal = idealCascades[i];
      final entry = _entries[i];
      final center = ideal.center ?? Vector3.zero();
      // When refresh mode is onDemand, keep rendered tiles and cascade coverage
      // frozen until invalidateShadow() bumps shadowRevision, light direction
      // changes, or shadow parameters change.
      final directionCos = entry.direction.dot(dir);
      final directionUnchanged =
          directionCos >= _minDirectionLagCos &&
          entry.direction.distanceToSquared(dir) <= 1e-10;
      final fits = onDemand
          ? (entry.hasContent && directionUnchanged)
          : (entry.hasContent &&
                directionCos >= _minDirectionLagCos &&
                (ideal.radius - entry.radius).abs() <= entry.radius * 1e-3 &&
                (center - entry.center).length <=
                    entry.radius * (slackFactor - 1.0));
      final stale =
          !onDemand &&
          (entry.renderedSignature != staticSignature ||
              entry.direction.distanceToSquared(dir) > 1e-10);
      // Unusable (first render, coverage drift, a large turn, or a parameter
      // change) must render this frame or the cascade has no shadows.
      if (!fits) {
        refresh[i] = true;
      } else if (stale) {
        waiting.add(i);
      }
    }
    // Usable but stale tiles take turns, so a light that turns every frame
    // reaches the far cascades too. Among tiles of one age the nearest wins.
    waiting.sort((a, b) {
      final age = _entries[a].renderedPlan.compareTo(_entries[b].renderedPlan);
      return age != 0 ? age : a.compareTo(b);
    });
    for (final i in waiting.take(maxAmortizedRefreshes)) {
      refresh[i] = true;
    }

    final refreshes = <ShadowTileRefresh>[];
    final effective = <ShadowCascade>[];
    for (var i = 0; i < count; i++) {
      final ideal = idealCascades[i];
      final entry = _entries[i];
      if (refresh[i]) {
        final center = ideal.center ?? Vector3.zero();
        entry.center.setFrom(center);
        entry.radius = ideal.radius;
        entry.boxSize = ideal.radius * slackFactor * 2.0;
        entry.matrix.setFrom(
          light.cascadeLightSpaceMatrix(
            dir,
            center,
            ideal.radius * slackFactor,
          ),
        );
        entry.renderedSignature = staticSignature;
        entry.direction.setFrom(dir);
        entry.hasContent = true;
        entry.renderedPlan = _plans;
        refreshes.add(ShadowTileRefresh(i, entry));
      }
      effective.add(
        ShadowCascade(
          lightSpaceMatrix: entry.matrix,
          splitDistance: ideal.splitDistance,
          boxSize: entry.boxSize,
          center: entry.center,
          radius: entry.radius,
        ),
      );
    }
    return ShadowCachePlan(
      effective,
      refreshes,
      List<ShadowCascadeCacheEntry>.of(_entries, growable: false),
      this,
    );
  }
}

int _floatHash(double value) => (value == 0.0 ? 0.0 : value).hashCode;

/// Computes the canonical static shadow-caster fingerprint for [item].
///
/// Shared by `Scene` (global static shadow signature) and [SpotShadowCache]
/// (per-channel/per-cone static isolation) so both hash static casters
/// identically.
int hashStaticShadowItem(RenderItem item) {
  final t = item.worldTransform.storage;
  var h = identityHashCode(item.geometry);
  h = 0x3fffffff & (h * 31 + identityHashCode(item.instanceTransforms));
  h = 0x3fffffff & (h * 31 + item.instanceRevision);
  h = 0x3fffffff & (h * 31 + (item.instanceTransforms?.length ?? 0));
  // The skin, not its joint texture, which rotates through a ring every frame.
  h = 0x3fffffff & (h * 31 + identityHashCode(item.skin));
  // Material identity matters to the depth pass (alpha-masked casters render
  // through the masked depth shader), so a swapped material invalidates tiles.
  h = 0x3fffffff & (h * 31 + identityHashCode(item.material));
  h = 0x3fffffff & (h * 31 + item.shadowCastingMode.index);
  // A caster's channels decide which lights it casts into, and winding flip
  // changes cull orientation in the depth pass.
  h = 0x3fffffff & (h * 31 + item.lightChannelMask);
  h = 0x3fffffff & (h * 31 + (item.nodeWindingFlipped ? 1 : 0));
  // Clip planes cut casters, so a moved plane redraws what it cut.
  if (clipInUse) {
    if (item.material.clipsToScene) {
      h = 0x3fffffff & (h * 31 + FrameClip.current.sceneSignature);
    }
    if (item.material.hasOwnClip) {
      h = 0x3fffffff & (h * 31 + item.material.clipSignature);
    }
  }
  for (var i = 0; i < 16; i++) {
    h = 0x3fffffff & (h * 31 + _floatHash(t[i]));
  }
  return h;
}

bool _matricesClose(Matrix4 a, Matrix4 b, double tolerance) {
  final sa = a.storage;
  final sb = b.storage;
  for (var i = 0; i < 16; i++) {
    final diff = (sa[i] - sb[i]).abs();
    if (diff.isNaN || diff > tolerance) return false;
  }
  return true;
}

/// Cached shadow tile and invalidation state for one [SpotLightComponent].
class SpotShadowCacheEntry {
  /// Persistent shadow tile (`ShadowCasterFilter.staticOnly` in `everyFrame`
  /// mode, or `ShadowCasterFilter.all` in `onDemand` mode), allocated lazily
  /// by the shadow pass so planning stays GPU-free.
  gpu.Texture? tile;

  /// World -> spot-clip matrix the cached tile content was rendered with.
  final Matrix4 matrix = Matrix4.zero();

  /// Whether [matrix] has been initialized from a frame.
  bool hasMatrix = false;

  /// Tile edge resolution in texels when the cached content was rendered.
  int tileResolution = 0;

  /// Caster-face mode when the cached content was rendered.
  ShadowCasterFaces casterFaces = ShadowCasterFaces.front;

  /// Shadow-caster channel mask when the cached content was rendered.
  int casterChannelMask = 0xFF;

  /// Refresh mode when the cached content was rendered.
  ShadowRefreshMode refreshMode = ShadowRefreshMode.everyFrame;

  /// The [SpotLight] instance whose shadow was rendered into this entry, so
  /// swapping `component.light` to a new [SpotLight] forces a refresh even if
  /// the new light happens to share the same matrix and [shadowRevision].
  SpotLight? light;

  /// [SpotLight.shadowRevision] when the cached content was rendered.
  int renderedShadowRevision = -1;

  /// Static-caster signature rendered into [tile] (scoped to
  /// [casterChannelMask] and this spot's cone when items are evaluated).
  int renderedStaticSignature = 0;

  /// Global static-caster signature last evaluated for this entry, enabling an
  /// O(1) fast path when the scene's global static caster set is unchanged.
  int renderedGlobalStaticSignature = 0;

  /// Whether static caster presence and signature have been evaluated for the
  /// current matrix, [casterChannelMask], and [renderedGlobalStaticSignature].
  bool hasEvaluatedStaticSignature = false;

  /// Whether at least one static caster intersected this spot's cone during
  /// the last static evaluation (false enables O(1) negative caching with no
  /// GPU tile allocated).
  bool hasStaticCasters = false;

  /// Whether [tile] holds valid content for the current parameters.
  bool hasContent = false;

  /// The light and matrix seen last frame, for the stillness hold.
  SpotLight? observedLight;
  final Matrix4 observedMatrix = Matrix4.zero();
  bool hasObservedMatrix = false;

  /// Consecutive frames the light's matrix matched the frame before, capped
  /// at [SpotShadowCache.stillFramesBeforeCaching].
  int stillFrames = 0;

  /// Releases [tile] and marks cached content invalid.
  void releaseTile() {
    _releaseTexture(tile);
    tile = null;
    hasContent = false;
  }
}

/// Per-slot execution plan for one spot shadow caster in [SpotShadowCachePlan].
class SpotShadowTilePlan {
  SpotShadowTilePlan({
    required this.slot,
    required this.component,
    required this.matrix,
    required this.tileResolution,
    required this.casterFaces,
    required this.casterChannelMask,
    required this.cached,
    required this.onDemand,
    required this.entry,
    required this.renderTile,
  });

  /// Creates an uncached slot plan that renders all casters directly into the
  /// frame's shadow atlas.
  SpotShadowTilePlan.uncached({
    required int slot,
    required SpotLightComponent component,
    required Matrix4 matrix,
    required int tileResolution,
    required ShadowCasterFaces casterFaces,
    required int casterChannelMask,
  }) : this(
         slot: slot,
         component: component,
         matrix: matrix,
         tileResolution: tileResolution,
         casterFaces: casterFaces,
         casterChannelMask: casterChannelMask,
         cached: false,
         onDemand: false,
         entry: null,
         renderTile: false,
       );

  /// Slot index within [SpotShadowFrame.casters] (`0 ..< casters.length`).
  final int slot;

  /// The spot light component owning this slot.
  final SpotLightComponent component;

  /// Effective world -> spot-clip matrix for this slot.
  final Matrix4 matrix;

  /// Pixel edge resolution of this spot's square shadow tile in the atlas.
  final int tileResolution;

  /// Which faces cast into this slot's shadow map.
  final ShadowCasterFaces casterFaces;

  /// Channel mask selecting which nodes cast into this slot's shadow map.
  final int casterChannelMask;

  /// Whether this slot replays a persistent cached tile into the frame atlas.
  final bool cached;

  /// Whether this slot uses [ShadowRefreshMode.onDemand] (renders all casters
  /// into the cached tile and skips per-frame dynamic overlay).
  final bool onDemand;

  /// Persistent cache entry for [component], or null when [cached] is false.
  final SpotShadowCacheEntry? entry;

  /// Whether the shadow pass must render into [SpotShadowCacheEntry.tile] this
  /// frame before copying it into the atlas.
  bool renderTile;
}

/// One frame's cached spot-shadow execution plan across active spot shadow
/// slots.
class SpotShadowCachePlan {
  SpotShadowCachePlan({required this.tiles, required this.cache});

  /// Per-slot plans parallel to [SpotShadowFrame.casters].
  final List<SpotShadowTilePlan> tiles;

  /// The owning [SpotShadowCache] (holds shared per-resolution depth
  /// attachments via [SpotShadowCache.tileDepths]).
  final SpotShadowCache cache;

  /// Number of slots refreshing their persistent cached tile this frame.
  int get refreshCount {
    var count = 0;
    for (final tile in tiles) {
      if (tile.renderTile) count++;
    }
    return count;
  }

  /// Whether any slot uses a cached tile this frame.
  bool get hasCachedTiles {
    for (final tile in tiles) {
      if (tile.cached) return true;
    }
    return false;
  }
}

/// Cross-frame shadow tile cache for shadow-casting [SpotLight]s.
///
/// Keyed by [SpotLightComponent] identity so slot reordering never thrashes
/// cached tiles. In [ShadowRefreshMode.everyFrame], once the spot has held
/// still for [stillFramesBeforeCaching] frames, caches `shadowStatic` casters
/// into a persistent per-spot tile only when at least one static caster
/// intersects the spot's cone and channel mask, then replays the tile into the
/// frame atlas and draws dynamic casters on top every frame. In
/// [ShadowRefreshMode.onDemand], caches all casters into the tile and reuses it
/// until [SpotLight.invalidateShadow], a matrix/parameter change, or a mode
/// change.
class SpotShadowCache {
  /// Element-wise tolerance on the 16 elements of [Matrix4.storage] when
  /// testing whether a spot's shadow clip matrix is unchanged.
  static const double matrixTolerance = 1e-6;

  /// Frames an `everyFrame` spot's matrix must hold still before its static
  /// casters are scanned and cached. A moving spot renders uncached, as it
  /// would with caching off, and two frames keep a light that moves every
  /// other frame from paying for a cache it never reuses.
  static const int stillFramesBeforeCaching = 2;

  final Map<SpotLightComponent, SpotShadowCacheEntry> _entries = Map.identity();
  final Aabb3 _cullScratchAabb = Aabb3();

  Int32List _slotStaticSigs = Int32List(kMaxSpotShadows);
  Uint8List _slotHasStatic = Uint8List(kMaxSpotShadows);
  Uint8List _slotNeedsStaticEval = Uint8List(kMaxSpotShadows);
  Uint8List _slotHeldStill = Uint8List(kMaxSpotShadows);

  /// Transient depth attachments keyed by tile pixel edge size so spots with
  /// different shadow resolutions each keep pairing with their matching depth
  /// attachment (flutter/flutter#192538).
  final Map<int, gpu.Texture> tileDepths = {};

  /// Number of active component entries currently retained by the cache.
  int get entryCount => _entries.length;

  /// Returns the cached entry for [component], or null if none is retained.
  SpotShadowCacheEntry? entryFor(SpotLightComponent component) =>
      _entries[component];

  /// Whether this cache currently holds any allocated GPU textures.
  bool get hasTextures {
    if (tileDepths.isNotEmpty) return true;
    for (final entry in _entries.values) {
      if (entry.tile != null) return true;
    }
    return false;
  }

  /// Records this frame's [matrix] for [entry] and returns whether the light
  /// has held still long enough to cache.
  // TODO(punctual-shadow-cache): count frames, not plan() calls. Views that
  // do not share a shadow group each plan, so they shorten the hold.
  static bool _holdsStill(
    SpotShadowCacheEntry entry,
    SpotLight light,
    Matrix4 matrix,
  ) {
    final still =
        identical(entry.observedLight, light) &&
        entry.hasObservedMatrix &&
        _matricesClose(entry.observedMatrix, matrix, matrixTolerance);
    if (!still) {
      entry.stillFrames = 0;
    } else if (entry.stillFrames < stillFramesBeforeCaching) {
      entry.stillFrames++;
    }
    entry.observedLight = light;
    entry.observedMatrix.setFrom(matrix);
    entry.hasObservedMatrix = true;
    return entry.stillFrames >= stillFramesBeforeCaching;
  }

  static bool _isEligible(SpotLight light) =>
      light.shadowRefreshMode == ShadowRefreshMode.onDemand ||
      light.cacheStaticShadows;

  bool _itemIntersectsFrustum(RenderItem item, Frustum frustum) {
    if (!item.frustumCulled) return true;
    final bounds = item.worldBounds;
    if (bounds != null) return frustum.intersectsWithAabb3(bounds);
    final local = item.cullBounds;
    if (local == null) return true;
    _cullScratchAabb
      ..copyFrom(local)
      ..transform(item.worldTransform);
    return frustum.intersectsWithAabb3(_cullScratchAabb);
  }

  void _pruneUnusedTileDepths() {
    if (tileDepths.isEmpty) return;
    List<int>? unused;
    for (final res in tileDepths.keys) {
      var used = false;
      for (final entry in _entries.values) {
        if (entry.tileResolution == res &&
            (entry.tile != null || entry.hasContent)) {
          used = true;
          break;
        }
      }
      if (!used) {
        (unused ??= []).add(res);
      }
    }
    if (unused != null) {
      for (final res in unused) {
        _releaseTexture(tileDepths.remove(res));
      }
    }
  }

  /// Releases all owned GPU textures (`tile` and [tileDepths]) and clears all
  /// cached entries.
  void dispose() {
    for (final entry in _entries.values) {
      entry.releaseTile();
    }
    _entries.clear();
    for (final depth in tileDepths.values) {
      _releaseTexture(depth);
    }
    tileDepths.clear();
  }

  /// Evicts and releases cached entries for any spot not in [activeCasters]
  /// (or ineligible for caching).
  void pruneToActive(List<SpotLightComponent> activeCasters) {
    if (_entries.isEmpty) {
      _pruneUnusedTileDepths();
      return;
    }
    List<SpotLightComponent>? staleKeys;
    for (final key in _entries.keys) {
      var keep = false;
      for (var i = 0; i < activeCasters.length; i++) {
        if (identical(activeCasters[i], key) && _isEligible(key.light)) {
          keep = true;
          break;
        }
      }
      if (!keep) {
        (staleKeys ??= []).add(key);
      }
    }
    if (staleKeys != null) {
      for (final key in staleKeys) {
        _entries.remove(key)?.releaseTile();
      }
    }
    _pruneUnusedTileDepths();
  }

  /// Plans cached tile refreshes for [spotShadows].
  ///
  /// [tileResolutions] supplies each slot's packed pixel size from
  /// [ShadowAtlasLayout.spotTiles]. When omitted, [tileResolution] (if given)
  /// or each light's own [SpotLight.shadowMapResolution] is used. Planning
  /// stays GPU-free; [ShadowPass] lazily allocates textures when executing.
  SpotShadowCachePlan plan({
    required SpotShadowFrame spotShadows,
    required List<RenderItem> items,
    required bool hasStaticShadowCasters,
    required int staticSignature,
    List<int>? tileResolutions,
    int? tileResolution,
  }) {
    final casters = spotShadows.casters;
    final slotCount = casters.length;

    pruneToActive(casters);

    if (slotCount > _slotStaticSigs.length) {
      _slotStaticSigs = Int32List(slotCount);
      _slotHasStatic = Uint8List(slotCount);
      _slotNeedsStaticEval = Uint8List(slotCount);
      _slotHeldStill = Uint8List(slotCount);
    }

    final slotFrustums = List<Frustum?>.filled(slotCount, null);
    var staticEvalChannelMask = 0;
    var needStaticScan = false;
    for (var s = 0; s < slotCount; s++) {
      _slotStaticSigs[s] = 0;
      _slotHasStatic[s] = 0;
      _slotNeedsStaticEval[s] = 0;
      _slotHeldStill[s] = 0;
      final light = casters[s].light;
      if (light.shadowRefreshMode == ShadowRefreshMode.onDemand ||
          !light.cacheStaticShadows) {
        continue;
      }
      final channelMask = spotShadows.casterChannelMasks[s];
      if (!hasStaticShadowCasters || channelMask == 0) continue;
      final existing = _entries.putIfAbsent(
        casters[s],
        SpotShadowCacheEntry.new,
      );
      // A moving spot skips the scan as well as the cache.
      if (!_holdsStill(existing, light, spotShadows.matrices[s])) continue;
      _slotHeldStill[s] = 1;
      // O(1) fast path: when the global static signature, matrix, and channel
      // mask all match the last evaluation, static casters inside this spot's
      // cone cannot have changed.
      final fastPathHit =
          identical(existing.light, light) &&
          existing.hasEvaluatedStaticSignature &&
          existing.hasMatrix &&
          existing.casterChannelMask == channelMask &&
          existing.renderedGlobalStaticSignature == staticSignature &&
          _matricesClose(
            existing.matrix,
            spotShadows.matrices[s],
            matrixTolerance,
          );
      if (!fastPathHit) {
        _slotNeedsStaticEval[s] = 1;
        slotFrustums[s] = Frustum.matrix(spotShadows.matrices[s]);
        staticEvalChannelMask |= channelMask;
        needStaticScan = true;
      }
    }

    if (needStaticScan) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (!item.shadowStatic || !item.castsShadows || !item.visible) {
          continue;
        }
        final itemChannels = item.lightChannelMask;
        if ((itemChannels & staticEvalChannelMask) == 0) continue;
        if (!materialCastsDepthShadow(item.material)) continue;
        final itemHash = hashStaticShadowItem(item);
        for (var s = 0; s < slotCount; s++) {
          if (_slotNeedsStaticEval[s] == 0) continue;
          if ((itemChannels & spotShadows.casterChannelMasks[s]) == 0) continue;
          if (!_itemIntersectsFrustum(item, slotFrustums[s]!)) continue;
          _slotHasStatic[s] = 1;
          _slotStaticSigs[s] =
              0x3fffffff & (_slotStaticSigs[s] * 31 + itemHash);
        }
      }
    }

    final tilePlans = <SpotShadowTilePlan>[];
    for (var s = 0; s < slotCount; s++) {
      final component = casters[s];
      final light = component.light;
      final matrix = spotShadows.matrices[s];
      final slotResolution =
          (tileResolutions != null && s < tileResolutions.length)
          ? tileResolutions[s]
          : (tileResolution ?? light.shadowMapResolution);
      final casterFaces = light.shadowCasterFaces;
      final channelMask = spotShadows.casterChannelMasks[s];
      final refreshMode = light.shadowRefreshMode;
      final onDemand = refreshMode == ShadowRefreshMode.onDemand;

      if (!onDemand && !light.cacheStaticShadows) {
        tilePlans.add(
          SpotShadowTilePlan.uncached(
            slot: s,
            component: component,
            matrix: matrix,
            tileResolution: slotResolution,
            casterFaces: casterFaces,
            casterChannelMask: channelMask,
          ),
        );
        continue;
      }

      if (onDemand) {
        final entry = _entries.putIfAbsent(component, SpotShadowCacheEntry.new);
        if (entry.tileResolution != 0 &&
            entry.tileResolution != slotResolution) {
          entry.releaseTile();
        }
        final paramsMatch =
            identical(entry.light, light) &&
            entry.hasMatrix &&
            entry.tileResolution == slotResolution &&
            entry.casterFaces == casterFaces &&
            entry.casterChannelMask == channelMask &&
            entry.refreshMode == refreshMode &&
            entry.renderedShadowRevision == light.shadowRevision &&
            _matricesClose(entry.matrix, matrix, matrixTolerance);
        final renderTile = !entry.hasContent || !paramsMatch;
        if (renderTile) {
          entry.light = light;
          entry.matrix.setFrom(matrix);
          entry.hasMatrix = true;
          entry.tileResolution = slotResolution;
          entry.casterFaces = casterFaces;
          entry.casterChannelMask = channelMask;
          entry.refreshMode = refreshMode;
          entry.renderedShadowRevision = light.shadowRevision;
          entry.hasEvaluatedStaticSignature = false;
          entry.hasStaticCasters = false;
          entry.hasContent = true;
        }
        tilePlans.add(
          SpotShadowTilePlan(
            slot: s,
            component: component,
            matrix: entry.matrix,
            tileResolution: slotResolution,
            casterFaces: casterFaces,
            casterChannelMask: channelMask,
            cached: true,
            onDemand: true,
            entry: entry,
            renderTile: renderTile,
          ),
        );
        continue;
      }

      // ShadowRefreshMode.everyFrame with cacheStaticShadows enabled.
      if (!hasStaticShadowCasters || channelMask == 0) {
        _entries.remove(component)?.releaseTile();
        tilePlans.add(
          SpotShadowTilePlan.uncached(
            slot: s,
            component: component,
            matrix: matrix,
            tileResolution: slotResolution,
            casterFaces: casterFaces,
            casterChannelMask: channelMask,
          ),
        );
        continue;
      }

      if (_slotHeldStill[s] == 0) {
        // Moving, so every caster draws into the atlas. The tile stays for
        // when the light stops, unless its resolution no longer fits.
        // TODO(punctual-shadow-cache): release a tile that goes about 2 s
        // without a cached render, so a light that never stops does not hold
        // its memory.
        final entry = _entries[component]!;
        if (entry.tileResolution != 0 &&
            entry.tileResolution != slotResolution) {
          entry.releaseTile();
        }
        tilePlans.add(
          SpotShadowTilePlan.uncached(
            slot: s,
            component: component,
            matrix: matrix,
            tileResolution: slotResolution,
            casterFaces: casterFaces,
            casterChannelMask: channelMask,
          ),
        );
        continue;
      }

      final bool hasStaticInCone;
      final int effectiveStaticSignature;
      if (_slotNeedsStaticEval[s] == 0) {
        // Fast path hit: existing entry already evaluated this exact matrix,
        // channel mask, and global static signature.
        final existing = _entries[component]!;
        hasStaticInCone = existing.hasStaticCasters;
        effectiveStaticSignature = existing.renderedStaticSignature;
      } else {
        hasStaticInCone = _slotHasStatic[s] != 0;
        effectiveStaticSignature = _slotStaticSigs[s];
      }

      if (!hasStaticInCone) {
        // Keep a tile-free negative-cache entry so steady frames skip
        // frustum/item rescans in O(1) without allocating GPU memory.
        // Only update the reference matrix when a scan actually ran, so
        // sub-tolerance per-frame motion cannot drift forever without rescan.
        if (_slotNeedsStaticEval[s] != 0) {
          final entry = _entries.putIfAbsent(
            component,
            SpotShadowCacheEntry.new,
          );
          entry.releaseTile();
          entry.light = light;
          entry.matrix.setFrom(matrix);
          entry.hasMatrix = true;
          entry.tileResolution = 0;
          entry.casterFaces = casterFaces;
          entry.casterChannelMask = channelMask;
          entry.refreshMode = refreshMode;
          entry.renderedStaticSignature = 0;
          entry.renderedGlobalStaticSignature = staticSignature;
          entry.hasEvaluatedStaticSignature = true;
          entry.hasStaticCasters = false;
        }
        tilePlans.add(
          SpotShadowTilePlan.uncached(
            slot: s,
            component: component,
            matrix: matrix,
            tileResolution: slotResolution,
            casterFaces: casterFaces,
            casterChannelMask: channelMask,
          ),
        );
        continue;
      }

      final entry = _entries.putIfAbsent(component, SpotShadowCacheEntry.new);
      if (entry.tileResolution != 0 && entry.tileResolution != slotResolution) {
        entry.releaseTile();
      }
      final paramsMatch =
          identical(entry.light, light) &&
          entry.hasMatrix &&
          entry.tileResolution == slotResolution &&
          entry.casterFaces == casterFaces &&
          entry.casterChannelMask == channelMask &&
          entry.refreshMode == refreshMode &&
          _matricesClose(entry.matrix, matrix, matrixTolerance);
      final valid =
          paramsMatch &&
          entry.hasContent &&
          entry.renderedStaticSignature == effectiveStaticSignature;
      final renderTile = !valid;
      if (renderTile) {
        entry.renderedStaticSignature = effectiveStaticSignature;
        entry.hasContent = true;
      }
      if (!paramsMatch) {
        entry.light = light;
        entry.matrix.setFrom(matrix);
        entry.hasMatrix = true;
        entry.tileResolution = slotResolution;
        entry.casterFaces = casterFaces;
        entry.casterChannelMask = channelMask;
        entry.refreshMode = refreshMode;
      }
      entry.renderedShadowRevision = light.shadowRevision;
      entry.renderedGlobalStaticSignature = staticSignature;
      entry.hasEvaluatedStaticSignature = true;
      entry.hasStaticCasters = true;

      tilePlans.add(
        SpotShadowTilePlan(
          slot: s,
          component: component,
          matrix: entry.matrix,
          tileResolution: slotResolution,
          casterFaces: casterFaces,
          casterChannelMask: channelMask,
          cached: true,
          onDemand: false,
          entry: entry,
          renderTile: renderTile,
        ),
      );
    }

    _pruneUnusedTileDepths();

    return SpotShadowCachePlan(tiles: tilePlans, cache: this);
  }
}

/// Cached face tiles and invalidation state for one [PointLightComponent].
class PointShadowCacheEntry {
  /// Persistent face tiles holding the `shadowStatic` casters, allocated
  /// lazily by the shadow pass so planning stays GPU-free. Laid out like the
  /// light's two atlas tiles: the first holds faces 0-3 as 2x2 quadrants, the
  /// second faces 4-5 side by side in a tile of half the height.
  final List<gpu.Texture?> tiles = List<gpu.Texture?>.filled(
    kPointShadowTilesPerLight,
    null,
  );

  /// World -> clip matrix of face 0 when the cached content was rendered. It
  /// fixes the light's position, near plane, and range, so it stands for all
  /// six faces.
  final Matrix4 matrix = Matrix4.zero();

  /// Whether [matrix] has been initialized from a frame.
  bool hasMatrix = false;

  /// Atlas tile edge in texels (twice the face resolution) when the cached
  /// content was rendered.
  int tileResolution = 0;

  /// Caster-face mode when the cached content was rendered.
  ShadowCasterFaces casterFaces = ShadowCasterFaces.front;

  /// Shadow-caster channel mask when the cached content was rendered.
  int casterChannelMask = 0xFF;

  /// The [PointLight] whose shadow was rendered into this entry, so swapping
  /// `component.light` forces a refresh.
  PointLight? light;

  /// Static-caster signature rendered into [tiles] (scoped to
  /// [casterChannelMask] and the light's range).
  int renderedStaticSignature = 0;

  /// Global static-caster signature last evaluated for this entry, enabling an
  /// O(1) fast path when the scene's global static caster set is unchanged.
  int renderedGlobalStaticSignature = 0;

  /// Whether static caster presence and signature have been evaluated for the
  /// current matrix, [casterChannelMask], and [renderedGlobalStaticSignature].
  bool hasEvaluatedStaticSignature = false;

  /// Whether at least one static caster was in range during the last static
  /// evaluation (false caches the negative answer with no tile allocated).
  bool hasStaticCasters = false;

  /// Whether [tiles] hold valid content for the current parameters.
  bool hasContent = false;

  /// The light and face 0 matrix seen last frame, for the stillness hold.
  PointLight? observedLight;
  final Matrix4 observedMatrix = Matrix4.zero();
  bool hasObservedMatrix = false;

  /// Consecutive frames the light's matrix matched the frame before, capped
  /// at [PointShadowCache.stillFramesBeforeCaching].
  int stillFrames = 0;

  /// Releases [tiles] and marks cached content invalid.
  void releaseTiles() {
    for (var i = 0; i < tiles.length; i++) {
      _releaseTexture(tiles[i]);
      tiles[i] = null;
    }
    hasContent = false;
  }
}

/// Per-slot execution plan for one point shadow caster in
/// [PointShadowCachePlan].
class PointShadowTilePlan {
  PointShadowTilePlan({
    required this.slot,
    required this.component,
    required this.tileResolution,
    required this.cached,
    required this.entry,
    required this.renderTile,
  });

  /// Creates an uncached slot plan that renders all casters directly into the
  /// frame's shadow atlas.
  PointShadowTilePlan.uncached({
    required int slot,
    required PointLightComponent component,
    required int tileResolution,
  }) : this(
         slot: slot,
         component: component,
         tileResolution: tileResolution,
         cached: false,
         entry: null,
         renderTile: false,
       );

  /// Slot index within [PointShadowFrame.casters].
  final int slot;

  /// The point light component owning this slot.
  final PointLightComponent component;

  /// Pixel edge of this light's two atlas tiles.
  final int tileResolution;

  /// Whether this slot replays its cached faces into the frame atlas and
  /// draws only the dynamic casters on top.
  final bool cached;

  /// Persistent cache entry for [component], or null when [cached] is false.
  final PointShadowCacheEntry? entry;

  /// Whether the shadow pass must render the static casters into
  /// [PointShadowCacheEntry.tiles] this frame before copying them.
  bool renderTile;
}

/// One frame's cached point-shadow execution plan across active point shadow
/// slots.
class PointShadowCachePlan {
  PointShadowCachePlan({required this.tiles, required this.cache});

  /// Per-slot plans parallel to [PointShadowFrame.casters].
  final List<PointShadowTilePlan> tiles;

  /// The owning [PointShadowCache] (holds the shared depth attachments via
  /// [PointShadowCache.tileDepths]).
  final PointShadowCache cache;

  /// Number of slots refreshing their cached faces this frame.
  int get refreshCount {
    var count = 0;
    for (final tile in tiles) {
      if (tile.renderTile) count++;
    }
    return count;
  }

  /// Whether any slot uses cached faces this frame.
  bool get hasCachedTiles {
    for (final tile in tiles) {
      if (tile.cached) return true;
    }
    return false;
  }
}

/// Cross-frame cache of the static casters in shadow-casting [PointLight]s'
/// cube faces.
///
/// Keyed by [PointLightComponent] identity so slot reordering never thrashes
/// cached faces. Once a light has held still for [stillFramesBeforeCaching]
/// frames, its `shadowStatic` casters render into two persistent tiles (laid
/// out like its atlas tiles) only when at least one static caster is within
/// its range and channel mask. Every frame then replays the tiles into the
/// atlas and draws the dynamic casters on top, so a still light over a static
/// scene renders no faces at all. The camera is not an input: the faces see
/// the world from the light.
// TODO(punctual-shadow-cache): fold SpotShadowCache and PointShadowCache into
// one cache over N tiles per light and a per-light caster volume, before
// point lights gain onDemand.
class PointShadowCache {
  /// Element-wise tolerance on the 16 elements of [Matrix4.storage] when
  /// testing whether a light's face 0 matrix is unchanged.
  static const double matrixTolerance = 1e-6;

  /// Frames a light's matrix must hold still before its static casters are
  /// scanned and cached, as for [SpotShadowCache.stillFramesBeforeCaching].
  static const int stillFramesBeforeCaching = 2;

  final Map<PointLightComponent, PointShadowCacheEntry> _entries =
      Map.identity();
  final Aabb3 _cullScratchAabb = Aabb3();

  Int32List _slotStaticSigs = Int32List(kMaxPointShadows);
  Uint8List _slotHasStatic = Uint8List(kMaxPointShadows);
  Uint8List _slotNeedsStaticEval = Uint8List(kMaxPointShadows);
  Uint8List _slotHeldStill = Uint8List(kMaxPointShadows);

  /// Transient depth attachments keyed by `(width, height)`: a refresh
  /// renders the faces 0-3 tile at its full edge and the faces 4-5 tile at
  /// half its height, and each pairs with a matching depth attachment
  /// (flutter/flutter#192538).
  final Map<(int, int), gpu.Texture> tileDepths = {};

  /// Number of component entries currently retained by the cache.
  int get entryCount => _entries.length;

  /// Returns the cached entry for [component], or null if none is retained.
  PointShadowCacheEntry? entryFor(PointLightComponent component) =>
      _entries[component];

  /// Whether this cache currently holds any allocated GPU textures.
  bool get hasTextures {
    if (tileDepths.isNotEmpty) return true;
    for (final entry in _entries.values) {
      if (entry.tiles.any((tile) => tile != null)) return true;
    }
    return false;
  }

  /// Records this frame's face 0 [matrix] for [entry] and returns whether the
  /// light has held still long enough to cache.
  // TODO(punctual-shadow-cache): count frames, not plan() calls, as for
  // SpotShadowCache.
  static bool _holdsStill(
    PointShadowCacheEntry entry,
    PointLight light,
    Matrix4 matrix,
  ) {
    final still =
        identical(entry.observedLight, light) &&
        entry.hasObservedMatrix &&
        _matricesClose(entry.observedMatrix, matrix, matrixTolerance);
    if (!still) {
      entry.stillFrames = 0;
    } else if (entry.stillFrames < stillFramesBeforeCaching) {
      entry.stillFrames++;
    }
    entry.observedLight = light;
    entry.observedMatrix.setFrom(matrix);
    entry.hasObservedMatrix = true;
    return entry.stillFrames >= stillFramesBeforeCaching;
  }

  bool _itemInRange(RenderItem item, Sphere range) {
    if (!item.frustumCulled) return true;
    final bounds = item.worldBounds;
    if (bounds != null) return bounds.intersectsWithSphere(range);
    final local = item.cullBounds;
    if (local == null) return true;
    _cullScratchAabb
      ..copyFrom(local)
      ..transform(item.worldTransform);
    return _cullScratchAabb.intersectsWithSphere(range);
  }

  void _pruneUnusedTileDepths() {
    if (tileDepths.isEmpty) return;
    List<(int, int)>? unused;
    for (final key in tileDepths.keys) {
      var used = false;
      for (final entry in _entries.values) {
        if (entry.tileResolution == key.$1 &&
            (entry.hasContent || entry.tiles.any((tile) => tile != null))) {
          used = true;
          break;
        }
      }
      if (!used) (unused ??= []).add(key);
    }
    if (unused != null) {
      for (final key in unused) {
        _releaseTexture(tileDepths.remove(key));
      }
    }
  }

  /// Releases all owned GPU textures (every entry's [PointShadowCacheEntry.tiles]
  /// and [tileDepths]) and clears all cached entries.
  void dispose() {
    for (final entry in _entries.values) {
      entry.releaseTiles();
    }
    _entries.clear();
    for (final depth in tileDepths.values) {
      _releaseTexture(depth);
    }
    tileDepths.clear();
  }

  /// Evicts and releases cached entries for any light not in [activeCasters]
  /// (or no longer caching).
  void pruneToActive(List<PointLightComponent> activeCasters) {
    List<PointLightComponent>? staleKeys;
    for (final key in _entries.keys) {
      var keep = false;
      for (var i = 0; i < activeCasters.length; i++) {
        if (identical(activeCasters[i], key) && key.light.cacheStaticShadows) {
          keep = true;
          break;
        }
      }
      if (!keep) (staleKeys ??= []).add(key);
    }
    if (staleKeys != null) {
      for (final key in staleKeys) {
        _entries.remove(key)?.releaseTiles();
      }
    }
    _pruneUnusedTileDepths();
  }

  /// Plans cached face refreshes for [pointShadows].
  ///
  /// [tileResolutions] supplies each slot's packed tile edge (the first of its
  /// two tiles in [ShadowAtlasLayout.pointTiles]). When omitted,
  /// [tileResolution] (if given) or twice each light's own
  /// [PointLight.shadowMapResolution] is used. Planning stays GPU-free;
  /// [ShadowPass] lazily allocates textures when executing.
  PointShadowCachePlan plan({
    required PointShadowFrame pointShadows,
    required List<RenderItem> items,
    required bool hasStaticShadowCasters,
    required int staticSignature,
    List<int>? tileResolutions,
    int? tileResolution,
  }) {
    final casters = pointShadows.casters;
    final slotCount = casters.length;

    pruneToActive(casters);

    if (slotCount > _slotStaticSigs.length) {
      _slotStaticSigs = Int32List(slotCount);
      _slotHasStatic = Uint8List(slotCount);
      _slotNeedsStaticEval = Uint8List(slotCount);
      _slotHeldStill = Uint8List(slotCount);
    }

    final faceMatrices = [
      for (var s = 0; s < slotCount; s++) pointShadows.faceMatrix(s, 0),
    ];
    final slotRanges = List<Sphere?>.filled(slotCount, null);
    var staticEvalChannelMask = 0;
    var needStaticScan = false;
    for (var s = 0; s < slotCount; s++) {
      _slotStaticSigs[s] = 0;
      _slotHasStatic[s] = 0;
      _slotNeedsStaticEval[s] = 0;
      _slotHeldStill[s] = 0;
      final light = casters[s].light;
      final channelMask = pointShadows.casterChannelMasks[s];
      if (!light.cacheStaticShadows ||
          !hasStaticShadowCasters ||
          channelMask == 0) {
        continue;
      }
      final existing = _entries.putIfAbsent(
        casters[s],
        PointShadowCacheEntry.new,
      );
      // A moving light skips the scan as well as the cache.
      if (!_holdsStill(existing, light, faceMatrices[s])) continue;
      _slotHeldStill[s] = 1;
      final fastPathHit =
          identical(existing.light, light) &&
          existing.hasEvaluatedStaticSignature &&
          existing.hasMatrix &&
          existing.casterChannelMask == channelMask &&
          existing.renderedGlobalStaticSignature == staticSignature &&
          _matricesClose(existing.matrix, faceMatrices[s], matrixTolerance);
      if (!fastPathHit) {
        _slotNeedsStaticEval[s] = 1;
        slotRanges[s] = Sphere.centerRadius(
          casters[s].worldPosition,
          light.shadowFar,
        );
        staticEvalChannelMask |= channelMask;
        needStaticScan = true;
      }
    }

    if (needStaticScan) {
      for (var i = 0; i < items.length; i++) {
        final item = items[i];
        if (!item.shadowStatic || !item.castsShadows || !item.visible) {
          continue;
        }
        final itemChannels = item.lightChannelMask;
        if ((itemChannels & staticEvalChannelMask) == 0) continue;
        if (!materialCastsDepthShadow(item.material)) continue;
        final itemHash = hashStaticShadowItem(item);
        for (var s = 0; s < slotCount; s++) {
          if (_slotNeedsStaticEval[s] == 0) continue;
          if ((itemChannels & pointShadows.casterChannelMasks[s]) == 0) {
            continue;
          }
          if (!_itemInRange(item, slotRanges[s]!)) continue;
          _slotHasStatic[s] = 1;
          _slotStaticSigs[s] =
              0x3fffffff & (_slotStaticSigs[s] * 31 + itemHash);
        }
      }
    }

    final tilePlans = <PointShadowTilePlan>[];
    for (var s = 0; s < slotCount; s++) {
      final component = casters[s];
      final light = component.light;
      final matrix = faceMatrices[s];
      final slotResolution =
          (tileResolutions != null && s < tileResolutions.length)
          ? tileResolutions[s]
          : (tileResolution ?? light.shadowMapResolution * 2);
      final casterFaces = light.shadowCasterFaces;
      final channelMask = pointShadows.casterChannelMasks[s];
      final uncached = PointShadowTilePlan.uncached(
        slot: s,
        component: component,
        tileResolution: slotResolution,
      );

      if (!light.cacheStaticShadows) {
        tilePlans.add(uncached);
        continue;
      }
      if (!hasStaticShadowCasters || channelMask == 0) {
        _entries.remove(component)?.releaseTiles();
        tilePlans.add(uncached);
        continue;
      }

      if (_slotHeldStill[s] == 0) {
        // Moving, so every caster draws into the atlas. The tiles stay for
        // when the light stops, unless their resolution no longer fits.
        // TODO(punctual-shadow-cache): release tiles that go about 2 s
        // without a cached render, so a light that never stops does not hold
        // its memory.
        final entry = _entries[component]!;
        if (entry.tileResolution != 0 &&
            entry.tileResolution != slotResolution) {
          entry.releaseTiles();
        }
        tilePlans.add(uncached);
        continue;
      }

      final bool hasStaticInRange;
      final int effectiveStaticSignature;
      if (_slotNeedsStaticEval[s] == 0) {
        final existing = _entries[component]!;
        hasStaticInRange = existing.hasStaticCasters;
        effectiveStaticSignature = existing.renderedStaticSignature;
      } else {
        hasStaticInRange = _slotHasStatic[s] != 0;
        effectiveStaticSignature = _slotStaticSigs[s];
      }

      if (!hasStaticInRange) {
        // Keep a tile-free negative-cache entry. The reference matrix moves
        // only when a scan ran, so sub-tolerance drift cannot skip a rescan.
        if (_slotNeedsStaticEval[s] != 0) {
          final entry = _entries[component]!;
          entry.releaseTiles();
          entry.light = light;
          entry.matrix.setFrom(matrix);
          entry.hasMatrix = true;
          entry.tileResolution = 0;
          entry.casterFaces = casterFaces;
          entry.casterChannelMask = channelMask;
          entry.renderedStaticSignature = 0;
          entry.renderedGlobalStaticSignature = staticSignature;
          entry.hasEvaluatedStaticSignature = true;
          entry.hasStaticCasters = false;
        }
        tilePlans.add(uncached);
        continue;
      }

      final entry = _entries[component]!;
      if (entry.tileResolution != 0 && entry.tileResolution != slotResolution) {
        entry.releaseTiles();
      }
      final paramsMatch =
          identical(entry.light, light) &&
          entry.hasMatrix &&
          entry.tileResolution == slotResolution &&
          entry.casterFaces == casterFaces &&
          entry.casterChannelMask == channelMask &&
          _matricesClose(entry.matrix, matrix, matrixTolerance);
      final renderTile =
          !paramsMatch ||
          !entry.hasContent ||
          entry.renderedStaticSignature != effectiveStaticSignature;
      if (renderTile) {
        entry.renderedStaticSignature = effectiveStaticSignature;
        entry.hasContent = true;
      }
      if (!paramsMatch) {
        entry.light = light;
        entry.matrix.setFrom(matrix);
        entry.hasMatrix = true;
        entry.tileResolution = slotResolution;
        entry.casterFaces = casterFaces;
        entry.casterChannelMask = channelMask;
      }
      entry.renderedGlobalStaticSignature = staticSignature;
      entry.hasEvaluatedStaticSignature = true;
      entry.hasStaticCasters = true;

      tilePlans.add(
        PointShadowTilePlan(
          slot: s,
          component: component,
          tileResolution: slotResolution,
          cached: true,
          entry: entry,
          renderTile: renderTile,
        ),
      );
    }

    _pruneUnusedTileDepths();

    return PointShadowCachePlan(tiles: tilePlans, cache: this);
  }
}
