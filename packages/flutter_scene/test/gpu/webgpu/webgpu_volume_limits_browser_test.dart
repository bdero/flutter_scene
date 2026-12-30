// The array and volume limit checks on the WebGPU backend.
//
//   flutter test --platform chrome --dart-define=flutter_scene.webgpu=true \
//     test/gpu/webgpu/webgpu_volume_limits_browser_test.dart
//
// ignore_for_file: implementation_imports
@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:scene_core/src/gpu/api/_gpu.dart' as gpu;

import '../volume_limits_browser_test.dart' as limits;

void main() {
  if (!gpu.useWebGpuBackend) {
    test('needs --dart-define=flutter_scene.webgpu=true', () {
      markTestSkipped('The shim is WebGL2 in this build.');
    });
    return;
  }
  limits.main();
}
