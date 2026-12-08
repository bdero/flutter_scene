import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/render_scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/shadow_cache.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/spot_shadow.dart';
import 'package:vector_math/vector_math.dart';

class _StubGeometry extends Geometry {
  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Matrix4 modelTransform,
    Matrix4 cameraTransform,
    Vector3 cameraPosition, {
    gpu.Shader? shaderOverride,
    double depthBias = 0.0,
  }) {
    throw UnsupportedError('Stub geometry is not renderable');
  }
}

class _StubMaterial extends Material {
  _StubMaterial({this.opaque = true, this.displayReferred = false});

  final bool opaque;

  @override
  bool get drawsOpaque => opaque;

  @override
  final bool displayReferred;

  @override
  void bind(
    gpu.RenderPass pass,
    TransientWriter transientsBuffer,
    Lighting lighting,
  ) {
    throw UnsupportedError('Stub material is not renderable');
  }
}

final class _FakeTexture extends gpu.Texture {
  _FakeTexture(this.label);

  final String label;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RecordingGpuHost extends gpu.GpuHost {
  _RecordingGpuHost();

  final List<gpu.Texture> releasedTextures = [];

  @override
  void releaseTexture(gpu.Texture texture) {
    releasedTextures.add(texture);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeGpuBackend extends gpu.GpuBackend {
  _FakeGpuBackend(this.host);

  @override
  final _RecordingGpuHost host;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

RenderItem _caster({
  required Vector3 center,
  bool shadowStatic = true,
  int lightChannelMask = 0xFF,
  double halfExtent = 0.5,
}) {
  final item = RenderItem(geometry: _StubGeometry(), material: _StubMaterial())
    ..visible = true
    ..shadowStatic = shadowStatic
    ..lightChannelMask = lightChannelMask
    ..worldTransform.setTranslation(center)
    ..worldBounds = Aabb3.minMax(
      center - Vector3.all(halfExtent),
      center + Vector3.all(halfExtent),
    );
  return item;
}

(Node, SpotLightComponent) _spotNode({
  Vector3? position,
  bool castsShadow = true,
  bool cacheStaticShadows = true,
  ShadowRefreshMode shadowRefreshMode = ShadowRefreshMode.everyFrame,
  int shadowMapResolution = 512,
  int shadowCasterChannelMask = 0xFF,
  ShadowCasterFaces shadowCasterFaces = ShadowCasterFaces.front,
  double range = 20.0,
}) {
  final node = Node(
    localTransform: Matrix4.translation(position ?? Vector3(0, 6, 0)),
  );
  final light = SpotLight(
    castsShadow: castsShadow,
    cacheStaticShadows: cacheStaticShadows,
    shadowRefreshMode: shadowRefreshMode,
    shadowMapResolution: shadowMapResolution,
    shadowCasterChannelMask: shadowCasterChannelMask,
    shadowCasterFaces: shadowCasterFaces,
    range: range,
  );
  final component = SpotLightComponent(light);
  node.addComponent(component);
  return (node, component);
}

int _staticSignature(Iterable<RenderItem> items) {
  var signature = 0;
  for (final item in items) {
    if (item.shadowStatic && item.castsShadows && item.visible) {
      signature = 0x3fffffff & (signature * 31 + hashStaticShadowItem(item));
    }
  }
  return signature;
}

SpotShadowCachePlan _plan(
  SpotShadowCache cache,
  List<SpotLightComponent> spots,
  List<RenderItem> items, {
  List<int>? tileResolutions,
}) {
  final frame = collectSpotShadows(spots)!;
  final hasStatic = items.any(
    (i) => i.shadowStatic && i.castsShadows && i.visible,
  );
  return cache.plan(
    spotShadows: frame,
    items: items,
    hasStaticShadowCasters: hasStatic,
    staticSignature: _staticSignature(items),
    tileResolutions: tileResolutions,
  );
}

/// Plans the frames a still spot waits before caching, expecting each to
/// render uncached.
void _settle(
  SpotShadowCache cache,
  List<SpotLightComponent> spots,
  List<RenderItem> items,
) {
  for (var i = 0; i < SpotShadowCache.stillFramesBeforeCaching; i++) {
    final plan = _plan(cache, spots, items);
    for (final tile in plan.tiles) {
      expect(tile.cached, isFalse);
    }
  }
}

void main() {
  test('SpotLight defaults and invalidateShadow() revision bumping', () {
    final spot = SpotLight();
    expect(spot.cacheStaticShadows, isTrue);
    expect(spot.shadowRefreshMode, ShadowRefreshMode.everyFrame);
    expect(spot.shadowRevision, 0);
    spot.invalidateShadow();
    expect(spot.shadowRevision, 1);
    spot.invalidateShadow();
    expect(spot.shadowRevision, 2);

    final projector = ProjectorLight();
    expect(projector.cacheStaticShadows, isTrue);
    expect(projector.shadowRefreshMode, ShadowRefreshMode.everyFrame);
  });

  test('scene with no static casters allocates no tile', () {
    final (_, spot) = _spotNode();
    final cache = SpotShadowCache();
    final dynamicOnly = [
      _caster(center: Vector3(0, 1, 0), shadowStatic: false),
    ];

    final plan = _plan(cache, [spot], dynamicOnly);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(plan.tiles.single.entry, isNull);
    expect(cache.entryCount, 0);
    expect(cache.hasTextures, isFalse);
  });

  test('static caster outside spot cone allocates no tile', () {
    final (_, spot) = _spotNode(position: Vector3(0, 6, 0), range: 10.0);
    final cache = SpotShadowCache();
    // Spot aims along -Y from (0, 6, 0); caster at (50, 0, 0) is well outside.
    final farStatic = [_caster(center: Vector3(50, 0, 0), shadowStatic: true)];
    _settle(cache, [spot], farStatic);

    final plan = _plan(cache, [spot], farStatic);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(plan.tiles.single.entry, isNull);
    expect(cache.hasTextures, isFalse);

    // Steady frame hits the O(1) tile-free negative cache with no GPU tile.
    final plan2 = _plan(cache, [spot], farStatic);
    expect(plan2.hasCachedTiles, isFalse);
    expect(plan2.tiles.single.cached, isFalse);
    expect(cache.hasTextures, isFalse);
  });

  test(
    'static caster in cone renders once, then reuses tile while dynamic moves',
    () {
      final (_, spot) = _spotNode(position: Vector3(0, 6, 0));
      final cache = SpotShadowCache();
      final staticItem = _caster(center: Vector3(0, 1, 0), shadowStatic: true);
      final dynamicItem = _caster(
        center: Vector3(0.5, 1, 0),
        shadowStatic: false,
      );
      final items = [staticItem, dynamicItem];
      _settle(cache, [spot], items);

      final p1 = _plan(cache, [spot], items);
      expect(p1.tiles.single.cached, isTrue);
      expect(p1.tiles.single.onDemand, isFalse);
      expect(p1.tiles.single.renderTile, isTrue);
      expect(cache.entryCount, 1);

      // Steady frame reuses the static tile.
      final p2 = _plan(cache, [spot], items);
      expect(p2.tiles.single.cached, isTrue);
      expect(p2.tiles.single.renderTile, isFalse);

      // Moving a dynamic caster does not invalidate the static tile (dynamic
      // casters redraw on top of the copied static tile every frame).
      dynamicItem.worldTransform.setTranslation(Vector3(-1.0, 2.0, 0.5));
      dynamicItem.worldBounds = Aabb3.minMax(
        Vector3(-1.5, 1.5, 0.0),
        Vector3(-0.5, 2.5, 1.0),
      );
      final p3 = _plan(cache, [spot], items);
      expect(p3.tiles.single.cached, isTrue);
      expect(p3.tiles.single.renderTile, isFalse);
    },
  );

  test(
    'invalidates on matrix, resolution, caster faces, channel mask, static signature, and toggle',
    () {
      final (node, spot) = _spotNode(position: Vector3(0, 6, 0));
      final cache = SpotShadowCache();
      final staticItem = _caster(center: Vector3(0, 1, 0), shadowStatic: true);
      final items = [staticItem];
      _settle(cache, [spot], items);

      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Matrix change (spot moves): uncached until it holds still again.
      node.localTransform = Matrix4.translation(Vector3(0.5, 6, 0));
      _settle(cache, [spot], items);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Resolution change.
      spot.light.shadowMapResolution = 1024;
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Caster faces change.
      spot.light.shadowCasterFaces = ShadowCasterFaces.back;
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Caster channel mask change.
      spot.light.shadowCasterChannelMask = 0x0F;
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Static signature change (static caster moves inside cone).
      staticItem.worldTransform.setTranslation(Vector3(0.25, 1, 0));
      staticItem.worldBounds = Aabb3.minMax(
        Vector3(-0.25, 0.5, -0.5),
        Vector3(0.75, 1.5, 0.5),
      );
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isFalse);

      // Disabling cacheStaticShadows evicts the entry and goes uncached.
      spot.light.cacheStaticShadows = false;
      final offPlan = _plan(cache, [spot], items);
      expect(offPlan.tiles.single.cached, isFalse);
      expect(cache.entryCount, 0);
    },
  );

  test(
    'ShadowRefreshMode.onDemand freezes tile until invalidateShadow(), matrix/param, or mode change',
    () {
      final (node, spot) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowRefreshMode: ShadowRefreshMode.onDemand,
      );
      final cache = SpotShadowCache();
      // Works even with no static casters in the scene.
      final dynamicItem = _caster(
        center: Vector3(0, 1, 0),
        shadowStatic: false,
      );
      final items = [dynamicItem];

      final p1 = _plan(cache, [spot], items);
      expect(p1.tiles.single.cached, isTrue);
      expect(p1.tiles.single.onDemand, isTrue);
      expect(p1.tiles.single.renderTile, isTrue);

      // Subsequent frames stay frozen, even if static casters appear or change.
      final staticItem = _caster(center: Vector3(0, 1, 0), shadowStatic: true);
      final p2 = _plan(cache, [spot], [dynamicItem, staticItem]);
      expect(p2.tiles.single.cached, isTrue);
      expect(p2.tiles.single.onDemand, isTrue);
      expect(p2.tiles.single.renderTile, isFalse);

      // Explicit invalidateShadow() forces one refresh, then freezes again.
      spot.light.invalidateShadow();
      expect(
        _plan(cache, [spot], [dynamicItem, staticItem]).tiles.single.renderTile,
        isTrue,
      );
      expect(
        _plan(cache, [spot], [dynamicItem, staticItem]).tiles.single.renderTile,
        isFalse,
      );

      // Moving the spot invalidates the frozen tile.
      node.localTransform = Matrix4.translation(Vector3(1, 6, 0));
      expect(
        _plan(cache, [spot], [dynamicItem, staticItem]).tiles.single.renderTile,
        isTrue,
      );
      expect(
        _plan(cache, [spot], [dynamicItem, staticItem]).tiles.single.renderTile,
        isFalse,
      );

      // Switching back to everyFrame invalidates so the tile re-renders
      // static-only instead of keeping frozen dynamic casters.
      spot.light.shadowRefreshMode = ShadowRefreshMode.everyFrame;
      _settle(cache, [spot], [dynamicItem, staticItem]);
      final pEveryFrame = _plan(cache, [spot], [dynamicItem, staticItem]);
      expect(pEveryFrame.tiles.single.cached, isTrue);
      expect(pEveryFrame.tiles.single.onDemand, isFalse);
      expect(pEveryFrame.tiles.single.renderTile, isTrue);
    },
  );

  test(
    'per-channel static signature isolation avoids cross-channel invalidation',
    () {
      final (_, spotA) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowCasterChannelMask: 0x01,
      );
      final (_, spotB) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowCasterChannelMask: 0x02,
      );
      final cache = SpotShadowCache();
      final casterA = _caster(
        center: Vector3(0, 1, 0),
        shadowStatic: true,
        lightChannelMask: 0x01,
      );
      final casterB = _caster(
        center: Vector3(0, 2, 0),
        shadowStatic: true,
        lightChannelMask: 0x02,
      );
      final items = [casterA, casterB];
      _settle(cache, [spotA, spotB], items);

      final p1 = _plan(cache, [spotA, spotB], items);
      expect(p1.tiles[0].renderTile, isTrue);
      expect(p1.tiles[1].renderTile, isTrue);

      // Moving casterB (channel 2) invalidates spotB only, not spotA.
      casterB.worldTransform.setTranslation(Vector3(0.5, 2, 0));
      casterB.worldBounds = Aabb3.minMax(
        Vector3(0.0, 1.5, -0.5),
        Vector3(1.0, 2.5, 0.5),
      );
      final p2 = _plan(cache, [spotA, spotB], items);
      expect(p2.tiles[0].renderTile, isFalse);
      expect(p2.tiles[1].renderTile, isTrue);

      // Slot reordering preserves both cached entries without re-rendering.
      final p3 = _plan(cache, [spotB, spotA], items);
      expect(p3.tiles[0].renderTile, isFalse);
      expect(p3.tiles[1].renderTile, isFalse);
    },
  );

