// Covers PunctualLightBuffer.packLights: the data-texture texel layout (which
// must match FetchPunctualTexel's column reads in material_lighting.glsl), the
// color-times-intensity premultiply, the inverse-range encoding, the spot cone
// scale/offset, and that the selected primary directional light is skipped.

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_scene/scene.dart';
import 'package:scene_3d/src/generated_assets/lighting_features.dart';
import 'package:scene_3d/src/render/point_shadow.dart';
import 'package:scene_3d/src/render/gi_scene.dart';
import 'package:scene_3d/src/render/punctual_lights.dart';
import 'package:scene_3d/src/render/render_scene.dart';
import 'package:scene_3d/src/render/shadow_atlas_layout.dart';
import 'package:scene_3d/src/render/spot_shadow.dart';
import 'package:scene_core/src/base/foundation.dart' show debugPrintSink;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

// Floats per light row (12 RGBA32F texels). Kept local to the test so a change
// to the layout has to be reflected here on purpose.
const int _floatsPerLight = 48;

PointLightComponent _pointAt(Vector3 position, PointLight light) {
  final node = Node(localTransform: Matrix4.translation(position));
  final component = PointLightComponent(light);
  node.addComponent(component);
  return component;
}

SpotLightComponent _spotAt(Vector3 position, SpotLight light) {
  final node = Node(localTransform: Matrix4.translation(position));
  final component = SpotLightComponent(light);
  node.addComponent(component);
  return component;
}

DirectionalLightComponent _directional(DirectionalLight light) {
  final node = Node();
  final component = DirectionalLightComponent(light);
  node.addComponent(component);
  return component;
}

