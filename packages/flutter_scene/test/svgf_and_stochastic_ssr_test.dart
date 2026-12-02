@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/fmat/fmat_emitter.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/svgf_pass.dart';
import 'package:flutter_test/flutter_test.dart';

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
  group('AmbientOcclusionSettings SVGF & indirectOnly defaults', () {
    test('defaults keep temporal denoise off and indirectOnly true', () {
      final ao = AmbientOcclusionSettings();
      expect(ao.temporalDenoise, isFalse);
      expect(ao.denoiseIterations, 3);
      expect(ao.temporalBlend, closeTo(0.08, 1e-6));
      expect(ao.indirectOnly, isTrue);
      expect(ao.directLightAffect, 0.0);

      ao.indirectOnly = false;
      expect(ao.indirectOnly, isFalse);
      expect(ao.directLightAffect, greaterThan(0.0));

      ao.indirectOnly = true;
      expect(ao.indirectOnly, isTrue);
      expect(ao.directLightAffect, 0.0);
    });
  });

  group('ScreenSpaceReflectionsSettings stochastic & SVGF defaults', () {
    test('defaults preserve deterministic SSR with zero extra overhead', () {
      final ssr = ScreenSpaceReflectionsSettings();
      expect(ssr.stochastic, isFalse);
      expect(ssr.ggxBias, closeTo(0.2, 1e-6));
      expect(ssr.maxRoughness, closeTo(0.6, 1e-6));
      expect(ssr.temporalDenoise, isFalse);
      expect(ssr.denoiseIterations, 3);
      expect(ssr.replaceEnvironmentSpecular, isFalse);
    });
  });

  group('SvgfDenoiseConfig & SvgfHistoryState', () {
    test('SvgfHistoryState tracks validity and frame index without GPU', () {
      final state = SvgfHistoryState();
      expect(state.hasHistory, isFalse);
      expect(state.isAllocated, isFalse);
      expect(state.frameIndex, 0);
      state.prepareForFrame(1);
      state.finishFrame();
      expect(state.hasHistory, isTrue);
      expect(state.frameIndex, 1);
      // Consecutive frame keeps history valid.
      state.prepareForFrame(2);
      expect(state.hasHistory, isTrue);
      state.finishFrame();
      // Skipping frames (feature toggled off) invalidates stale history.
      state.prepareForFrame(5);
      expect(state.hasHistory, isFalse);
      state.finishFrame();
      expect(state.hasHistory, isTrue);
      state.invalidate();
      expect(state.hasHistory, isFalse);
      state.dispose();
      expect(state.isAllocated, isFalse);
    });
  });

  group('SVGF and stochastic SSR shader compilation', () {
    test('depth-normal .fmat emission packs metallic F0 for SSR', () {
      const cutoutMetalFmat = '''
material {
  name: "CutoutMetalTest",
  shading_model: lit,
  alpha_to_coverage: true,
}

fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.8, 0.5, 0.2, 1.0);
    material.metallic = 1.0;
    material.roughness = 0.25;
  }
}
''';
      final material = parseFmat(
        cutoutMetalFmat,
        fileName: 'cutout_metal.fmat',
      );
      final depthNormalGlsl = emitFragmentGlsl(
        material,
        depthSurface: DepthSurfaceKind.linearDepthNormal,
      );
      expect(depthNormalGlsl, contains('DepthSurfacePackSsr'));
    });

    test(
      'vertex color access flags vertex_needs_full_attributes in sidecar',
      () {
        const foliageFmat = '''
material {
  name: "WindFoliage",
  shading_model: lit,
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.x += vertex.color.r;
  }
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.2, 0.5, 0.2, 1.0);
  }
}
''';
        const posOnlyFmat = '''
material {
  name: "PosOnly",
  shading_model: lit,
}
vertex {
  void Vertex(inout VertexInputs vertex) {
    vertex.world_position.y += vertex.position.x * 0.1;
  }
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.5, 0.5, 0.5, 1.0);
  }
}
''';
        final foliage = parseFmat(foliageFmat, fileName: 'foliage.fmat');
        final posOnly = parseFmat(posOnlyFmat, fileName: 'pos_only.fmat');
        expect(materialVertexUsesFullAttributes(foliage), isTrue);
        expect(materialVertexUsesFullAttributes(posOnly), isFalse);
        expect(buildSidecar(foliage)['vertex_needs_full_attributes'], isTrue);
        expect(
          buildSidecar(posOnly).containsKey('vertex_needs_full_attributes'),
          isFalse,
        );
      },
    );

    test('opaque lit fmat emits linearDepthNormal only when opting in', () {
      const defaultOpaqueLit = '''
material {
  name: "DefaultLit",
  shading_model: lit,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.8, 0.6, 0.3, 1.0);
  }
}
''';
      const optInOpaqueLit = '''
material {
  name: "ProceduralMetal",
  shading_model: lit,
  depth_normal_surface: true,
}
fragment {
  void Surface(inout MaterialInputs material) {
    material.base_color = vec4(0.8, 0.6, 0.3, 1.0);
    material.metallic = 1.0;
    material.roughness = 0.2;
  }
}
''';
      const envSamplingLit = '''
material {
  name: "EnvSurface",
  shading_model: lit,
  depth_normal_surface: true,
}
fragment {
  void Surface(inout MaterialInputs material) {
    vec3 env = SampleRadianceEnv(prefiltered_radiance, GetWorldNormal(), 0.2);
    material.base_color = vec4(env, 1.0);
  }
}
''';
      expect(materialDepthSurfaceKinds(parseFmat(defaultOpaqueLit)), isEmpty);
      expect(materialDepthSurfaceKinds(parseFmat(optInOpaqueLit)), const [
        DepthSurfaceKind.linearDepthNormal,
      ]);
      expect(materialDepthSurfaceKinds(parseFmat(envSamplingLit)), isEmpty);
    });

    test(
      'LinearDepthNormal, DepthDownsample, Gtao, SvgfTemporal, SvgfAtrous, Ssr, SsrComposite, and Taa compile across Metal, Vulkan, and GLES3',
      () {
        final impellerc = _findImpellerc();
        if (impellerc == null) {
          markTestSkipped('impellerc binary not found in Flutter SDK');
          return;
        }
        final tempDir = Directory.systemTemp.createTempSync('svgf_ssr_test_');
        addTearDown(() => tempDir.deleteSync(recursive: true));

        final shaderIncludeDir = Directory('shaders').absolute.path;
        final shaders = [
          'shaders/flutter_scene_linear_depth_normal.frag',
          'shaders/flutter_scene_linear_depth_normal_masked.frag',
          'shaders/flutter_scene_depth_downsample.frag',
          'shaders/flutter_scene_gtao.frag',
          'shaders/flutter_scene_svgf_temporal.frag',
          'shaders/flutter_scene_svgf_atrous.frag',
          'shaders/flutter_scene_ssr.frag',
          'shaders/flutter_scene_ssr_composite.frag',
          'shaders/flutter_scene_ssr_composite_cube.frag',
          'shaders/flutter_scene_taa.frag',
        ];
        final targets = [
          ['--metal-desktop'],
          ['--vulkan'],
          ['--opengl-es', '--gles-language-version=300'],
        ];

        for (final shaderPath in shaders) {
          final absInput = File(shaderPath).absolute.path;
          final stem = File(shaderPath).uri.pathSegments.last;
          for (final target in targets) {
            final outSl = '${tempDir.path}/${stem}_${target.first}.sl';
            final outSpirv = '${tempDir.path}/${stem}_${target.first}.spv';
            final result = Process.runSync(impellerc, [
              ...target,
              '--input=$absInput',
              '--input-type=frag',
              '--sl=$outSl',
              '--spirv=$outSpirv',
              '--include=$shaderIncludeDir',
            ]);
            expect(
              result.exitCode,
              0,
              reason:
                  'impellerc failed for $shaderPath (${target.join(' ')}): ${result.stderr}',
            );
          }
        }
      },
    );
  });
}