  test('non-shadow-casting translucent static material allocates no tile', () {
    final (_, spot) = _spotNode(position: Vector3(0, 6, 0));
    final cache = SpotShadowCache();
    final translucentStatic =
        RenderItem(
            geometry: _StubGeometry(),
            material: _StubMaterial(opaque: false),
          )
          ..visible = true
          ..shadowStatic = true
          ..worldTransform.setTranslation(Vector3(0, 1, 0))
          ..worldBounds = Aabb3.minMax(
            Vector3(-0.5, 0.5, -0.5),
            Vector3(0.5, 1.5, 0.5),
          );

    final plan = _plan(cache, [spot], [translucentStatic]);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(cache.hasTextures, isFalse);
  });

  test('displayReferred opaque static material allocates no tile', () {
    final (_, spot) = _spotNode(position: Vector3(0, 6, 0));
    final cache = SpotShadowCache();
    final uiStatic =
        RenderItem(
            geometry: _StubGeometry(),
            material: _StubMaterial(opaque: true, displayReferred: true),
          )
          ..visible = true
          ..shadowStatic = true
          ..worldTransform.setTranslation(Vector3(0, 1, 0))
          ..worldBounds = Aabb3.minMax(
            Vector3(-0.5, 0.5, -0.5),
            Vector3(0.5, 1.5, 0.5),
          );

    final plan = _plan(cache, [spot], [uiStatic]);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(cache.hasTextures, isFalse);
  });

