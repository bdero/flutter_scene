import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/light.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/shadow_cache.dart';
import 'package:vector_math/vector_math.dart';

final class _FakeTexture extends gpu.Texture {
  _FakeTexture(this.label);

  final String label;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _RecordingGpuHost extends gpu.GpuHost {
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

ShadowCascade cascade(Vector3 center, double radius, double split) =>
    ShadowCascade(
      lightSpaceMatrix: Matrix4.identity(),
      splitDistance: split,
      boxSize: radius * 2.0,
      center: center,
      radius: radius,
    );

List<ShadowCascade> idealCascades({Vector3? offset}) {
  final o = offset ?? Vector3.zero();
  return [
    cascade(Vector3(0, 0, 5) + o, 6.0, 10.0),
    cascade(Vector3(0, 0, 20) + o, 25.0, 45.0),
  ];
}

void main() {
  late DirectionalLight light;
  late DirectionalShadowCache cache;

  setUp(() {
    light = DirectionalLight()
      ..direction = Vector3(0.3, -1.0, 0.2).normalized()
      ..shadowMapResolution = 512;
    cache = DirectionalShadowCache();
  });

  ShadowCachePlan plan(List<ShadowCascade> ideal, {int signature = 1}) =>
      cache.plan(
        light: light,
        lightDirection: light.direction,
        idealCascades: ideal,
        staticSignature: signature,
      );

  test('first frame refreshes every cascade', () {
    final p = plan(idealCascades());
    expect(p.refreshes.length, 2);
    expect(p.cascades.length, 2);
    // Effective boxes carry the slack.
    expect(
      p.cascades[0].boxSize,
      closeTo(6.0 * light.staticShadowSlack * 2.0, 1e-9),
    );
  });

  test('a stable view refreshes nothing and keeps the same matrices', () {
    plan(idealCascades());
    final p = plan(idealCascades());
    expect(p.refreshes, isEmpty);
    final q = plan(idealCascades());
    expect(q.cascades[1].lightSpaceMatrix, p.cascades[1].lightSpaceMatrix);
  });

  test('drift within the slack keeps the cached tiles', () {
    plan(idealCascades());
    // 10% of the small cascade's radius, under the 15% slack.
    final p = plan(idealCascades(offset: Vector3(0.6, 0, 0)));
    expect(p.refreshes, isEmpty);
  });

  test('a wider slack keeps the cached tiles over a longer drift', () {
    light.staticShadowSlack = 2.0;
    final first = plan(idealCascades());
    expect(first.cascades[0].boxSize, closeTo(6.0 * 2.0 * 2.0, 1e-9));
    // 90% of the near cascade's radius, under the doubled tile's slack.
    expect(plan(idealCascades(offset: Vector3(5.4, 0, 0))).refreshes, isEmpty);
  });

  test('a slack below the minimum still leaves the tiles room', () {
    light.staticShadowSlack = 0.5;
    expect(
      plan(idealCascades()).cascades[0].boxSize,
      closeTo(6.0 * 1.05 * 2.0, 1e-9),
    );
  });

  test('changing slack refits existing tiles, including on demand', () {
    for (final mode in ShadowRefreshMode.values) {
      light
        ..shadowRefreshMode = mode
        ..staticShadowSlack = 1.15;
      plan(idealCascades());
      light.staticShadowSlack = 2.0;
      final wider = plan(idealCascades(offset: Vector3(5, 0, 0)));
      expect(wider.refreshes, hasLength(2));
      expect(wider.cascades.first.boxSize, closeTo(24.0, 1e-9));
      light.staticShadowSlack = 1.1;
      expect(plan(idealCascades()).refreshes, hasLength(2));
    }
  });

  test('non-finite slack falls back to the default without churn', () {
    expect(light.staticShadowSlack, 1.15);
    plan(idealCascades());
    for (final bad in [double.nan, double.infinity, double.negativeInfinity]) {
      light.staticShadowSlack = bad;
      expect(plan(idealCascades()).refreshes, isEmpty);
    }
  });

  test('drift past the slack re-renders the cascade that no longer fits', () {
    plan(idealCascades());
    // 20% of the near cascade's radius (over the slack), but only 4.8% of
    // the far cascade's.
    final p = plan(idealCascades(offset: Vector3(1.2, 0, 0)));
    expect(p.refreshes.length, 1);
    expect(p.refreshes.single.cascadeIndex, 0);
  });

  test('content changes refresh amortized, nearest cascade first', () {
    plan(idealCascades());
    final p1 = plan(idealCascades(), signature: 2);
    expect(p1.refreshes.length, DirectionalShadowCache.maxAmortizedRefreshes);
    expect(p1.refreshes.first.cascadeIndex, 0);
    final p2 = plan(idealCascades(), signature: 2);
    expect(p2.refreshes.length, 1);
    expect(p2.refreshes.first.cascadeIndex, 1);
    final p3 = plan(idealCascades(), signature: 2);
    expect(p3.refreshes, isEmpty);
  });

  test('a small light turn refreshes amortized, nearest cascade first', () {
    plan(idealCascades());
    // A 2 degree step, inside the lag tolerance.
    light.direction = Quaternion.axisAngle(
      Vector3(0, 0, 1),
      2.0 * degrees2Radians,
    ).rotated(light.direction);
    final p1 = plan(idealCascades());
    expect(p1.refreshes.length, DirectionalShadowCache.maxAmortizedRefreshes);
    expect(p1.refreshes.single.cascadeIndex, 0);
    // The far cascade still samples through its old matrix.
    final oldFar = Matrix4.copy(p1.cascades[1].lightSpaceMatrix);
    final p2 = plan(idealCascades());
    expect(p2.refreshes.single.cascadeIndex, 1);
    expect(p2.cascades[1].lightSpaceMatrix, isNot(oldFar));
    expect(plan(idealCascades()).refreshes, isEmpty);
  });

  test('a large light turn re-renders everything', () {
    plan(idealCascades());
    light.direction = Vector3(-0.5, -1.0, 0.1).normalized();
    final p = plan(idealCascades());
    expect(p.refreshes.length, 2);
  });

  test('a resolution change rebuilds everything', () {
    plan(idealCascades());
    light.shadowMapResolution = 1024;
    final p = plan(idealCascades());
    expect(p.refreshes.length, 2);
  });

  test('a shadow-caster channel change rebuilds everything', () {
    plan(idealCascades());
    expect(plan(idealCascades()).refreshes, isEmpty);
    light.shadowCasterChannelMask = 0x0F;
    expect(plan(idealCascades()).refreshes.length, 2);
  });

  test(
    'resolution change, cascade shrink, and dispose eagerly release textures',
    () {
      final host = _RecordingGpuHost();
      gpu.installGpuBackend(_FakeGpuBackend(host));

      final p1 = plan(idealCascades());
      final tile0 = _FakeTexture('c0');
      final tile1 = _FakeTexture('c1');
      final depth = _FakeTexture('depth');
      p1.entries[0].tile = tile0;
      p1.entries[1].tile = tile1;
      cache.tileDepth = depth;

      // Shrinking cascade count releases only the trimmed cascade tile.
      final pShrink = plan([idealCascades().first]);
      expect(host.releasedTextures, [tile1]);
      expect(pShrink.entries.length, 1);

      // Changing resolution releases remaining tiles and depth.
      host.releasedTextures.clear();
      light.shadowMapResolution = 1024;
      final pResize = plan(idealCascades());
      expect(host.releasedTextures, unorderedEquals([tile0, depth]));
      expect(cache.tileDepth, isNull);

      // Disposing releases every active tile and depth.
      final next0 = _FakeTexture('next0');
      final next1 = _FakeTexture('next1');
      final nextDepth = _FakeTexture('nextDepth');
      pResize.entries[0].tile = next0;
      pResize.entries[1].tile = next1;
      cache.tileDepth = nextDepth;

      host.releasedTextures.clear();
      cache.dispose();
      expect(host.releasedTextures, unorderedEquals([next0, next1, nextDepth]));
      expect(cache.tileDepth, isNull);
    },
  );
}
