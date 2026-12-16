// Loses the WebGL2 backend's shared context, so nothing else in this file may
// need it. See webgpu_device_lost_browser_test.dart for WebGPU.
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:js_interop';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/gpu.dart' show graphicsContextLost;
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
import 'package:vector_math/vector_math.dart';
import 'package:web/web.dart' as web;

extension type _LoseContext._(JSObject _) implements JSObject {
  external void loseContext();
}

gpu.Texture _target(int size) => gpu.gpuContext.createTexture(
  gpu.StorageMode.devicePrivate,
  size,
  size,
  enableRenderTargetUsage: true,
  enableShaderReadUsage: true,
);

// Clears [target] and hands it to Flutter, as a scene's frame is.
(int, int) _drawAndPresent(gpu.Texture target) {
  final commandBuffer = gpu.gpuContext.createCommandBuffer();
  commandBuffer.createRenderPass(
    gpu.RenderTarget.singleColor(
      gpu.ColorAttachment(texture: target, clearValue: Vector4(1, 0, 0, 1)),
    ),
  );
  commandBuffer.submit();
  final image = gpu.gpuHost.textureToImage(target);
  final size = gpu.gpuHost.imageSize(image);
  gpu.gpuHost.disposeImage(image);
  return size;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('a lost context is announced once and frames go blank', () async {
    final known = _target(8);
    expect(_drawAndPresent(known), (8, 8));
    expect(graphicsContextLost.value, isFalse);
    var announced = 0;
    void count() => announced++;
    graphicsContextLost.addListener(count);
    addTearDown(() => graphicsContextLost.removeListener(count));

    final gl = gpu.gpuHost.nativeGraphicsContext! as web.WebGL2RenderingContext;
    (gl.getExtension('WEBGL_lose_context')! as _LoseContext).loseContext();

    // Before the browser announces the loss, and after.
    for (var frame = 0; frame < 2; frame++) {
      expect(_drawAndPresent(known), (8, 8));
      // A target with no framebuffer yet.
      expect(_drawAndPresent(_target(16 + frame)), (16 + frame, 16 + frame));
      await Future<void>.delayed(const Duration(milliseconds: 100));
    }
    expect(graphicsContextLost.value, isTrue);
    expect(announced, 1);
    final presented = await gpu.gpuHost.present(known);
    expect(gpu.gpuHost.imageSize(presented), (8, 8));
    gpu.gpuHost.disposeImage(presented);
  }, skip: gpu.useWebGpuBackend ? 'The shim is WebGPU in this build.' : false);
}
