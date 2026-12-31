import 'dart:io';
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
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
  const dylib = 'build/command_stream.dylib';
  final path = args.single;
  MetalCommandStream? stream;
  MetalVertexBatch? batch;
  DrawBatch prepare(
    gpu.RenderPipeline pipeline,
    List<gpu.BufferView> views,
    int count,
  ) {
    if (path == 'native') {
      stream?.dispose();
      stream = MetalCommandStream.open(dylib, capacity: count * 2);
      return stream!.encode;
    }
    batch?.dispose();
    final draws = batch = MetalVertexBatch.open(
      dylib,
      pipeline: pipeline,
      capacity: count,
      vertexCount: 3,
    );
    final range = gpu.BufferView(
      views.first.buffer,
      offsetInBytes: 0,
      lengthInBytes: count * views.first.lengthInBytes,
    );
    switch (path) {
      case 'fixed':
        return (pass, _) {
          draws.clear();
          for (var i = 0; i < count; i++) {
            draws.add(views[i]);
          }
          return draws.execute(pass);
        };
      case 'bulk':
        return (pass, _) {
          draws.clear();
          draws.addRange(range, count);
          return draws.execute(pass);
        };
      case 'replay':
        draws.addRange(range, count);
        return (pass, _) => draws.execute(pass);
      default:
        throw ArgumentError('Expected dart, native, fixed, bulk or replay');
    }
  }

  try {
    await benchmarkDrawCalls(
      backend,
      library,
      path: path,
      prepareBatch: path == 'dart' ? null : prepare,
      measureGpu: (submit) {
        final timing = backend
            .runFrame(() => backend.timeGpuWork(submit))
            .timing;
        return () => timing.elapsed;
      },
    );
  } finally {
    batch?.dispose();
    stream?.dispose();
  }
}
