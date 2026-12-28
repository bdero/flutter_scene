import 'dart:io';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/offscreen.dart';

/// Run from examples/macos_standalone. AOT has no package URI resolver.
Future<void> main() async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
    shaderDirectory: Directory('../../packages/scene_metal/assets/macos'),
  );
  print('Metal: ${backend.deviceName}');
  await runOffscreenBenchmark(
    'metal',
    submit: (encode) {
      final timed = backend.timeGpuWork(encode);
      return (frame: timed.result, gpuTime: () => timed.timing.elapsed);
    },
  );
}
