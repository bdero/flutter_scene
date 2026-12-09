import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter_scene/scene.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/fscene/realize/realize.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/point_shadow.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/render_scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/shadow_cache.dart';
import 'package:vector_math/vector_math.dart';

import '../support/gpu_available.dart';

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
  @override
  bool get drawsOpaque => true;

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
}) {
  final item = RenderItem(geometry: _StubGeometry(), material: _StubMaterial())
    ..visible = true
    ..shadowStatic = shadowStatic
    ..lightChannelMask = lightChannelMask;
  _moveCaster(item, center);
  return item;
}

void _moveCaster(RenderItem item, Vector3 center) {
  item.worldTransform.setTranslation(center);
  item.worldBounds = Aabb3.minMax(
    center - Vector3.all(0.5),
    center + Vector3.all(0.5),
  );
}

(Node, PointLightComponent) _pointNode({
  Vector3? position,
  bool cacheStaticShadows = true,
  int shadowMapResolution = 256,
  int shadowCasterChannelMask = 0xFF,
  double range = 10.0,
}) {
  final node = Node(
    localTransform: Matrix4.translation(position ?? Vector3(0, 3, 0)),
  );
  final light = PointLight(
    castsShadow: true,
    cacheStaticShadows: cacheStaticShadows,
    shadowMapResolution: shadowMapResolution,
    shadowCasterChannelMask: shadowCasterChannelMask,
    range: range,
  );
  final component = PointLightComponent(light);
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

PointShadowCachePlan _plan(
  PointShadowCache cache,
  List<PointLightComponent> points,
  List<RenderItem> items, {
  List<int>? tileResolutions,
}) {
  final frame = collectPointShadows(points)!;
  final hasStatic = items.any(
    (i) => i.shadowStatic && i.castsShadows && i.visible,
  );
  return cache.plan(
    pointShadows: frame,
    items: items,
    hasStaticShadowCasters: hasStatic,
    staticSignature: _staticSignature(items),
    tileResolutions: tileResolutions,
  );
}

/// Plans the frames a still light waits before caching, expecting each to
/// render uncached.
void _settle(
  PointShadowCache cache,
  List<PointLightComponent> points,
  List<RenderItem> items,
) {
  for (var i = 0; i < PointShadowCache.stillFramesBeforeCaching; i++) {
    final plan = _plan(cache, points, items);
    for (final tile in plan.tiles) {
      expect(tile.cached, isFalse);
    }
  }
}

/// A floor and a static box under a shadow-casting point light, never paced,
/// so every render encodes its frame.
Scene _litScene() {
  Node box(Vector3 at) => Node(
    mesh: Mesh(
      CuboidGeometry(Vector3.all(0.6)),
      PhysicallyBasedMaterial()..roughnessFactor = 1.0,
    ),
    localTransform: Matrix4.translation(at),
  )..shadowStatic = true;
  return Scene()
    ..maxGpuFramesInFlight = 0
    ..add(
      Node(
        mesh: Mesh(
          PlaneGeometry(width: 8, depth: 8),
          PhysicallyBasedMaterial()..roughnessFactor = 1.0,
        ),
      )..shadowStatic = true,
    )
    ..add(box(Vector3(0.6, 0.3, 0)))
    ..add(
      Node(localTransform: Matrix4.translation(Vector3(0, 2, 0)))..addComponent(
        PointLightComponent(
          PointLight(intensity: 20, range: 8, castsShadow: true),
        ),
      ),
    );
}

/// Renders [scene] from a camera orbiting a little further each [frame] and
/// returns the frame's shadow pass draws.
int _shadowDraws(Scene scene, int frame) {
  final angle = frame * 0.2;
  final recorder = ui.PictureRecorder();
  scene.render(
    PerspectiveCamera(
      position: Vector3(4 * math.sin(angle), 3, 4 * math.cos(angle)),
      target: Vector3.zero(),
    ),
    ui.Canvas(recorder),
    viewport: const ui.Rect.fromLTWH(0, 0, 64, 64),
    pixelRatio: 1.0,
  );
  recorder.endRecording().dispose();
  var draws = 0;
  for (final view in scene.renderStats.latest!.views) {
    for (final pass in view.passes) {
      if (pass.name == 'ShadowPass') draws += pass.counters.draws;
    }
  }
  return draws;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final noGpu = gpuAvailable()
      ? null
      : 'Requires a GPU device: --enable-impeller --enable-flutter-gpu.';

  test('PointLight caches static shadows by default', () {
    expect(PointLight().cacheStaticShadows, isTrue);
  });

  test('scene with no static casters allocates no tile', () {
    final (_, point) = _pointNode();
    final cache = PointShadowCache();
    final dynamicOnly = [
      _caster(center: Vector3(0, 1, 0), shadowStatic: false),
    ];

    final plan = _plan(cache, [point], dynamicOnly);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(plan.tiles.single.entry, isNull);
    expect(cache.entryCount, 0);
    expect(cache.hasTextures, isFalse);
  });

  test('static caster out of range allocates no tile', () {
    final (_, point) = _pointNode(range: 5.0);
    final cache = PointShadowCache();
    final farStatic = [_caster(center: Vector3(50, 0, 0))];
    _settle(cache, [point], farStatic);

    final plan = _plan(cache, [point], farStatic);
    expect(plan.hasCachedTiles, isFalse);
    expect(plan.tiles.single.cached, isFalse);
    expect(plan.tiles.single.entry, isNull);
    expect(cache.hasTextures, isFalse);

    // A steady frame hits the tile-free negative cache.
    final plan2 = _plan(cache, [point], farStatic);
    expect(plan2.tiles.single.cached, isFalse);
    expect(cache.entryFor(point)!.hasEvaluatedStaticSignature, isTrue);
    expect(cache.hasTextures, isFalse);
  });

  test(
    'static caster in range renders once, then reuses the faces while a dynamic caster moves',
    () {
      final (_, point) = _pointNode();
      final cache = PointShadowCache();
      final dynamicItem = _caster(
        center: Vector3(1, 1, 0),
        shadowStatic: false,
      );
      final items = [_caster(center: Vector3(0, 1, 0)), dynamicItem];
      _settle(cache, [point], items);

      final p1 = _plan(cache, [point], items);
      expect(p1.hasCachedTiles, isTrue);
      expect(p1.tiles.single.cached, isTrue);
      expect(p1.tiles.single.renderTile, isTrue);
      expect(p1.refreshCount, 1);
      expect(cache.entryCount, 1);

      final p2 = _plan(cache, [point], items);
      expect(p2.tiles.single.cached, isTrue);
      expect(p2.tiles.single.renderTile, isFalse);
      expect(p2.refreshCount, 0);

      // Dynamic casters draw on top of the replayed faces every frame.
      _moveCaster(dynamicItem, Vector3(-1, 2, 1));
      final p3 = _plan(cache, [point], items);
      expect(p3.tiles.single.cached, isTrue);
      expect(p3.tiles.single.renderTile, isFalse);
    },
  );

  test(
    'invalidates on position, range, near plane, resolution, caster faces, channel mask, static casters, and toggle',
    () {
      final (node, point) = _pointNode();
      final cache = PointShadowCache();
      final staticItem = _caster(center: Vector3(0, 1, 0));
      final items = [staticItem];
      _settle(cache, [point], items);

      void expectRefreshOnce(String reason) {
        expect(
          _plan(cache, [point], items).tiles.single.renderTile,
          isTrue,
          reason: reason,
        );
        expect(
          _plan(cache, [point], items).tiles.single.renderTile,
          isFalse,
          reason: reason,
        );
      }

      expectRefreshOnce('first cached frame');

      // The light moves: uncached until it holds still again.
      node.localTransform = Matrix4.translation(Vector3(0.5, 3, 0));
      _settle(cache, [point], items);
      expectRefreshOnce('position');

      point.light.range = 8.0;
      _settle(cache, [point], items);
      expectRefreshOnce('range');

      point.light.shadowNear = 0.2;
      _settle(cache, [point], items);
      expectRefreshOnce('near plane');

      point.light.shadowMapResolution = 512;
      expectRefreshOnce('resolution');

      point.light.shadowCasterFaces = ShadowCasterFaces.back;
      expectRefreshOnce('caster faces');

      point.light.shadowCasterChannelMask = 0x0F;
      expectRefreshOnce('channel mask');

      _moveCaster(staticItem, Vector3(0.25, 1, 0));
      expectRefreshOnce('static caster moved in range');

      // Disabling cacheStaticShadows evicts the entry and goes uncached.
      point.light.cacheStaticShadows = false;
      final offPlan = _plan(cache, [point], items);
      expect(offPlan.tiles.single.cached, isFalse);
      expect(cache.entryCount, 0);
    },
  );

  test('a static change out of range keeps the cached faces', () {
    final (_, point) = _pointNode(range: 5.0);
    final cache = PointShadowCache();
    final far = _caster(center: Vector3(40, 0, 0));
    final items = [_caster(center: Vector3(0, 1, 0)), far];
    _settle(cache, [point], items);
    expect(_plan(cache, [point], items).tiles.single.renderTile, isTrue);

    // The scene's static signature changes, but not within this light's reach.
    _moveCaster(far, Vector3(41, 0, 0));
    final plan = _plan(cache, [point], items);
    expect(plan.tiles.single.cached, isTrue);
    expect(plan.tiles.single.renderTile, isFalse);
  });

  test('channel scoping and slot reordering keep the other light cached', () {
    final (_, pointA) = _pointNode(shadowCasterChannelMask: 0x01);
    final (_, pointB) = _pointNode(shadowCasterChannelMask: 0x02);
    final cache = PointShadowCache();
    final casterB = _caster(center: Vector3(0, 2, 1), lightChannelMask: 0x02);
    final items = [
      _caster(center: Vector3(0, 1, 0), lightChannelMask: 0x01),
      casterB,
    ];
    _settle(cache, [pointA, pointB], items);

    final p1 = _plan(cache, [pointA, pointB], items);
    expect(p1.tiles[0].renderTile, isTrue);
    expect(p1.tiles[1].renderTile, isTrue);

    // Moving casterB (channel 2) refreshes pointB only.
    _moveCaster(casterB, Vector3(0.5, 2, 1));
    final p2 = _plan(cache, [pointA, pointB], items);
    expect(p2.tiles[0].renderTile, isFalse);
    expect(p2.tiles[1].renderTile, isTrue);

    // Reordering the slots keeps both entries.
    final p3 = _plan(cache, [pointB, pointA], items);
    expect(p3.tiles[0].renderTile, isFalse);
    expect(p3.tiles[1].renderTile, isFalse);
  });

  test('a light moving every frame never scans or caches', () {
    final (node, point) = _pointNode();
    final cache = PointShadowCache();
    final items = [_caster(center: Vector3(0, 1, 0))];

    for (var frame = 0; frame < 12; frame++) {
      node.localTransform = Matrix4.translation(Vector3(frame * 0.1, 3, 0));
      final tile = _plan(cache, [point], items).tiles.single;
      expect(tile.cached, isFalse, reason: 'frame $frame');
      expect(tile.renderTile, isFalse, reason: 'frame $frame');
      expect(cache.entryFor(point)!.hasEvaluatedStaticSignature, isFalse);
    }
  });

  test(
    'a light that stops caches on its second still frame and keeps its tiles while moving',
    () {
      final (node, point) = _pointNode();
      final cache = PointShadowCache();
      final items = [_caster(center: Vector3(0, 1, 0))];
      _settle(cache, [point], items);
      expect(_plan(cache, [point], items).tiles.single.renderTile, isTrue);
      final kept = [_FakeTexture('faces 0-3'), _FakeTexture('faces 4-5')];
      cache.entryFor(point)!.tiles.setAll(0, kept);

      for (var frame = 1; frame <= 3; frame++) {
        node.localTransform = Matrix4.translation(Vector3(frame * 0.1, 3, 0));
        expect(_plan(cache, [point], items).tiles.single.cached, isFalse);
        expect(cache.entryFor(point)!.tiles, kept);
      }

      // Stopped: the first still frame stays uncached, the second caches.
      expect(_plan(cache, [point], items).tiles.single.cached, isFalse);
      final cachedPlan = _plan(cache, [point], items).tiles.single;
      expect(cachedPlan.cached, isTrue);
      expect(cachedPlan.renderTile, isTrue);
      expect(cache.entryFor(point)!.tiles, kept);

      final reused = _plan(cache, [point], items).tiles.single;
      expect(reused.cached, isTrue);
      expect(reused.renderTile, isFalse);
    },
  );

  test('the planned atlas tile edge sizes the cached faces', () {
    final (_, point) = _pointNode(shadowMapResolution: 512);
    final cache = PointShadowCache();
    final items = [_caster(center: Vector3(0, 1, 0))];
    _settle(cache, [point], items);

    // A tile's edge is twice the face resolution.
    final full = _plan(cache, [point], items).tiles.single;
    expect(full.tileResolution, 1024);
    expect(full.renderTile, isTrue);

    // An overflowing atlas halves the tile, so the faces render again.
    final halved = _plan(
      cache,
      [point],
      items,
      tileResolutions: const [512],
    ).tiles.single;
    expect(halved.tileResolution, 512);
    expect(halved.renderTile, isTrue);
  });

  test('PointLightCodec round-trips cacheStaticShadows through .fscene', () {
    final root = Node();
    final (pointNode, _) = _pointNode(cacheStaticShadows: false);
    root.add(pointNode);

    final text = writeFscene(serializeScene(root));
    expect(text, contains('cacheStaticShadows'));
    final loaded = realizeScene(
      readFscene(text),
    ).children.single.getComponent<PointLightComponent>();
    expect(loaded!.light.cacheStaticShadows, isFalse);

    // Default (true) omits cacheStaticShadows and restores true on load.
    final defaultRoot = Node();
    final (defaultNode, _) = _pointNode();
    defaultRoot.add(defaultNode);
    final defaultText = writeFscene(serializeScene(defaultRoot));
    expect(defaultText, isNot(contains('cacheStaticShadows')));
    final defaultLoaded = realizeScene(
      readFscene(defaultText),
    ).children.single.getComponent<PointLightComponent>();
    expect(defaultLoaded!.light.cacheStaticShadows, isTrue);
  });

  test('a still point light stops drawing its static casters while the camera '
      'moves, and Scene.dispose releases its faces', () async {
    await Scene.initializeStaticResources();
    final scene = _litScene();
    final draws = [
      for (var frame = 0; frame < 6; frame++) _shadowDraws(scene, frame),
    ];
    expect(scene.debugHeldHistoryTargets, contains('pointShadowCache'));
    scene.dispose();
    expect(scene.debugHeldHistoryTargets, isNot(contains('pointShadowCache')));

    // Uncached while the light settles, then the faces only replay: one
    // copy per atlas tile.
    expect(draws[0], greaterThan(kPointShadowTilesPerLight), reason: '$draws');
    expect(draws.sublist(3), everyElement(kPointShadowTilesPerLight));
  }, skip: noGpu);

  // Kept last because installGpuBackend replaces the process-wide backend.
  test(
    'disposal, eviction, and resolution change eagerly call releaseTexture',
    () {
      final host = _RecordingGpuHost();
      gpu.installGpuBackend(_FakeGpuBackend(host));

      final (_, pointA) = _pointNode(shadowMapResolution: 256);
      final (_, pointB) = _pointNode(shadowMapResolution: 128);
      final cache = PointShadowCache();
      final items = [_caster(center: Vector3(0, 1, 0))];

      _settle(cache, [pointA, pointB], items);
      _plan(cache, [pointA, pointB], items);
      final facesA = [_FakeTexture('A 0-3'), _FakeTexture('A 4-5')];
      final facesB = [_FakeTexture('B 0-3'), _FakeTexture('B 4-5')];
      final depths512 = [_FakeTexture('512x512'), _FakeTexture('512x256')];
      final depths256 = [_FakeTexture('256x256'), _FakeTexture('256x128')];
      cache.entryFor(pointA)!.tiles.setAll(0, facesA);
      cache.entryFor(pointB)!.tiles.setAll(0, facesB);
      cache.tileDepths[(512, 512)] = depths512[0];
      cache.tileDepths[(512, 256)] = depths512[1];
      cache.tileDepths[(256, 256)] = depths256[0];
      cache.tileDepths[(256, 128)] = depths256[1];
      expect(cache.hasTextures, isTrue);

      // A resolution change releases pointA's faces and their unused depths.
      pointA.light.shadowMapResolution = 512;
      _plan(cache, [pointA, pointB], items);
      expect(host.releasedTextures, unorderedEquals([...facesA, ...depths512]));
      expect(cache.entryFor(pointA)!.tiles, [null, null]);

      final facesA1024 = [_FakeTexture('A2 0-3'), _FakeTexture('A2 4-5')];
      final depth1024 = _FakeTexture('1024x1024');
      cache.entryFor(pointA)!.tiles.setAll(0, facesA1024);
      cache.tileDepths[(1024, 1024)] = depth1024;

      // Evicting pointB releases its faces and their unused depths.
      host.releasedTextures.clear();
      _plan(cache, [pointA], items);
      expect(host.releasedTextures, unorderedEquals([...facesB, ...depths256]));
      expect(cache.entryFor(pointB), isNull);

      // Disposing the cache releases everything left.
      host.releasedTextures.clear();
      cache.dispose();
      expect(
        host.releasedTextures,
        unorderedEquals([...facesA1024, depth1024]),
      );
      expect(cache.entryCount, 0);
      expect(cache.hasTextures, isFalse);
    },
  );
}
