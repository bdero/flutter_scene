@TestOn('vm')
library;

import 'dart:io';

import 'package:flutter_scene/scene.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/fmat/fmat.dart';
// ignore: implementation_imports
import 'package:flutter_scene/src/render/svgf_pass.dart';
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
      state.finishFrame();
      expect(state.hasHistory, isTrue);
      expect(state.frameIndex, 1);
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
      'LinearDepthNormal, SvgfTemporal, SvgfAtrous, Ssr, and SsrComposite compile across Metal, Vulkan, and GLES3',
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
          'shaders/flutter_scene_svgf_temporal.frag',
          'shaders/flutter_scene_svgf_atrous.frag',
          'shaders/flutter_scene_ssr.frag',
          'shaders/flutter_scene_ssr_composite.frag',
          'shaders/flutter_scene_ssr_composite_cube.frag',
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
