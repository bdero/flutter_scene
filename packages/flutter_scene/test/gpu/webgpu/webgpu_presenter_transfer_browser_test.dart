// Verifies WebGpuPresenter recovers when OffscreenCanvas.transferToImageBitmap
// clears the GPUCanvasContext configuration (Firefox/Gecko behavior).
//
//   flutter test --platform chrome --dart-define=flutter_scene.webgpu=true \
//     test/gpu/webgpu/webgpu_presenter_transfer_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:js_interop_unsafe';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/gpu/webgpu/webgpu_device.dart';
import 'package:scene_core/src/gpu/webgpu/webgpu_interop.dart';
import 'package:scene_core/src/gpu/webgpu/webgpu_presenter.dart';
import 'package:web/web.dart' as web;

@JS('Object.hasOwn')
external bool _hasOwn(JSObject target, String property);

/// Instruments [context]'s `configure` and `getCurrentTexture` methods on this
/// instance only, preserving `this` and restoring the instance on [restore].
final class _ContextCallRecorder {
  _ContextCallRecorder(this.context)
    : _hadOwnConfigure = _hasOwn(context, 'configure'),
      _hadOwnGetCurrentTexture = _hasOwn(context, 'getCurrentTexture'),
      _originalConfigure = context.getProperty<JSFunction>('configure'.toJS),
      _originalGetCurrentTexture = context.getProperty<JSFunction>(
        'getCurrentTexture'.toJS,
      ) {
    context.setProperty(
      'configure'.toJS,
      ((JSObject self, JSAny? config) {
        calls.add('configure');
        _originalConfigure.callAsFunction(self, config);
      }).toJSCaptureThis,
    );
    context.setProperty(
      'getCurrentTexture'.toJS,
      ((JSObject self) {
        calls.add('getCurrentTexture');
        final error = nextGetCurrentTextureError;
        if (error != null) {
          nextGetCurrentTextureError = null;
          throw error;
        }
        return _originalGetCurrentTexture.callAsFunction(self);
      }).toJSCaptureThis,
    );
  }

  final GPUCanvasContext context;
  final bool _hadOwnConfigure;
  final bool _hadOwnGetCurrentTexture;
  final JSFunction _originalConfigure;
  final JSFunction _originalGetCurrentTexture;

  final List<String> calls = <String>[];
  Object? nextGetCurrentTextureError;

  void restore() {
    if (_hadOwnConfigure) {
      context.setProperty('configure'.toJS, _originalConfigure);
    } else {
      context.delete('configure'.toJS);
    }
    if (_hadOwnGetCurrentTexture) {
      context.setProperty('getCurrentTexture'.toJS, _originalGetCurrentTexture);
    } else {
      context.delete('getCurrentTexture'.toJS);
    }
  }
}

void main() {
  if (!gpu.useWebGpuBackend) {
    test('needs --dart-define=flutter_scene.webgpu=true', () {
      markTestSkipped('The shim is WebGL2 in this build.');
    });
    return;
  }

  test(
    'configures once on normal frames, recovers once on post-transfer InvalidStateError, then reconfigures proactively',
    () async {
      final probe = await WebGpuDevice.request(allowFallbackAdapter: true);
      final device = probe.device;
      if (device == null) {
        markTestSkipped('WebGPU unavailable: $probe');
        return;
      }

      final canvas = web.OffscreenCanvas(1, 1);
      final presenter = WebGpuPresenter(device, canvas: canvas);
      final context = canvas.getContext('webgpu')! as GPUCanvasContext;
      final recorder = _ContextCallRecorder(context);

      try {
        // Initial frame configures once and acquires a texture.
        final first = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        expect(gpu.gpuHost.imageSize(first), (4, 4));
        gpu.gpuHost.disposeImage(first);
        expect(recorder.calls, ['configure', 'getCurrentTexture']);

        // Steady-state frame at the same size reuses the configuration.
        recorder.calls.clear();
        final steady = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        expect(gpu.gpuHost.imageSize(steady), (4, 4));
        gpu.gpuHost.disposeImage(steady);
        expect(recorder.calls, ['getCurrentTexture']);

        // Simulate Firefox/Gecko clearing GPUCanvasContext configuration on
        // transferToImageBitmap(). The first failure catches the browser's
        // InvalidStateError, reconfigures once, and retries getCurrentTexture.
        context.unconfigure();
        recorder.calls.clear();
        final recovered = presenter.clearToImageSync(
          4,
          4,
          r: 0,
          g: 0,
          b: 0,
          a: 1,
        );
        expect(gpu.gpuHost.imageSize(recovered), (4, 4));
        gpu.gpuHost.disposeImage(recovered);
        expect(recorder.calls, [
          'getCurrentTexture',
          'configure',
          'getCurrentTexture',
        ]);

        // Once detected, subsequent frames proactively reconfigure before
        // getCurrentTexture() instead of throwing and retrying each frame.
        context.unconfigure();
        recorder.calls.clear();
        final proactive = presenter.clearToImageSync(
          4,
          4,
          r: 0,
          g: 0,
          b: 0,
          a: 1,
        );
        expect(gpu.gpuHost.imageSize(proactive), (4, 4));
        gpu.gpuHost.disposeImage(proactive);
        expect(recorder.calls, ['configure', 'getCurrentTexture']);
      } finally {
        recorder.restore();
        presenter.dispose();
        device.device.destroy();
      }
    },
  );

  test(
    'rethrows non-InvalidStateError and post-configure InvalidStateError without latching reconfigure',
    () async {
      final probe = await WebGpuDevice.request(allowFallbackAdapter: true);
      final device = probe.device;
      if (device == null) {
        markTestSkipped('WebGPU unavailable: $probe');
        return;
      }

      final canvas = web.OffscreenCanvas(1, 1);
      final presenter = WebGpuPresenter(device, canvas: canvas);
      final context = canvas.getContext('webgpu')! as GPUCanvasContext;
      final recorder = _ContextCallRecorder(context);

      try {
        final first = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        gpu.gpuHost.disposeImage(first);

        // Non-InvalidStateError after a transfer must propagate immediately
        // without reconfiguring or enabling proactive reconfiguration.
        recorder.calls.clear();
        recorder.nextGetCurrentTextureError = web.DOMException(
          'simulated operation failure',
          'OperationError',
        );
        expect(
          () => presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1),
          throwsA(
            predicate<Object>(
              (error) =>
                  error.isA<web.DOMException>() &&
                  (error as web.DOMException).name == 'OperationError',
            ),
          ),
        );
        expect(recorder.calls, ['getCurrentTexture']);

        // Fast path must remain intact after the non-configuration failure.
        recorder.calls.clear();
        final steady = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        gpu.gpuHost.disposeImage(steady);
        expect(recorder.calls, ['getCurrentTexture']);

        // After a fresh resize configure() (no transfer since configure), even
        // an InvalidStateError must not retry configure().
        recorder.calls.clear();
        recorder.nextGetCurrentTextureError = web.DOMException(
          'simulated post-resize failure',
          'InvalidStateError',
        );
        expect(
          () => presenter.clearToImageSync(8, 6, r: 0, g: 0, b: 0, a: 1),
          throwsA(
            predicate<Object>(
              (error) =>
                  error.isA<web.DOMException>() &&
                  (error as web.DOMException).name == 'InvalidStateError',
            ),
          ),
        );
        expect(recorder.calls, ['configure', 'getCurrentTexture']);
      } finally {
        recorder.restore();
        presenter.dispose();
        device.device.destroy();
      }
    },
  );
}
