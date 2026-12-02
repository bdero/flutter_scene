@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/depth_surface_fallback.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat_emitter.dart'
    show materialHasDepthSurface;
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
  group('.fmat writes_depth_override and impostor_depth.glsl', () {
    test(
      'opt-in emits gl_FragDepth and depth surface while default preserves Early-Z',
      () {
        const defaultMat = '''
material {
  name: "StandardEarlyZ",
  shading_model: unlit,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(1.0);
  }
}
''';
        final standard = compileFmat(defaultMat, fileName: 'standard.fmat');
        expect(standard.material.writesDepthOverride, isFalse);
        expect(standard.glsl.contains('gl_FragDepth'), isFalse);
        expect(standard.sidecar.containsKey('writes_depth_override'), isFalse);

        const impostorMat = '''
material {
  name: "SphereImpostorTest",
  shading_model: lit,
  writes_depth_override: true,
  parameters: [
    { name: "sphere_center", type: vec3, default: [0.0, 0.0, 0.0] },
    { name: "sphere_radius", type: float, default: 0.5 },
    { name: "view_proj", type: mat4 },
  ],
}
fragment {
  #include <impostor_depth.glsl>

  void Surface(inout MaterialInputs material) {
    vec3 rayDir = -GetViewDirection();
    vec3 rayOrigin = GetWorldPosition() - rayDir * 2.0;
    vec3 hitPos;
    vec3 hitNormal;
    if (!IntersectSphereImpostor(
          rayOrigin,
          rayDir,
          material_params.sphere_center,
          material_params.sphere_radius,
          hitPos,
          hitNormal)) {
      discard;
    }
    material.normal = hitNormal;
    material.base_color = vec4(0.8, 0.6, 0.4, 1.0);
    material.depth_override = WorldPosToClipDepth(hitPos, material_params.view_proj);
  }
}
''';
        final compiled = compileFmat(impostorMat, fileName: 'impostor.fmat');
        expect(compiled.material.writesDepthOverride, isTrue);
        expect(compiled.sidecar['writes_depth_override'], isTrue);
        expect(materialHasDepthSurface(compiled.material), isTrue);
        expect(
          compiled.glsl.contains('#define FLUTTER_SCENE_DEPTH_OVERRIDE'),
          isTrue,
        );
        expect(
          compiled.glsl.contains('gl_FragDepth = material.depth_override;'),
          isTrue,
        );

        final shadowDepthGlsl = emitFragmentGlsl(
          compiled.material,
          depthSurface: DepthSurfaceKind.shadow,
        );
        expect(
          shadowDepthGlsl.contains('gl_FragDepth = material.depth_override;'),
          isTrue,
        );
        expect(
          shadowDepthGlsl.contains(
            'vec4(material.depth_override, 1.0, 1.0, 1.0)',
          ),
          isTrue,
        );

        final impellerc = _findImpellerc();
        if (impellerc == null) {
          markTestSkipped('impellerc binary not found in Flutter SDK');
          return;
        }
        final tempDir = Directory.systemTemp.createTempSync(
          'depth_override_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));
        final shaderIncludeDir = Directory('shaders').absolute.path;
        final impellerShaderLib = '${File(impellerc).parent.path}/shader_lib';
        final includeArgs = [
          '--include=$shaderIncludeDir',
          if (Directory(impellerShaderLib).existsSync())
            '--include=$impellerShaderLib',
        ];

        final colorPath = '${tempDir.path}/impostor.frag';
        final shadowPath = '${tempDir.path}/impostor_shadow.frag';
        File(colorPath).writeAsStringSync(compiled.glsl);
        File(shadowPath).writeAsStringSync(shadowDepthGlsl);

        final targets = [
          ['--metal-desktop'],
          ['--vulkan'],
          ['--opengl-es', '--gles-language-version=300'],
        ];
        for (final filePath in [colorPath, shadowPath]) {
          for (final target in targets) {
            final result = Process.runSync(impellerc, [
              ...target,
              '--input=$filePath',
              '--input-type=frag',
              '--sl=${tempDir.path}/${File(filePath).uri.pathSegments.last}_${target.first}.sl',
              '--spirv=${tempDir.path}/${File(filePath).uri.pathSegments.last}_${target.first}.spv',
              ...includeArgs,
            ]);
            expect(
              result.exitCode,
              0,
              reason:
                  'impellerc failed for $filePath (${target.join(' ')}): ${result.stderr}',
            );
          }
        }
      },
    );
  });

  group(
    'GpuParticleConfig, GpuParticleSystem packing, and compute shader compilation',
    () {
      test('packs uniforms and deterministic initial particles cleanly', () {
        final config = GpuParticleConfig(
          gravity: Vector3(0.0, -4.5, 0.0),
          drag: 0.25,
          turbulenceStrength: 1.5,
          attractorPosition: Vector3(1.0, 2.0, 3.0),
          attractorStrength: 5.0,
          minLifetime: 2.0,
          maxLifetime: 4.0,
          startSize: 0.2,
          endSize: 0.05,
          respawn: true,
        );

        final ubo = config.packUniforms(
          dt: 0.016,
          time: 12.5,
          count: 1024,
          frameSeed: 42,
        );
        expect(ubo.lengthInBytes, GpuParticleConfig.uniformByteLength);
        final floats = ubo.buffer.asFloat32List(ubo.offsetInBytes, 40);
        expect(floats[0], closeTo(0.016, 1e-6));
        expect(floats[2], closeTo(1024.0, 1e-6));
        expect(floats[5], closeTo(-4.5, 1e-6));
        expect(floats[7], closeTo(0.25, 1e-6));
        expect(floats[8], closeTo(1.5, 1e-6));
        expect(floats[11], closeTo(1.0, 1e-6));
        expect(floats[15], closeTo(5.0, 1e-6));

        final a = GpuParticleSystem.packInitialParticles(
          maxParticles: 32,
          config: config,
          seed: 123,
        );
        final b = GpuParticleSystem.packInitialParticles(
          maxParticles: 32,
          config: config,
          seed: 123,
        );
        expect(a.lengthInBytes, 32 * GpuParticleSystem.strideInBytes);
        expect(a, equals(b));

        // Conservative local bounds cover emitter box and ballistic travel,
        // and stepping/scaling a BillboardGeometry under an external stream or
        // CPU fallback never throws a RangeError.
        final system = GpuParticleSystem(maxParticles: 64, config: config);
        final bounds = system.estimateLocalBounds();
        expect(bounds.min.x, lessThan(config.emitterCenter.x));
        expect(bounds.max.x, greaterThan(config.emitterCenter.x));
        // Far attractor must expand the conservative local bounds.
        config.attractorPosition.setValues(50.0, -30.0, 40.0);
        config.attractorStrength = 4.0;
        final attractedBounds = system.estimateLocalBounds();
        expect(attractedBounds.max.x, greaterThanOrEqualTo(50.0));
        expect(attractedBounds.min.y, lessThanOrEqualTo(-30.0));
        expect(attractedBounds.max.z, greaterThanOrEqualTo(40.0));
        system.stepEngine(0.016);
        expect(system.time, closeTo(0.016, 1e-6));
        system.dispose();
      });

      test(
        'withoutDepthSurfaces flags depth_override_fallback only for depth-override materials',
        () {
          final normalSidecar = <String, Object?>{
            'shading_model': 'lit',
            'depth_surface': {'shadow': 'FooShadow'},
          };
          final normalFallback = withoutDepthSurfaces(normalSidecar);
          expect(normalFallback.containsKey('depth_surface'), isFalse);
          expect(
            normalFallback.containsKey('depth_override_fallback'),
            isFalse,
          );

          final overrideSidecar = <String, Object?>{
            'shading_model': 'lit',
            'writes_depth_override': true,
            'depth_surface': {'shadow': 'BarShadow', 'linear': 'BarDepth'},
          };
          final overrideFallback = withoutDepthSurfaces(overrideSidecar);
          expect(overrideFallback.containsKey('depth_surface'), isFalse);
          expect(overrideFallback['depth_override_fallback'], isTrue);
        },
      );

      test('flutter_scene_gpu_particles.comp compiles for Metal and Vulkan', () {
        final impellerc = _findImpellerc();
        if (impellerc == null) {
          markTestSkipped('impellerc binary not found in Flutter SDK');
          return;
        }
        final tempDir = Directory.systemTemp.createTempSync(
          'gpu_particles_test_',
        );
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final absInput = File(
          'shaders/flutter_scene_gpu_particles.comp',
        ).absolute.path;
        final shaderIncludeDir = Directory('shaders').absolute.path;
        final impellerShaderLib = '${File(impellerc).parent.path}/shader_lib';
        final includeArgs = [
          '--include=$shaderIncludeDir',
          if (Directory(impellerShaderLib).existsSync())
            '--include=$impellerShaderLib',
        ];

        for (final target in [
          ['--metal-desktop'],
          ['--vulkan'],
        ]) {
          final result = Process.runSync(impellerc, [
            ...target,
            '--input=$absInput',
            '--input-type=comp',
            '--sl=${tempDir.path}/particles_${target.first}.sl',
            '--spirv=${tempDir.path}/particles_${target.first}.spv',
            ...includeArgs,
          ]);
          expect(
            result.exitCode,
            0,
            reason:
                'impellerc failed for compute shader (${target.join(' ')}): ${result.stderr}',
          );
        }
      });
    },
  );
}
