import 'dart:io';
import 'dart:typed_data';

import 'package:scene_metal/scene_metal.dart';
import 'package:stress_scenes/draw_calls.dart';

Future<void> main(List<String> args) async {
  final backend = installMetal(
    root: Directory.current,
    engine: Directory('../../packages/scene3d'),
    optimizations: [MetalOptimization.qos, MetalOptimization.bindings],
  );
  await backend.initialize();
  final library = await backend.loadShaderLibraryFromBytesAsync(
    ByteData.sublistView(
      await File('../stress_bench/assets/instanced.shaderbundle').readAsBytes(),
    ),
  );
  final stream = switch (args.single) {
    'native' => MetalCommandStream.open(
      'build/command_stream.dylib',
      capacity: 200000,
    ),
    'dart' => null,
    _ => throw ArgumentError('Expected dart or native'),
  };
  try {
    await benchmarkDrawCalls(
      backend,
      library,
      path: args.single,
      batch: stream?.encode,
      measureGpu: (submit) {
        final timing = backend
            .runFrame(() => backend.timeGpuWork(submit))
            .timing;
        return () => timing.elapsed;
      },
    );
  } finally {
    stream?.dispose();
  }
}
