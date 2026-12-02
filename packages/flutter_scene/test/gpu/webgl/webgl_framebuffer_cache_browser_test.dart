// The WebGL2 backend keeps a render target's framebuffer across frames, even
// when a frame renders to more targets than the cache's capacity once held.
//
//   flutter test --platform chrome \
//     test/gpu/webgl/webgl_framebuffer_cache_browser_test.dart
//   flutter test --platform chrome --wasm \
//     test/gpu/webgl/webgl_framebuffer_cache_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:flutter_scene/src/gpu/api/_gpu.dart' as gpu;
import 'package:flutter_scene/src/gpu/web/webgl/_webgl.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

/// Counts calls to the named `WebGL2RenderingContext` methods.
class _GlCallCounter {
  _GlCallCounter(List<String> names) {
    final prototype =
        (globalContext['WebGL2RenderingContext'] as JSObject)['prototype']
            as JSObject;
    for (final name in names) {
      counts[name] = 0;
      final original = prototype[name] as JSFunction;
      _restore.add(() => prototype[name] = original);
      prototype[name] = ((JSObject self, [JSAny? a]) {
        counts[name] = counts[name]! + 1;
        return original.callAsFunction(self, a);
      }).toJSCaptureThis;
    }
  }

  final Map<String, int> counts = {};
  final List<void Function()> _restore = [];

  void reset() => counts.updateAll((_, _) => 0);

  void dispose() {
    for (final restore in _restore) {
      restore();
    }
  }
}

