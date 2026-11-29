@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/light_cookie_atlas.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/punctual_lights.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/shadow_cache.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

String? _findImpellerc() {
  final flutterWhich = Process.runSync('which', ['flutter']);
  if (flutterWhich.exitCode != 0) return null;
  final flutterBin = File(
    (flutterWhich.stdout as String).trim(),
  ).resolveSymbolicLinksSync();
  final sdkRoot = File(flutterBin).parent.parent.path;
  final candidates = [
    '$sdkRoot/bin/cache/artifacts/engine/darwin-x64/impellerc',
    '$sdkRoot/bin/cache/artifacts/engine/darwin-arm64/impellerc',
    '$sdkRoot/bin/cache/artifacts/engine/linux-x64/impellerc',
  ];
  for (final path in candidates) {
    if (File(path).existsSync()) return path;
  }
  return null;
}

void main() {
  group('SphereAreaLight & TubeAreaLight', () {
    test('defaults and clamping behave predictably', () {
      final sphere = SphereAreaLight(
        color: Vector3(1.0, 0.8, 0.6),
        intensity: 12.0,
        radius: 0.75,
        range: 15.0,
      );
      expect(sphere.radius, closeTo(0.75, 1e-6));
      expect(sphere.range, closeTo(15.0, 1e-6));
      expect(sphere.intensity, closeTo(12.0, 1e-6));

      final tube = TubeAreaLight(
        color: Vector3(0.4, 0.9, 1.0),
        intensity: 8.0,
        radius: 0.15,
        length: 3.0,
        range: 20.0,
      );
      expect(tube.radius, closeTo(0.15, 1e-6));
      expect(tube.length, closeTo(3.0, 1e-6));
      expect(tube.range, closeTo(20.0, 1e-6));
    });

    test('packLights encodes sphere and tube area lights into texel rows', () {
      final sphereNode = Node(
        localTransform: Matrix4.translationValues(2.0, 3.0, -4.0),
      );
      final sphereComp = SphereAreaLightComponent(
        SphereAreaLight(
          color: Vector3(1.0, 0.5, 0.25),
          intensity: 10.0,
          radius: 0.6,
          range: 18.0,
        ),
      );
      sphereNode.addComponent(sphereComp);

      final tubeNode = Node(
        localTransform: Matrix4.translationValues(-5.0, 1.0, 2.0),
      );
      final tubeComp = TubeAreaLightComponent(
        TubeAreaLight(
          color: Vector3(0.2, 0.8, 1.0),
          intensity: 6.0,
          radius: 0.2,
          length: 4.0,
          range: 25.0,
        ),
      );
      tubeNode.addComponent(tubeComp);

      final (texels, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: const [],
        spots: const [],
        sphereAreas: [sphereComp],
        tubeAreas: [tubeComp],
      );
      expect(count, 2);

      // Row 0: sphere area light (type == 4.0)
      const s0 = 0;
      expect(texels[s0 + 0], closeTo(2.0, 1e-5));
      expect(texels[s0 + 1], closeTo(3.0, 1e-5));
      expect(texels[s0 + 2], closeTo(-4.0, 1e-5));
      expect(texels[s0 + 3], closeTo(4.0, 1e-5)); // type 4
      expect(texels[s0 + 4], closeTo(10.0, 1e-5)); // color*intensity R
      expect(texels[s0 + 5], closeTo(5.0, 1e-5));
      expect(texels[s0 + 6], closeTo(2.5, 1e-5));
      expect(texels[s0 + 8], closeTo(0.6, 1e-5)); // radius

      // Row 1: tube area light (type == 5.0), 12 RGBA32F texels = 48 floats
      const t0 = 12 * 4;
      expect(texels[t0 + 0], closeTo(-5.0, 1e-5));
      expect(texels[t0 + 1], closeTo(1.0, 1e-5));
      expect(texels[t0 + 2], closeTo(2.0, 1e-5));
      expect(texels[t0 + 3], closeTo(5.0, 1e-5)); // type 5
      expect(texels[t0 + 8], closeTo(1.0, 1e-5)); // axis X
      expect(texels[t0 + 11], closeTo(2.0, 1e-5)); // halfLength = 4 / 2
      expect(texels[t0 + 12], closeTo(0.2, 1e-5)); // radius
    });

    test('kMaxPunctualLights fits 32 tube area lights without dropping', () {
      expect(kMaxPunctualLights, greaterThanOrEqualTo(32));
      final tubes = <TubeAreaLightComponent>[];
      for (var i = 0; i < 32; i++) {
        final node = Node(
          localTransform: Matrix4.translationValues(i.toDouble(), 1.0, 0.0),
        );
        final comp = TubeAreaLightComponent(
          TubeAreaLight(intensity: 10.0, length: 2.0, radius: 0.04),
        );
        node.addComponent(comp);
        tubes.add(comp);
      }
      final (_, count) = PunctualLightBuffer.packLights(
        directionals: const [],
        points: const [],
        spots: const [],
        tubeAreas: tubes,
      );
      expect(count, 32);
    });
  });

  group('SpotLight / ProjectorLight cookies & LightCookieAtlasLayout', () {
    test(
      'ProjectorLight sets defaults and packs procedural cookie into cols 4..7 and 10',
      () {
        final projector = ProjectorLight(
          intensity: 5.0,
          cookiePattern: SpotCookiePattern.window,
          cookieScale: 2.0,
          cookieRotation: 0.25,
          cookieStrength: 0.85,
        );
        expect(projector.cookiePattern, SpotCookiePattern.window);
        expect(projector.cookieScale, closeTo(2.0, 1e-6));
        expect(projector.cookieRotation, closeTo(0.25, 1e-6));
        expect(projector.cookieStrength, closeTo(0.85, 1e-6));

        final spotNode = Node(
          localTransform: Matrix4.translationValues(0.0, 5.0, 0.0),
        );
        final spotComp = SpotLightComponent(projector);
        spotNode.addComponent(spotComp);

        final (texels, count) = PunctualLightBuffer.packLights(
          directionals: const [],
          points: const [],
          spots: [spotComp],
        );
        expect(count, 1);

        // Col 10 carries (pattern, scale, rotation, strength)
        const col10 = 10 * 4;
        expect(
          texels[col10 + 0],
          closeTo(SpotCookiePattern.window.index.toDouble(), 1e-5),
        );
        expect(texels[col10 + 1], closeTo(2.0, 1e-5));
        expect(texels[col10 + 2], closeTo(0.25, 1e-5));
        expect(texels[col10 + 3], closeTo(0.85, 1e-5));

        // Cols 4..7 carry the non-zero projection matrix
        var nonZeroMatrixEntries = 0;
        for (var i = 16; i < 32; i++) {
          if (texels[i].abs() > 1e-6) nonZeroMatrixEntries++;
        }
        expect(nonZeroMatrixEntries, greaterThan(4));
      },
    );

    test(
      'LightCookieAtlasLayout plans grid dimensions and non-overlapping UVs',
      () {
        expect(LightCookieAtlasLayout.plan(0), isNull);

        final single = LightCookieAtlasLayout.plan(1, tileSize: 256)!;
        expect(single.width, 256);
        expect(single.height, 256);
        expect(single.tiles.length, 1);
        expect(
          single.tiles[0].uvRect(single.width, single.height),
          Vector4(0, 0, 1, 1),
        );

        final five = LightCookieAtlasLayout.plan(5, tileSize: 256)!;
        expect(five.width, 768);
        expect(five.height, 512);
        expect(five.tiles.length, 5);
        for (final tile in five.tiles) {
          final rect = tile.uvRect(five.width, five.height);
          expect(rect.x, greaterThanOrEqualTo(0.0));
          expect(rect.y, greaterThanOrEqualTo(0.0));
          expect(rect.x + rect.z, lessThanOrEqualTo(1.0001));
          expect(rect.y + rect.w, lessThanOrEqualTo(1.0001));
        }
      },
    );
  });

  group(
    'ShadowRefreshMode, VSM, Cloud Shadows, and Colored Shadow Transmission',
    () {
      test(
        'DirectionalShadowCache honors ShadowRefreshMode.onDemand and invalidateShadow()',
        () {
          final light = DirectionalLight(
            castsShadow: true,
            shadowCascadeCount: 2,
            shadowRefreshMode: ShadowRefreshMode.onDemand,
          );
          final cache = DirectionalShadowCache();
          final idealA = [
            ShadowCascade(
              lightSpaceMatrix: Matrix4.identity(),
              splitDistance: 10.0,
              boxSize: 20.0,
              center: Vector3(0.0, 0.0, 0.0),
              radius: 10.0,
            ),
            ShadowCascade(
              lightSpaceMatrix: Matrix4.identity(),
              splitDistance: 40.0,
              boxSize: 80.0,
              center: Vector3(0.0, 0.0, 0.0),
              radius: 40.0,
            ),
          ];
          final idealMoved = [
            ShadowCascade(
              lightSpaceMatrix: Matrix4.identity(),
              splitDistance: 10.0,
              boxSize: 20.0,
              center: Vector3(500.0, 0.0, 0.0),
              radius: 10.0,
            ),
            ShadowCascade(
              lightSpaceMatrix: Matrix4.identity(),
              splitDistance: 40.0,
              boxSize: 80.0,
              center: Vector3(500.0, 0.0, 0.0),
              radius: 40.0,
            ),
          ];

          // Frame 1: initial capture refreshes both cascades.
          final plan1 = cache.plan(
            light: light,
            lightDirection: Vector3(0, -1, 0),
            idealCascades: idealA,
            staticSignature: 1,
          );
          expect(plan1.refreshes.length, 2);

          // Frame 2: even with camera movement and changed signature, onDemand does not refresh.
          final plan2 = cache.plan(
            light: light,
            lightDirection: Vector3(0.5, -1, 0),
            idealCascades: idealMoved,
            staticSignature: 99,
          );
          expect(plan2.refreshes, isEmpty);

          // Explicit invalidation triggers full re-render on the next frame.
          light.invalidateShadow();
          final plan3 = cache.plan(
            light: light,
            lightDirection: Vector3(0.5, -1, 0),
            idealCascades: idealMoved,
            staticSignature: 99,
          );
          expect(plan3.refreshes.length, 2);

          // Subsequent frame is cached again.
          final plan4 = cache.plan(
            light: light,
            lightDirection: Vector3(0.5, -1, 0),
            idealCascades: idealMoved,
            staticSignature: 99,
          );
          expect(plan4.refreshes, isEmpty);
        },
      );

      test(
        'VSM, cloud shadow, and shadowTransmissionColor properties work',
        () {
          final sun = DirectionalLight(
            castsShadow: true,
            shadowFilter: DirectionalShadowFilter.vsm,
            shadowLightBleedReduction: 0.35,
            cloudShadowStrength: 0.6,
            cloudShadowScale: 0.05,
            cloudShadowOffset: Vector2(2.0, -3.5),
            cloudShadowCoverage: 0.55,
            cloudShadowSharpness: 0.4,
          );
          expect(sun.shadowFilter, DirectionalShadowFilter.vsm);
          expect(sun.shadowLightBleedReduction, closeTo(0.35, 1e-6));
          expect(sun.cloudShadowStrength, closeTo(0.6, 1e-6));
          expect(sun.cloudShadowScale, closeTo(0.05, 1e-6));
          expect(sun.cloudShadowOffset, Vector2(2.0, -3.5));
          expect(sun.cloudShadowCoverage, closeTo(0.55, 1e-6));
          expect(sun.cloudShadowSharpness, closeTo(0.4, 1e-6));

          final point = PointLight(
            shadowRefreshMode: ShadowRefreshMode.onDemand,
          );
          expect(point.shadowRevision, 0);
          point.invalidateShadow();
          expect(point.shadowRevision, 1);

          final spot = SpotLight(shadowRefreshMode: ShadowRefreshMode.onDemand);
          expect(spot.shadowRevision, 0);
          spot.invalidateShadow();
          expect(spot.shadowRevision, 1);

          final mat = UnlitMaterial();
          expect(mat.shadowTransmissionColor, isNull);
          mat.shadowTransmissionColor = Vector3(0.9, 0.2, 0.1);
          expect(mat.shadowTransmissionColor, Vector3(0.9, 0.2, 0.1));
        },
      );
    },
  );

  group('Pillar C shader compilation across Metal, Vulkan, and GLES3', () {
    test('VSM, colored transmission, standard lit, and hook shaders compile', () {
      final impellerc = _findImpellerc();
      if (impellerc == null) {
        markTestSkipped('impellerc binary not found in Flutter SDK');
        return;
      }
      final tempDir = Directory.systemTemp.createTempSync('pillar_c_test_');
      addTearDown(() => tempDir.deleteSync(recursive: true));

      final shaderIncludeDir = Directory('shaders').absolute.path;
      final impellerShaderLib = '${File(impellerc).parent.path}/shader_lib';
      final includeArgs = [
        '--include=$shaderIncludeDir',
        if (Directory(impellerShaderLib).existsSync())
          '--include=$impellerShaderLib',
      ];
      final targets = [
        ['--metal-desktop'],
        ['--vulkan'],
        ['--opengl-es', '--gles-language-version=300'],
      ];

      final shaderCases = <({String path, List<String> defines})>[
        (path: 'shaders/flutter_scene_vsm_convert.frag', defines: const []),
        (path: 'shaders/flutter_scene_vsm_blur.frag', defines: const []),
        (
          path: 'shaders/flutter_scene_shadow_transmission.frag',
          defines: const [],
        ),
        (path: 'shaders/flutter_scene_standard.frag', defines: const []),
        (
          path: 'shaders/flutter_scene_standard.frag',
          defines: const ['--define=FLUTTER_SCENE_SHADOWS'],
        ),
      ];

      for (var i = 0; i < shaderCases.length; i++) {
        final c = shaderCases[i];
        final absInput = File(c.path).absolute.path;
        for (final target in targets) {
          final outSl = '${tempDir.path}/case_${i}_${target.first}.sl';
          final outSpirv = '${tempDir.path}/case_${i}_${target.first}.spv';
          final result = Process.runSync(impellerc, [
            ...target,
            ...c.defines,
            '--input=$absInput',
            '--input-type=frag',
            '--sl=$outSl',
            '--spirv=$outSpirv',
            ...includeArgs,
          ]);
          expect(
            result.exitCode,
            0,
            reason:
                'impellerc failed for ${c.path} (${target.join(' ')} ${c.defines.join(' ')}): ${result.stderr}',
          );
        }
      }

      // Custom .fmat Light() and Ambient() hooks reading contact_shadow and screen_space_ao.
      const hookFmat = '''
material {
  name: "ContactAndAoHookTest",
  shading_model: lit,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.8, 0.7, 0.6, 1.0);
  }

  LightTerms Light(MaterialInputs material, LightContext light) {
    LightTerms t;
    if (light.type > 2.5) {
      t.diffuse = light.area_diffuse;
      t.specular = light.area_specular;
      return t;
    }
    float ndl = max(dot(light.normal, light.light_vector), 0.0);
    t.diffuse = material.base_color.rgb * light.radiance * ndl * light.contact_shadow;
    t.specular = vec3(0.0);
    return t;
  }

  void Ambient(MaterialInputs material, inout AmbientContext ambient) {
    ambient.irradiance *= ambient.screen_space_ao;
  }
}
''';
      final compiled = compileFmat(hookFmat, fileName: 'contact_ao_hook.fmat');
      final hookFragPath = '${tempDir.path}/contact_ao_hook.frag';
      File(hookFragPath).writeAsStringSync(compiled.glsl);

      // Physical shading model covering SphereAreaLight and TubeAreaLight
      // clearcoat LTC branches across all three backends.
      const physicalFmat = '''
material {
  name: "PhysicalAreaLightTest",
  shading_model: physical,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.8, 0.7, 0.6, 1.0);
    material.roughness = 0.25;
    material.clearcoat = 0.5;
    material.clearcoat_roughness = 0.1;
  }
}
''';
      final physicalCompiled = compileFmat(
        physicalFmat,
        fileName: 'physical_area_light.fmat',
      );
      final physicalFragPath = '${tempDir.path}/physical_area_light.frag';
      File(physicalFragPath).writeAsStringSync(physicalCompiled.glsl);

      for (final target in targets) {
        for (final entry in [
          ('hook', hookFragPath),
          ('physical', physicalFragPath),
        ]) {
          final outSl = '${tempDir.path}/${entry.$1}_${target.first}.sl';
          final outSpirv = '${tempDir.path}/${entry.$1}_${target.first}.spv';
          final result = Process.runSync(impellerc, [
            ...target,
            '--define=FLUTTER_SCENE_SHADOWS',
            '--input=${entry.$2}',
            '--input-type=frag',
            '--sl=$outSl',
            '--spirv=$outSpirv',
            ...includeArgs,
          ]);
          expect(
            result.exitCode,
            0,
            reason:
                'impellerc failed for ${entry.$1} .fmat (${target.join(' ')}): ${result.stderr}',
          );
        }
      }
    });
  });
}
