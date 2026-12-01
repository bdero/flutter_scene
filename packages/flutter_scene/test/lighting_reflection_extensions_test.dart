// Pure-CPU tests for HemisphereLight, ReflectionProbeComponent extensions,
// PlanarReflectorComponent roughness mips, and GetPlanarReflection(roughness)
// code generation (runs on VM and web without a GPU context).

import 'dart:math' as math;
import 'dart:ui' show Color;

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/fmat/fmat_emitter.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/fmat/fmat_parser.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/planar_reflection_pass.dart'
    show planarReflectionMipCount;
// ignore: implementation_imports
import 'package:flutter_scene/src/render/render_scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/scene_pass.dart' show ScenePass;
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  group('HemisphereLight', () {
    test('L0/L1 spherical harmonics reproduce exact cosine irradiance', () {
      final light = HemisphereLight(
        skyColor: Vector3(0.4, 0.7, 1.0),
        groundColor: Vector3(0.3, 0.2, 0.1),
        intensity: 1.5,
        direction: Vector3(0.2, 0.9, -0.3),
      );
      final c = light.toSphericalHarmonics();
      final fullSh = <Vector3>[
        c[0],
        c[1],
        c[2],
        c[3],
        Vector3.zero(),
        Vector3.zero(),
        Vector3.zero(),
        Vector3.zero(),
        Vector3.zero(),
      ];

      final samples = <Vector3>[
        Vector3(0, 1, 0),
        Vector3(0, -1, 0),
        Vector3(1, 0, 0),
        Vector3(0, 0, 1),
        Vector3(-0.6, 0.4, 0.7),
        light.direction.normalized(),
        -light.direction.normalized(),
      ];
      for (final n in samples) {
        final expected = light.evaluate(n);
        final actual = evaluateDiffuseSphericalHarmonics(fullSh, n);
        expect(actual.x, closeTo(expected.x, 1e-4));
        expect(actual.y, closeTo(expected.y, 1e-4));
        expect(actual.z, closeTo(expected.z, 1e-4));
      }
    });

    test('environmentTransform rotates hemisphere SH accurately', () {
      final light = HemisphereLight(
        skyColor: Vector3(1.0, 0.5, 0.2),
        groundColor: Vector3(0.1, 0.2, 0.4),
        intensity: 1.0,
        direction: Vector3(0.0, 1.0, 0.0),
      );
      final rot = Matrix3.rotationZ(math.pi * 0.35);
      final c = light.toSphericalHarmonics(environmentTransform: rot);
      final fullSh = <Vector3>[
        ...c,
        for (var i = 0; i < 5; i++) Vector3.zero(),
      ];
      final worldNormal = Vector3(0.3, 0.8, -0.5).normalized();
      final envNormal = (rot * worldNormal) as Vector3;
      final expected = light.evaluate(worldNormal);
      final actual = evaluateDiffuseSphericalHarmonics(fullSh, envNormal);
      expect(actual.x, closeTo(expected.x, 1e-4));
      expect(actual.y, closeTo(expected.y, 1e-4));
      expect(actual.z, closeTo(expected.z, 1e-4));
    });

    test('setSkyColor and setGroundColor decode sRGB to linear', () {
      final light = HemisphereLight()
        ..setSkyColor(const Color(0xFFFFFFFF))
        ..setGroundColor(const Color(0xFF000000));
      expect(light.skyColor.x, closeTo(1.0, 1e-5));
      expect(light.groundColor.x, closeTo(0.0, 1e-5));
    });

    test('HemisphereLightComponent aims from node world +Y', () {
      final light = HemisphereLight();
      final component = HemisphereLightComponent(light);
      final renderScene = RenderScene();
      Node(name: 'hemi')
        ..rotation = Quaternion.axisAngle(Vector3(0, 0, 1), -math.pi / 2)
        ..addComponent(component);
      renderScene.addHemisphereLightComponent(component);
      final sh = renderScene.activeHemisphereSh();
      expect(sh, isNotNull);
      // Rotating +Y by -90 deg around Z aims sky along +X, so c3 (X) is
      // non-zero and c1 (Y) is zero.
      expect(sh![3].x.abs(), greaterThan(0.5));
      expect(sh[1].x.abs(), lessThan(1e-5));
    });
  });

  group('ReflectionProbeComponent refresh and filtering', () {
    test(
      'refreshMode defaults match captureOnActivate and support everyFrame',
      () {
        final onAct = ReflectionProbeComponent();
        expect(onAct.refreshMode, ReflectionProbeRefreshMode.onActivate);
        expect(onAct.capturePending, isTrue);

        final onDem = ReflectionProbeComponent(captureOnActivate: false);
        expect(onDem.refreshMode, ReflectionProbeRefreshMode.onDemand);
        expect(onDem.capturePending, isFalse);

        final live = ReflectionProbeComponent(
          refreshMode: ReflectionProbeRefreshMode.everyFrame,
          timeSlice: true,
          affectDiffuse: false,
          layerMask: 1 << 2,
          near: 0.25,
          far: 50.0,
        );
        expect(live.capturePending, isTrue);
        expect(live.affectDiffuse, isFalse);
        expect(live.layerMask, 1 << 2);
        expect(live.near, 0.25);
        expect(live.far, 50.0);
      },
    );
  });

  group('PlanarReflectorComponent roughness mips and fmat overload', () {
    test('planarReflectionMipCount clamps to bounds', () {
      expect(planarReflectionMipCount(512, 512, 5), 5);
      expect(planarReflectionMipCount(4, 4, 6), 3);
      expect(planarReflectionMipCount(512, 512, 1), 2);
      expect(planarReflectionMipCount(512, 512, 20), 6);
    });

    test('fmat emits GetPlanarReflection(float roughness) overload', () {
      const source = '''
material {
  name: "GlossyMirror",
  shading_model: lit,
  engine_inputs: [planar_reflection],
}
fragment {
  void Surface(inout MaterialInputs material) {
    vec4 refl = GetPlanarReflection(0.3);
    material.base_color = vec4(refl.rgb, 1.0);
    PrepareMaterial(material);
  }
}
''';
      final parsed = parseFmat(source);
      final emitted = emitFragmentGlsl(parsed);
      expect(emitted, contains('vec4 GetPlanarReflection()'));
      expect(emitted, contains('vec4 GetPlanarReflection(float roughness)'));
      expect(emitted, contains('textureLod(planar_reflection'));
    });

    test(
      'ScenePass scales 4-coefficient HemisphereLight SH without RangeError',
      () {
        final hemi = HemisphereLight(
          skyColor: Vector3(0.4, 0.6, 1.0),
          groundColor: Vector3(0.2, 0.15, 0.1),
          intensity: 1.5,
        );
        final sh = hemi.toSphericalHarmonics();
        expect(sh, hasLength(4));
        final scaled = ScenePass.scaleHemisphereShForTesting(sh, 2.0);
        expect(scaled, hasLength(4));
        expect(scaled[0].x, closeTo(sh[0].x * 0.5, 1e-6));
        expect(scaled[3].z, closeTo(sh[3].z * 0.5, 1e-6));
      },
    );
  });
}