void main() {
  group('PunctualLightBuffer.packLights', () {
    test('aimed directional component normalizes its local direction', () {
      final node = Node();
      final component = DirectionalLightComponent.aimed(
        DirectionalLight(),
        Vector3(0, 0, 4),
      );
      node.addComponent(component);

      expect(component.worldDirection, Vector3(0, 0, 1));
    });

    test('default directional component rejects a custom light direction', () {
      expect(
        () => DirectionalLightComponent(
          DirectionalLight(direction: Vector3(1, 0, 0)),
        ),
        throwsAssertionError,
      );
    });

    test('cloning does not revalidate a mounted directional component', () {
      final light = DirectionalLight();
      final node = Node()..addComponent(DirectionalLightComponent(light));
      light.direction.setValues(-1, -1, 0);

      expect(() => node.clone(), returnsNormally);
    });

    test('packs a point light into row 0 with premultiplied color', () {
      final (floats, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [
          _pointAt(
            Vector3(1.0, 2.0, 3.0),
            PointLight(
              color: Vector3(0.5, 0.6, 0.7),
              intensity: 2.0,
              range: 10,
            ),
          ),
        ],
        spots: const [],
      );
      expect(count, 1);
      // Texel 0: position.xyz, type (1 = point).
      expect(floats[0], 1.0);
      expect(floats[1], 2.0);
      expect(floats[2], 3.0);
      expect(floats[3], 1.0);
      // Texel 1: color * intensity, inverse range.
      expect(floats[4], closeTo(1.0, 1e-6));
      expect(floats[5], closeTo(1.2, 1e-6));
      expect(floats[6], closeTo(1.4, 1e-6));
      expect(floats[7], closeTo(0.1, 1e-6));
      // Texel 3.z: the physical inverse-square exponent by default.
      expect(floats[14], closeTo(2.0, 1e-6));
    });

    test('packs the falloff exponent into texel 3.z, clamped at zero', () {
      final (floats, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [_pointAt(Vector3.zero(), PointLight(falloffExponent: 1.3))],
        spots: [
          _spotAt(Vector3.zero(), SpotLight(falloffExponent: -1.0)),
          _spotAt(Vector3.zero(), SpotLight(falloffExponent: 0.0)),
        ],
      );
      expect(floats[14], closeTo(1.3, 1e-6));
      // A negative exponent clamps to 0, and 0 (no distance falloff) is kept.
      expect(floats[_floatsPerLight + 14], 0.0);
      expect(floats[2 * _floatsPerLight + 14], 0.0);
    });

    test('packs the source radius into texel 3.w, clamped at zero', () {
      final (floats, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [_pointAt(Vector3.zero(), PointLight(radius: 0.05))],
        spots: [
          _spotAt(Vector3.zero(), SpotLight(radius: -1.0)),
          _spotAt(Vector3.zero(), SpotLight(radius: 0.2)),
        ],
      );
      expect(floats[15], closeTo(0.05, 1e-6));
      expect(floats[_floatsPerLight + 15], 0.0);
      expect(floats[2 * _floatsPerLight + 15], closeTo(0.2, 1e-6));
    });

    test('a light profile rides after the lights, named by texel 11.x', () {
      final profile = LightProfile([1, 0.5, 0]);
      final (params, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [
          _pointAt(
            Vector3(0, 2, 0),
            PointLight(profile: profile, radius: 0.25),
          ),
          _pointAt(Vector3.zero(), PointLight(profile: profile)),
          _pointAt(Vector3.zero(), PointLight()),
        ],
        spots: const [],
      );
      const row = _floatsPerLight;
      expect(count, 3);
      // Three light rows, then one shared round profile of two rows.
      expect(params.length, (3 + 2) * row);
      expect(params[44], 3.0, reason: 'the first light names row 3');
      expect(params[row + 44], 3.0, reason: 'a shared profile is packed once');
      expect(params[2 * row + 44], -1.0, reason: 'no profile');
      // The type carries a quarter for a light whose texel 11 is worth reading.
      expect(params[3], 1.25);
      expect(params[row + 3], 1.25);
      expect(params[2 * row + 3], 1.0);
      // The source radius keeps texel 3.w.
      expect(params[15], closeTo(0.25, 1e-6));
      expect(params.sublist(8, 11), [0, -1, 0], reason: 'the axis');
      expect(params.sublist(45, 48), [0, 0, 0], reason: 'round');
      expect(params.sublist(3 * row), profile.packed);
    });

    test('a lopsided profile turns with the node', () {
      final node = Node(
        localTransform: Matrix4.rotationY(math.pi / 2)
          ..scaleByDouble(2, 2, 2, 1),
      )..addComponent(PointLightComponent(PointLight(profile: _lopsided())));
      final (params, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [node.getComponent<PointLightComponent>()!],
        spots: const [],
      );
      expect(params.length, (1 + 2 * 32) * _floatsPerLight);
      expect(params[9], closeTo(-1, 1e-6));
      // Azimuth 0, the node's +Z, turned a quarter about Y is +X.
      expect(params[45], closeTo(1, 1e-6));
      expect(params[46], closeTo(0, 1e-6));
      expect(params[47], closeTo(0, 1e-6));
    });

    test('a spot names its profile; directional and area rows have none', () {
      final (params, count) = PunctualLightBuffer.packLights(
        directionals: [
          _directional(DirectionalLight()),
          _directional(DirectionalLight()),
        ],
        points: const [],
        spots: [
          _spotAt(
            Vector3.zero(),
            SpotLight(direction: Vector3(0, 0, 2), profile: _lopsided()),
          ),
        ],
        areas: [
          (Node()..addComponent(RectAreaLightComponent(RectAreaLight())))
              .getComponent<RectAreaLightComponent>()!,
        ],
      );
      const row = _floatsPerLight;
      // The second directional (the first is the primary), the spot, the area
      // light, then the profile.
      expect(count, 3);
      expect(params[44], -1.0, reason: 'directional');
      expect(params[row + 44], 3.0, reason: 'spot');
      expect(params[row + 3], 2.25, reason: 'a spot with a profile');
      expect([params[3], params[2 * row + 3]], [0.0, 3.0]);
      expect(params[2 * row + 44], -1.0, reason: 'area');
      expect(params[row + 10], closeTo(1, 1e-6), reason: 'the unit axis');
      // Aimed along +Z, azimuth 0 turns from +Z to +Y.
      expect(params[row + 46], closeTo(1, 1e-6));
    });

    test('traced lighting finds every light and its profile', () {
      final round = LightProfile([1, 0.5]);
      final lopsided = _lopsided();
      final scene = RenderScene();
      for (final (x, profile) in [(1.0, round), (2.0, null), (3.0, lopsided)]) {
        scene.addPointLight(
          _pointAt(Vector3(x, 0, 0), PointLight(profile: profile)),
        );
      }
      final (lights, count) = GiScene.packLights(scene);
      expect(count, 3);
      double at(int light, int float) => lights[light * kGiLightStride + float];
      expect([for (var i = 0; i < 3; i++) at(i, 0)], [1.0, 2.0, 3.0]);
      expect(at(1, 16), -1.0, reason: 'no profile');
      List<double> profileOf(int light, int length) {
        final start = at(light, 16).toInt() * 4;
        return lights.sublist(start, start + length);
      }

      expect(profileOf(0, round.packed.length), round.packed);
      expect(profileOf(2, lopsided.packed.length), lopsided.packed);
      expect(at(2, 19), closeTo(1, 1e-6), reason: 'azimuth 0 is +Z');
    });

    test('light profiles stop at the row budget and say so once', () {
      final messages = <String?>[];
      final sink = debugPrintSink;
      debugPrintSink = messages.add;
      addTearDown(() => debugPrintSink = sink);
      const row = _floatsPerLight;

      final (params, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [
          for (var i = 0; i < 33; i++)
            _pointAt(Vector3.zero(), PointLight(profile: _lopsided())),
        ],
        spots: const [],
      );
      // 33 lights, the 31 lopsided profiles that fit at 64 rows each, and the
      // last two packed round at 2 rows each.
      expect(params.length, (33 + 31 * 64 + 2 * 2) * row);
      expect(params.length ~/ row, lessThanOrEqualTo(kMaxPunctualParamRows));
      expect(params[30 * row + 47], 1.0, reason: 'the last lopsided one');
      expect(params[31 * row + 44], 33.0 + 31 * 64);
      expect(params.sublist(31 * row + 45, 31 * row + 48), [0, 0, 0]);
      expect(params[32 * row + 44], 33.0 + 31 * 64 + 2);
      expect(params[32 * row + 3], 1.25);

      // With one row to spare not even a round profile fits, so the light
      // draws without it.
      final (crowded, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [
          _pointAt(Vector3.zero(), PointLight(profile: LightProfile([1, 0]))),
          for (var i = 1; i < kMaxPunctualParamRows - 1; i++)
            _pointAt(Vector3.zero(), PointLight()),
        ],
        spots: const [],
      );
      expect(count, kMaxPunctualParamRows - 1);
      expect(crowded.length, count * row);
      expect(crowded[3], 1.0);
      expect(crowded[44], -1.0);

      expect(
        messages.where((m) => m!.contains('$kMaxPunctualParamRows rows')),
        hasLength(1),
      );
    });

    test('a build without light profiles packs none', () {
      final points = [
        _pointAt(Vector3.zero(), PointLight(profile: LightProfile([1, 0]))),
      ];
      expect(lightProfilesCompiledIn(points, const []), isTrue);
      expect(
        lightProfilesCompiledIn(
          points,
          const [],
          compiledOut: {LightingFeature.lightProfiles},
        ),
        isFalse,
      );
      final (params, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: points,
        spots: const [],
        lightProfiles: false,
      );
      expect(params.length, _floatsPerLight);
      expect(params[3], 1.0);
      expect(params[44], -1.0);
    });

    test('an infinite-range point light encodes inverse range 0', () {
      final (floats, _) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [_pointAt(Vector3.zero(), PointLight())],
        spots: const [],
      );
      expect(floats[7], 0.0);
    });

    test('packs a spot light with the precomputed cone scale and offset', () {
      final (floats, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: const [],
        spots: [
          _spotAt(
            Vector3(4.0, 0.0, 0.0),
            SpotLight(
              direction: Vector3(0.0, -1.0, 0.0),
              innerConeAngle: 0.0,
              outerConeAngle: math.pi / 4.0,
            ),
          ),
        ],
      );
      expect(count, 1);
      // Texel 0: position + type (2 = spot).
      expect(floats[0], 4.0);
      expect(floats[3], 2.0);
      // Texel 2: direction + angular scale.
      expect(floats[8], closeTo(0.0, 1e-6));
      expect(floats[9], closeTo(-1.0, 1e-6));
      expect(floats[10], closeTo(0.0, 1e-6));
      final cosOuter = math.cos(math.pi / 4.0);
      final scale = 1.0 / (1.0 - cosOuter); // cos(inner=0) = 1
      expect(floats[11], closeTo(scale, 1e-6));
      // Texel 3: angular offset.
      expect(floats[12], closeTo(-cosOuter * scale, 1e-6));
    });

    test('skips the selected directional light and packs the rest', () {
      final first = _directional(DirectionalLight());
      final primary = _directional(
        DirectionalLight(color: Vector3(1.0, 1.0, 1.0), intensity: 3.0),
      );
      final (floats, count) = PunctualLightBuffer.packLights(
        directionals: [first, primary],
        primaryDirectional: primary,
        points: const [],
        spots: const [],
      );
      expect(count, 1);
      // The non-primary first light is retained as an additional directional.
      expect(floats[3], 0.0);
      expect(floats[4], closeTo(3.0, 1e-6));
      expect(floats[8], closeTo(0.0, 1e-6));
      expect(floats[10], closeTo(-1.0, 1e-6));
    });

    test('a lone directional light packs nothing', () {
      final (_, count) = PunctualLightBuffer.packLights(
        directionals: [_directional(DirectionalLight())],
        points: const [],
        spots: const [],
      );
      expect(count, 0);
    });

    test('point and spot lights share the row order', () {
      final (floats, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: [_pointAt(Vector3(1.0, 0.0, 0.0), PointLight())],
        spots: [_spotAt(Vector3(0.0, 5.0, 0.0), SpotLight())],
      );
      expect(count, 2);
      // Row 0 is the point light, row 1 the spot.
      expect(floats[3], 1.0);
      expect(floats[_floatsPerLight + 3], 2.0);
      expect(floats[_floatsPerLight + 1], 5.0);
    });
  });

  group('directional-light selection', () {
    test('priority wins over strength', () {
      final strong = _directional(DirectionalLight(intensity: 100));
      final preferred = _directional(
        DirectionalLight(intensity: 1, priority: 2),
      );
      final renderScene = RenderScene()
        ..addDirectionalLight(strong)
        ..addDirectionalLight(preferred);

      expect(renderScene.primaryDirectionalLight, same(preferred));
    });

    test('strength breaks equal-priority ties', () {
      final dim = _directional(DirectionalLight(intensity: 1));
      final bright = _directional(DirectionalLight(intensity: 3));
      final renderScene = RenderScene()
        ..addDirectionalLight(dim)
        ..addDirectionalLight(bright);

      expect(renderScene.primaryDirectionalLight, same(bright));
    });

    test('a hidden node\'s directional light stops contributing', () {
      final visible = _directional(DirectionalLight(intensity: 1));
      final hidden = _directional(DirectionalLight(intensity: 100));
      hidden.node.visible = false;
      final renderScene = RenderScene()
        ..addDirectionalLight(visible)
        ..addDirectionalLight(hidden);

      expect(renderScene.primaryDirectionalLight, same(visible));

      // Hiding an ancestor hides the light too.
      final parent = Node()..visible = false;
      parent.add(visible.node);
      expect(renderScene.primaryDirectionalLight, isNull);
    });

    test('node rotation aims native local forward', () {
      final node = Node(localTransform: Matrix4.rotationY(math.pi / 2));
      final component = DirectionalLightComponent(DirectionalLight());
      node.addComponent(component);

      expect(component.worldDirection.x, closeTo(-1, 1e-6));
      expect(component.worldDirection.y, closeTo(0, 1e-6));
      expect(component.worldDirection.z, closeTo(0, 1e-6));
    });
  });

  test('each shadow-casting light stamps its own tile and parameters', () {
    final point = _pointAt(
      Vector3(0, 2, 0),
      PointLight(
        castsShadow: true,
        range: 5,
        shadowMapResolution: 128,
        shadowDepthBias: 0.01,
      ),
    );
    final soft = _spotAt(
      Vector3(-2, 3, 0),
      SpotLight(
        castsShadow: true,
        range: 8,
        shadowMapResolution: 512,
        shadowDepthBias: 0.004,
        shadowNormalBias: 0.05,
        shadowSoftness: 3,
      ),
    );
    final sharp = _spotAt(
      Vector3(2, 3, 0),
      SpotLight(
        castsShadow: true,
        range: 8,
        shadowMapResolution: 1024,
        shadowDepthBias: 0.002,
        shadowNormalBias: 0.01,
        shadowSoftness: 0.5,
      ),
    );
    final spots = [soft, sharp];
    final spotFrame = collectSpotShadows(spots)!;
    final pointFrame = collectPointShadows([point])!;
    final atlas = ShadowAtlasLayout.plan(
      cascadeCount: 4,
      cascadeResolution: 2048,
      spotResolutions: [
        for (final c in spotFrame.casters) c.light.shadowMapResolution,
      ],
      pointFaceResolutions: [128],
    )!;
    final (floats, _) = PunctualLightBuffer.packLights(
      directionals: const [],
      points: [point],
      spots: spots,
    );
    PunctualLightBuffer.stampShadowRows(
      floats,
      directionals: const [],
      points: [point],
      spots: spots,
      spotShadows: spotFrame,
      pointShadows: pointFrame,
      shadowAtlas: atlas,
    );

    for (var i = 0; i < spots.length; i++) {
      final light = spots[i].light;
      final slot = spotFrame.slotOf(spots[i]);
      final base = (1 + i) * _floatsPerLight;
      final tile = atlas.spotTiles[slot];
      expect(tile.size, light.shadowMapResolution);
      expect(floats[base + 13], slot.toDouble());
      expect(
        floats.sublist(base + 32, base + 36),
        Float32List.fromList(tile.uvRect(atlas.width, atlas.height).storage),
      );
      expect(floats[base + 36], closeTo(light.shadowDepthBias, 1e-6));
      expect(floats[base + 37], closeTo(light.shadowNormalBias, 1e-6));
      expect(floats[base + 38], closeTo(light.shadowSoftness, 1e-6));
      expect(floats[base + 39], closeTo(1 / light.shadowMapResolution, 1e-9));
    }

    final first = atlas.pointTiles[0], second = atlas.pointTiles[1];
    expect(first.size, 256);
    expect(floats[21], closeTo(1 / 128, 1e-9));
    expect(floats[20], closeTo(0.01, 1e-6));
    expect(
      floats.sublist(32, 38),
      Float32List.fromList([
        first.x / atlas.width,
        first.y / atlas.height,
        second.x / atlas.width,
        second.y / atlas.height,
        256 / atlas.width,
        256 / atlas.height,
      ]),
    );
  });
}

// Lit towards azimuth 0 only.
LightProfile _lopsided() => LightProfile.grid(
  polarAngles: [0, math.pi],
  azimuthAngles: [0, math.pi],
  intensities: [1, 1, 0, 0],
);
