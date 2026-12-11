// Verifies GPUDevice.lost lifecycle handling on an isolated WebGpuDevice
// without disturbing the shared backend device.
//
//   flutter test --platform chrome --dart-define=flutter_scene.webgpu=true \
//     test/gpu/webgpu/webgpu_device_lost_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;
import 'package:scene_core/src/gpu/webgpu/webgpu_device.dart';
import 'package:scene_core/src/gpu/webgpu/webgpu_presenter.dart';

void main() {
  if (!gpu.useWebGpuBackend) {
    test('needs --dart-define=flutter_scene.webgpu=true', () {
      markTestSkipped('The shim is WebGL2 in this build.');
    });
    return;
  }

  test(
    'destroying a WebGpuDevice marks it lost, notifies listeners, and presents blank frames',
    () async {
      final probe = await WebGpuDevice.request(allowFallbackAdapter: true);
      final device = probe.device;
      if (device == null) {
        markTestSkipped('WebGPU unavailable: $probe');
        return;
      }

      expect(device.isLost, isFalse);
      expect(device.lostReason, isNull);

      final presenter = WebGpuPresenter(device);
      try {
        final before = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        expect(gpu.gpuHost.imageSize(before), (4, 4));
        gpu.gpuHost.disposeImage(before);

        var removedCalls = 0;
        void removedListener(String reason, String message) {
          removedCalls++;
        }

        final lostCompleter = Completer<({String reason, String message})>();
        var activeCalls = 0;
        void activeListener(String reason, String message) {
          activeCalls++;
          presenter.dispose();
          if (!lostCompleter.isCompleted) {
            lostCompleter.complete((reason: reason, message: message));
          }
        }

        device.addLostListener(removedListener);
        device.addLostListener(activeListener);
        device.removeLostListener(removedListener);

        device.device.destroy();

        final info = await lostCompleter.future.timeout(
          const Duration(seconds: 5),
        );
        expect(device.isLost, isTrue);
        expect(info.reason, 'destroyed');
        expect(device.lostReason, 'destroyed');
        expect(removedCalls, 0);
        expect(activeCalls, 1);

        // A lost device's work is a no-op, so a present still returns a frame.
        final after = presenter.clearToImageSync(4, 4, r: 0, g: 0, b: 0, a: 1);
        expect(gpu.gpuHost.imageSize(after), (4, 4));
        gpu.gpuHost.disposeImage(after);

        var postLossCalls = 0;
        device.addLostListener((_, _) => postLossCalls++);
        expect(postLossCalls, 0);
      } finally {
        presenter.dispose();
        device.device.destroy();
      }
    },
  );
}
