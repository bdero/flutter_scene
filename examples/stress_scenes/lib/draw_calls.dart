import 'dart:async';
import 'dart:collection';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:vector_math/vector_math.dart';

const _width = 1600, _height = 1000, _depth = 3, _stride = 48;

/// Each call sees a different 48-byte vertex range, with a unique 4x4 cell.
/// The geometry, views and shaders stay fixed. Reissue every bind and draw.
List<gpu.BufferView> _triangles(gpu.GpuContext context, int count) {
  final data = Float32List(count * 12);
  for (var i = 0; i < count; i++) {
    final x = i % 400 * 4, y = i ~/ 400 * 4;
    for (var j = 0; j < 3; j++) {
      final k = i * 12 + j * 4;
      data[k] = (x + (j == 1 ? 3.5 : 0)) * 2 / _width - 1;
      data[k + 1] = 1 - (y + (j == 2 ? 3.5 : 0)) * 2 / _height;
      data[k + 2] = (i % 4) / 4;
    }
  }
  final buffer = context.createDeviceBufferWithCopy(ByteData.sublistView(data));
  return List.generate(
    count,
    (i) => gpu.BufferView(
      buffer,
      offsetInBytes: i * _stride,
      lengthInBytes: _stride,
    ),
  );
}

typedef DrawBatch =
    ({int calls, int nativeUs}) Function(
      gpu.RenderPass pass,
      void Function() record,
    );

/// Called once per workload before warmup. The returned function runs inside
/// the frame timer, including any packet writes it performs.
typedef PrepareDrawBatch =
    DrawBatch Function(
      gpu.RenderPipeline pipeline,
      List<gpu.BufferView> views,
      int count,
    );
typedef MeasureGpu = Duration? Function() Function(void Function() submit);

Future<void> benchmarkDrawCalls(
  gpu.GpuBackend backend,
  gpu.ShaderLibrary library, {
  required String path,
  PrepareDrawBatch? prepareBatch,
  MeasureGpu? measureGpu,
}) async {
  final context = backend.context;
  final pipeline = context.createRenderPipeline(
    library['DrawVertex']!,
    library['DrawFragment']!,
    vertexLayout: const gpu.VertexLayout(
      buffers: [
        gpu.VertexBuffer(
          strideInBytes: 16,
          attributes: [
            gpu.VertexAttribute(name: 'position', format: .float32x4),
          ],
        ),
      ],
    ),
  );
  final colors = List.generate(
    _depth,
    (_) => context.createTexture(
      .devicePrivate,
      _width,
      _height,
      format: .r8g8b8a8UNormInt,
    ),
  );
  final views = _triangles(context, 100000);
  final clock = Stopwatch()..start();
  for (final (count, warmup, frames) in [
    (100, 30, 180),
    (300, 30, 180),
    (1000, 20, 120),
    (3000, 15, 90),
    (10000, 10, 48),
    (30000, 6, 24),
    (100000, 4, 12),
  ]) {
    final setup = clock.elapsedMicroseconds;
    final batch = prepareBatch?.call(pipeline, views, count);
    final setupUs = clock.elapsedMicroseconds - setup;
    final samples = <Map<String, int>>[];
    final pending = Queue<Future<void>>();
    Future<void> run(int n, bool measure) async {
      for (var i = 0; i < n; i++) {
        if (pending.length == _depth) await pending.removeFirst();
        final sample = <String, int>{};
        final done = Completer<gpu.CompletionStatus>();
        void submit() {
          final commands = context.createCommandBuffer();
          final pass = commands.createRenderPass(
            gpu.RenderTarget.singleColor(
              gpu.ColorAttachment(
                texture: colors[i % _depth],
                clearValue: Vector4(0, 0, 0, 1),
              ),
            ),
          )..bindPipeline(pipeline);
          void record() {
            for (var j = 0; j < count; j++) {
              pass.bindVertexBuffer(views[j]);
              pass.draw(3);
            }
          }

          final start = clock.elapsedMicroseconds;
          if (batch == null) {
            record();
          } else {
            final stats = batch(pass, record);
            sample['nativeUs'] = stats.nativeUs;
            sample['calls'] = stats.calls;
          }
          sample['loopUs'] = clock.elapsedMicroseconds - start;
          commands.submit(completionCallback: done.complete);
        }

        final start = clock.elapsedMicroseconds;
        Duration? Function()? readGpu;
        if (measureGpu == null) {
          submit();
        } else {
          readGpu = measureGpu(submit);
        }
        sample['cpuUs'] = clock.elapsedMicroseconds - start;
        if (measure) samples.add(sample);
        pending.add(
          done.future.then((status) {
            if (status != .successful) throw StateError('Submission failed');
            final gpu = readGpu?.call();
            if (gpu != null) sample['gpuUs'] = gpu.inMicroseconds;
          }),
        );
      }
      while (pending.isNotEmpty) {
        await pending.removeFirst();
      }
    }

    await run(warmup, false);
    final start = clock.elapsedMicroseconds;
    await run(frames, true);
    final elapsed = clock.elapsedMicroseconds - start;
    final pixels = await backend.readTextureAsync(
      colors[(frames - 1) % _depth],
    );
    final prefix = Platform.environment['DRAW_CAPTURE'];
    if (prefix != null) await File('$prefix-$count.rgba').writeAsBytes(pixels);
    stdout.writeln(
      'DRAWS ${jsonEncode({'path': path, 'draws': count, 'warmup': warmup, 'frames': frames, 'depth': _depth, 'elapsedUs': elapsed, 'setupUs': setupUs, 'samples': samples})}',
    );
  }
  await stdout.flush();
  backend.host.releaseBuffer(views.first.buffer);
  for (final texture in colors) {
    backend.host.releaseTexture(texture);
  }
}
