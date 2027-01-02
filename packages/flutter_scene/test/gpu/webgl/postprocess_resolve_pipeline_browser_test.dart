// Verifies resolvePipelineOrDefer under withUnreadyPipelinesHeld against the
// WebGL2 backend (where KHR_parallel_shader_compile exposes isPipelineReady).
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_3d/src/scene_encoder.dart'
    show
        awaitPipelinesReady,
        evictPipelinesForShaders,
        resolvePipelineOrDefer,
        withUnreadyPipelinesHeld;
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

void main() {
  if (gpu.useWebGpuBackend) {
    test('needs the WebGL2 shim', () {
      markTestSkipped('The shim is WebGPU in this build.');
    });
    return;
  }

  setUpAll(gpu.initializeGpuBackend);

  test(
    'withUnreadyPipelinesHeld resolves parallel compiles via awaitPipelinesReady',
    () async {
      const vertexSource = '''
attribute vec2 pos;
void main() { gl_Position = vec4(pos, 0.0, 1.0); }
''';
      String fragmentSource(double r) =>
          '''
precision mediump float;
void main() { gl_FragColor = vec4($r, 0.25, 0.5, 1.0); }
''';

      final library = gpu.compileShaderLibraryInline({
        'vertex': (source: vertexSource, stage: gpu.ShaderStage.vertex),
        'frag_a': (
          source: fragmentSource(0.25),
          stage: gpu.ShaderStage.fragment,
        ),
        'frag_b': (
          source: fragmentSource(0.75),
          stage: gpu.ShaderStage.fragment,
        ),
      });
      final v = library['vertex']!;
      final fa = library['frag_a']!;
      final fb = library['frag_b']!;
      addTearDown(() => evictPipelinesForShaders({v, fa, fb}));

      gpu.RenderPipeline? pa;
      gpu.RenderPipeline? pb;
      final held = withUnreadyPipelinesHeld(() {
        pa = resolvePipelineOrDefer(v, fa);
        pb = resolvePipelineOrDefer(v, fb);
      });
      if (held.isNotEmpty) {
        expect(pa == null || pb == null, isTrue);
        await awaitPipelinesReady(held);
      }

      final secondHeld = withUnreadyPipelinesHeld(() {
        pa = resolvePipelineOrDefer(v, fa);
        pb = resolvePipelineOrDefer(v, fb);
      });
      expect(secondHeld, isEmpty);
      expect(pa, isNotNull);
      expect(pb, isNotNull);
    },
  );
}
