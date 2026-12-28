import 'dart:io';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/instanced_city.dart';
import 'package:stress_scenes/offscreen.dart';

/// Run from examples/macos_standalone. AOT has no package URI resolver.
Future<void> main(List<String> args) async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
    shaderDirectory: Directory('../../packages/scene_metal/assets/macos'),
  );
  print('Metal: ${backend.deviceName}');
  await runOffscreenBenchmark(
    'metal',
    visibility: cityVisibility(args),
    city: switch (args) {
      _ when args.contains('--city-cpu') => const [CityCulling.cpu],
      _ when args.contains('--city-gpu') => const [CityCulling.gpu],
      _ when args.contains('--city') =>
        args.contains('--gpu-first')
            ? const [CityCulling.gpu, CityCulling.cpu]
            : const [CityCulling.cpu, CityCulling.gpu],
      _ => const [],
    },
    submit: (encode) {
      final timed = backend.timeGpuWork(encode);
      return (frame: timed.result, gpuTime: () => timed.timing.elapsed);
    },
  );
}