  test(
    'slow sub-tolerance spot motion still triggers rescan once cumulative drift exceeds tolerance',
    () {
      final (node, spot) = _spotNode(position: Vector3(0, 6, 0), range: 10.0);
      final cache = SpotShadowCache();
      // Spot aims along -Y from y = 6 with range = 10, so its far plane sits
      // at y = -4. Place a 1x1x1 static caster just past the far plane
      // (maxY = -4.0 - 5e-5).
      final items = [
        _caster(center: Vector3(0.0, -4.5 - 5e-5, 0.0), shadowStatic: true),
      ];

      final p0 = _plan(cache, [spot], items);
      expect(p0.tiles.single.cached, isFalse);

      // Drift the spot strictly below matrixTolerance (1e-6) on every frame.
      // Without pinning the negative-cache reference matrix to the last scan,
      // every step would hit the fast path and miss the caster indefinitely.
      var becameCached = false;
      for (var step = 1; step <= 500; step++) {
        node.localTransform = Matrix4.translation(
          Vector3(0.0, 6.0 - step * 2e-7, 0.0),
        );
        final p = _plan(cache, [spot], items);
        if (p.tiles.single.cached) {
          becameCached = true;
          break;
        }
      }
      expect(becameCached, isTrue);
    },
  );

  test('SpotLightCodec round-trips cacheStaticShadows through .fscene', () {
    final root = Node();
    final (spotNode, _) = _spotNode(
      castsShadow: true,
      cacheStaticShadows: false,
    );
    root.add(spotNode);

    final text = writeFscene(serializeScene(root));
    expect(text, contains('cacheStaticShadows'));
    final realized = realizeScene(readFscene(text));
    final loaded = realized.children.single.getComponent<SpotLightComponent>();
    expect(loaded, isNotNull);
    expect(loaded!.light.cacheStaticShadows, isFalse);

    // Default (true) omits cacheStaticShadows and restores true on load.
    final defaultRoot = Node();
    final (defaultNode, _) = _spotNode(castsShadow: true);
    defaultRoot.add(defaultNode);
    final defaultText = writeFscene(serializeScene(defaultRoot));
    expect(defaultText, isNot(contains('cacheStaticShadows')));
    final defaultRealized = realizeScene(readFscene(defaultText));
    final defaultLoaded = defaultRealized.children.single
        .getComponent<SpotLightComponent>();
    expect(defaultLoaded!.light.cacheStaticShadows, isTrue);
  });

