import 'dart:io';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/instanced_city.dart';
import 'package:stress_scenes/offscreen.dart';

/// Run from examples/macos_standalone. AOT has no package URI resolver.
Future<void> main(List<String> args) async {
  const prefix = '--optimizations=';
  final flags = args.where((arg) => arg.startsWith(prefix));
  final selected = flags.isEmpty ? null : flags.single;
  final options = switch (selected?.substring(prefix.length)) {
    null || 'all' => MetalOptimization.values,
    'none' => const <MetalOptimization>[],
    final names =>
      names.split(',').map(MetalOptimization.values.byName).toList(),
  };
  final capture = Platform.environment['SCENE_BENCH_CAPTURE'];
  final backend = installMetal(
    optimizations: options,
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
    shaderDirectory: Directory('../../packages/scene_metal/assets/macos'),
  );
  print('Metal: ${backend.deviceName}');
  await runOffscreenBenchmark(
    'metal',
    frameScope: backend.runFrame,
    capture: capture == null
        ? null
        : (name, texture) async {
            final bytes = await backend.readTextureAsync(texture);
            await File('$capture/$name.rgba').writeAsBytes(bytes);
          },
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
      return (
        frame: timed.result,
        gpuTime: () => timed.timing.elapsed,
        metrics: () => timed.timing.metrics,
      );
    },
  );
}