void main() {
  if (gpu.useWebGpuBackend) {
    test('needs the WebGL2 shim', () {
      markTestSkipped('The shim is WebGPU in this build.');
    });
    return;
  }

  test('a frame with many render targets reuses their framebuffers', () async {
    await gpu.initializeGpuBackend();
    final counter = _GlCallCounter([
      'createFramebuffer',
      'checkFramebufferStatus',
    ]);
    addTearDown(counter.dispose);

    // More distinct targets than the cache used to hold before emptying.
    final targets = [
      for (var i = 0; i < 100; i++)
        gpu.gpuContext.createTexture(gpu.StorageMode.devicePrivate, 4, 4),
    ];
    void renderFrame() {
      final commands = gpu.gpuContext.createCommandBuffer();
      for (final target in targets) {
        commands.createRenderPass(
          gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: target)),
        );
      }
      commands.submit();
    }

    renderFrame();
    expect(counter.counts['createFramebuffer'], targets.length);

    counter.reset();
    for (var frame = 0; frame < 3; frame++) {
      renderFrame();
    }
    expect(counter.counts, {
      'createFramebuffer': 0,
      'checkFramebufferStatus': 0,
    });

    // Releasing a target drops its framebuffer, so a new one is built.
    gpu.gpuHost.releaseTexture(targets.first);
    targets.first = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      4,
      4,
    );
    renderFrame();
    expect(counter.counts['createFramebuffer'], 1);

    targets.forEach(gpu.gpuHost.releaseTexture);
  });

  test(
    'MSAA resolve ignores active scissor and reuses cached framebuffer',
    () async {
      await gpu.initializeGpuBackend();
      final gl = (gpu.gpuContext as WebGlContext).gl;
      final msaa = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        8,
        8,
        sampleCount: 4,
      );
      final resolve = gpu.gpuContext.createTexture(
        gpu.StorageMode.devicePrivate,
        8,
        8,
      );
      addTearDown(() {
        gpu.gpuHost.releaseTexture(msaa);
        gpu.gpuHost.releaseTexture(resolve);
      });

      Uint8List readPixel(int x, int y) {
        final fbo = gl.createFramebuffer()!;
        final pixel = JSUint8Array.withLength(4);
        gl.bindFramebuffer(web.WebGL2RenderingContext.READ_FRAMEBUFFER, fbo);
        gl.framebufferTexture2D(
          web.WebGL2RenderingContext.READ_FRAMEBUFFER,
          web.WebGL2RenderingContext.COLOR_ATTACHMENT0,
          web.WebGL2RenderingContext.TEXTURE_2D,
          (resolve as WebGlTexture).glTexture,
          0,
        );
        gl.readPixels(
          x,
          y,
          1,
          1,
          web.WebGL2RenderingContext.RGBA,
          web.WebGL2RenderingContext.UNSIGNED_BYTE,
          pixel,
        );
        gl.bindFramebuffer(web.WebGL2RenderingContext.READ_FRAMEBUFFER, null);
        gl.deleteFramebuffer(fbo);
        return pixel.toDart;
      }

      // Seed red so any scissor-clipped resolve region stays visibly stale.
      final seed = gpu.gpuContext.createCommandBuffer();
      seed.createRenderPass(
        gpu.RenderTarget.singleColor(
          gpu.ColorAttachment(
            texture: resolve,
            clearValue: Vector4(1, 0, 0, 1),
          ),
        ),
      );
      seed.submit();

      void resolveGreenWithScissor() {
        final commands = gpu.gpuContext.createCommandBuffer();
        commands
            .createRenderPass(
              gpu.RenderTarget.singleColor(
                gpu.ColorAttachment(
                  texture: msaa,
                  resolveTexture: resolve,
                  clearValue: Vector4(0, 1, 0, 1),
                  storeAction: gpu.StoreAction.multisampleResolve,
                ),
              ),
            )
            .setScissor(gpu.Scissor(x: 0, y: 0, width: 2, height: 2));
        commands.submit();
      }

      resolveGreenWithScissor();
      expect(readPixel(1, 1), [0, 255, 0, 255]);
      expect(readPixel(6, 6), [0, 255, 0, 255]);

      final counter = _GlCallCounter([
        'createFramebuffer',
        'deleteFramebuffer',
      ]);
      addTearDown(counter.dispose);

      resolveGreenWithScissor();
      expect(counter.counts, {'createFramebuffer': 0, 'deleteFramebuffer': 0});
      expect(readPixel(6, 6), [0, 255, 0, 255]);
      expect(gl.getError(), web.WebGL2RenderingContext.NO_ERROR);
    },
  );

  test('inline vertex buffer pass deletes its VAO on finish', () async {
    await gpu.initializeGpuBackend();
    final gl = (gpu.gpuContext as WebGlContext).gl;
    final color = gpu.gpuContext.createTexture(
      gpu.StorageMode.devicePrivate,
      4,
      4,
    );
    final library = WebGlShaderLibrary.fromInlineMap({
      'v': (
        stage: gpu.ShaderStage.vertex,
        source:
            '#version 100\nattribute vec2 position;\n'
            'void main() { gl_Position = vec4(position, 0.0, 1.0); }\n',
      ),
      'f': (
        stage: gpu.ShaderStage.fragment,
        source:
            '#version 100\nprecision mediump float;\n'
            'void main() { gl_FragColor = vec4(0.0, 1.0, 0.0, 1.0); }\n',
      ),
    });
    final pipeline = gpu.gpuContext.createRenderPipeline(
      library['v']!,
      library['f']!,
    );
    final data = Float32List.fromList([-1, -1, 1, -1, 0, 1]);
    final buffer = gpu.gpuContext.createDeviceBufferWithCopy(
      ByteData.sublistView(data),
    );
    addTearDown(() {
      gpu.gpuHost.releaseBuffer(buffer);
      gpu.gpuHost.releaseTexture(color);
    });

    final counter = _GlCallCounter(['createVertexArray', 'deleteVertexArray']);
    addTearDown(counter.dispose);

    final commands = gpu.gpuContext.createCommandBuffer();
    commands.createRenderPass(
        gpu.RenderTarget.singleColor(gpu.ColorAttachment(texture: color)),
      )
      ..bindPipeline(pipeline)
      ..bindVertexBuffer(
        gpu.BufferView(
          buffer,
          offsetInBytes: 0,
          lengthInBytes: data.lengthInBytes,
        ),
      )
      ..draw(3);
    commands.submit();

    expect(counter.counts, {'createVertexArray': 1, 'deleteVertexArray': 1});
    expect(gl.getError(), web.WebGL2RenderingContext.NO_ERROR);
  });
}