  test(
    'replacing SpotLight on same SpotLightComponent forces refresh even when shadowRevision matches',
    () {
      final (_, component) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowRefreshMode: ShadowRefreshMode.onDemand,
      );
      final cache = SpotShadowCache();
      final items = [_caster(center: Vector3(0, 1, 0), shadowStatic: false)];

      // Cache initial light at shadowRevision == 1.
      component.light.invalidateShadow();
      expect(component.light.shadowRevision, 1);
      final p1 = _plan(cache, [component], items);
      expect(p1.tiles.single.renderTile, isTrue);
      final p2 = _plan(cache, [component], items);
      expect(p2.tiles.single.renderTile, isFalse);

      // Swap to a new SpotLight with identical parameters and bump its
      // revision to 1 as well: the cache must still force a refresh.
      final replacement = SpotLight(
        castsShadow: true,
        shadowRefreshMode: ShadowRefreshMode.onDemand,
        shadowMapResolution: 512,
        range: 20.0,
      )..invalidateShadow();
      expect(replacement.shadowRevision, 1);
      component.light = replacement;

      final p3 = _plan(cache, [component], items);
      expect(p3.tiles.single.renderTile, isTrue);

      // Steady frame on the replacement light hits cache cleanly.
      final p4 = _plan(cache, [component], items);
      expect(p4.tiles.single.renderTile, isFalse);
    },
  );

  test(
    'in-place instanced mesh mutation and skin swap invalidate static spot cache, joint texture rotation does not',
    () {
      final (_, spot) = _spotNode(position: Vector3(0, 6, 0));
      final cache = SpotShadowCache();
      final sharedInstances = <Matrix4>[Matrix4.identity()];
      final instanced = _caster(center: Vector3(0, 1, 0), shadowStatic: true)
        ..instanceTransforms = sharedInstances
        ..instanceRevision = 1;
      _settle(cache, [spot], [instanced]);

      final p1 = _plan(cache, [spot], [instanced]);
      expect(p1.tiles.single.cached, isTrue);
      expect(p1.tiles.single.renderTile, isTrue);
      final p2 = _plan(cache, [spot], [instanced]);
      expect(p2.tiles.single.renderTile, isFalse);

      // Mutate the same List<Matrix4> in place and bump instanceRevision
      // (mirroring InstancedMeshComponent.refreshRenderItem): signature must
      // change and force a tile refresh.
      sharedInstances.add(Matrix4.translationValues(0.2, 0.0, 0.0));
      instanced.instanceRevision = 2;
      final p3 = _plan(cache, [spot], [instanced]);
      expect(p3.tiles.single.renderTile, isTrue);

      final p4 = _plan(cache, [spot], [instanced]);
      expect(p4.tiles.single.renderTile, isFalse);

      // The joint texture rotates through a ring every frame, so swapping it
      // alone keeps the tile.
      instanced.jointsTexture = _FakeTexture('joints');
      expect(
        _plan(cache, [spot], [instanced]).tiles.single.renderTile,
        isFalse,
      );
      instanced.jointsTexture = _FakeTexture('joints_next');
      expect(
        _plan(cache, [spot], [instanced]).tiles.single.renderTile,
        isFalse,
      );

      // Attaching or swapping the skin invalidates.
      instanced.skin = Skin();
      expect(_plan(cache, [spot], [instanced]).tiles.single.renderTile, isTrue);
      expect(
        _plan(cache, [spot], [instanced]).tiles.single.renderTile,
        isFalse,
      );
    },
  );

  test('a spot moving every frame never scans or caches', () {
    final (node, spot) = _spotNode(position: Vector3(0, 6, 0));
    final cache = SpotShadowCache();
    final items = [_caster(center: Vector3(0, 1, 0), shadowStatic: true)];

    for (var frame = 0; frame < 12; frame++) {
      node.localTransform = Matrix4.translation(Vector3(frame * 0.1, 6, 0));
      final tile = _plan(cache, [spot], items).tiles.single;
      expect(tile.cached, isFalse, reason: 'frame $frame');
      expect(tile.renderTile, isFalse, reason: 'frame $frame');
      expect(cache.entryFor(spot)!.hasEvaluatedStaticSignature, isFalse);
    }
  });

  test('a spot moving every other frame never caches', () {
    final (node, spot) = _spotNode(position: Vector3(0, 6, 0));
    final cache = SpotShadowCache();
    final items = [_caster(center: Vector3(0, 1, 0), shadowStatic: true)];

    for (var frame = 0; frame < 12; frame++) {
      node.localTransform = Matrix4.translation(
        Vector3((frame ~/ 2) * 0.1, 6, 0),
      );
      final tile = _plan(cache, [spot], items).tiles.single;
      expect(tile.cached, isFalse, reason: 'frame $frame');
      expect(tile.renderTile, isFalse, reason: 'frame $frame');
    }
  });

  test(
    'a spot that stops caches on its second still frame and keeps its tile while moving',
    () {
      final (node, spot) = _spotNode(position: Vector3(0, 6, 0));
      final cache = SpotShadowCache();
      final items = [_caster(center: Vector3(0, 1, 0), shadowStatic: true)];
      _settle(cache, [spot], items);
      expect(_plan(cache, [spot], items).tiles.single.renderTile, isTrue);
      final tile = _FakeTexture('kept');
      cache.entryFor(spot)!.tile = tile;

      for (var frame = 1; frame <= 3; frame++) {
        node.localTransform = Matrix4.translation(Vector3(frame * 0.1, 6, 0));
        expect(_plan(cache, [spot], items).tiles.single.cached, isFalse);
        expect(cache.entryFor(spot)!.tile, same(tile));
      }

      // Stopped: the first still frame stays uncached, the second caches.
      expect(_plan(cache, [spot], items).tiles.single.cached, isFalse);
      final cachedPlan = _plan(cache, [spot], items).tiles.single;
      expect(cachedPlan.cached, isTrue);
      expect(cachedPlan.renderTile, isTrue);
      expect(cache.entryFor(spot)!.tile, same(tile));

      final reused = _plan(cache, [spot], items).tiles.single;
      expect(reused.cached, isTrue);
      expect(reused.renderTile, isFalse);
    },
  );

  // Kept last because installGpuBackend replaces the process-wide backend.
  test(
    'disposal, eviction, and resolution change eagerly call releaseTexture',
    () {
      final host = _RecordingGpuHost();
      gpu.installGpuBackend(_FakeGpuBackend(host));

      final (_, spotA) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowMapResolution: 512,
      );
      final (_, spotB) = _spotNode(
        position: Vector3(0, 6, 0),
        shadowMapResolution: 256,
      );
      final cache = SpotShadowCache();
      final items = [_caster(center: Vector3(0, 1, 0), shadowStatic: true)];

      _settle(cache, [spotA, spotB], items);
      _plan(cache, [spotA, spotB], items);
      final tileA = _FakeTexture('spotA_512');
      final tileB = _FakeTexture('spotB_256');
      final depth512 = _FakeTexture('depth_512');
      final depth256 = _FakeTexture('depth_256');
      cache.entryFor(spotA)!.tile = tileA;
      cache.entryFor(spotB)!.tile = tileB;
      cache.tileDepths[512] = depth512;
      cache.tileDepths[256] = depth256;
      expect(cache.hasTextures, isTrue);

      // Resolution change on spotA releases its old tile and unused 512 depth.
      spotA.light.shadowMapResolution = 1024;
      _plan(cache, [spotA, spotB], items);
      expect(host.releasedTextures, containsAll([tileA, depth512]));
      expect(cache.entryFor(spotA)!.tile, isNull);
      expect(cache.tileDepths.containsKey(512), isFalse);

      final tileA1024 = _FakeTexture('spotA_1024');
      final depth1024 = _FakeTexture('depth_1024');
      cache.entryFor(spotA)!.tile = tileA1024;
      cache.tileDepths[1024] = depth1024;

      // Evicting spotB releases its tile and unused 256 depth.
      host.releasedTextures.clear();
      _plan(cache, [spotA], items);
      expect(host.releasedTextures, unorderedEquals([tileB, depth256]));
      expect(cache.entryFor(spotB), isNull);

      // Disposing the cache releases remaining tile and depth textures.
      host.releasedTextures.clear();
      cache.dispose();
      expect(host.releasedTextures, unorderedEquals([tileA1024, depth1024]));
      expect(cache.entryCount, 0);
      expect(cache.hasTextures, isFalse);
    },
  );
}
