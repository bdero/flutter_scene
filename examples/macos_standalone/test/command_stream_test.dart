@TestOn('mac-os')
library;

import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:scene_core/gpu_backend.dart' as gpu;
import 'package:scene_metal/scene_metal.dart';
import 'package:test/test.dart';
import 'package:vector_math/vector_math.dart';

void main() {
  late Directory temp;
  late String library;
  setUpAll(() async {
    temp = await Directory.systemTemp.createTemp('scene_commands');
    library = '${temp.path}/stream.dylib';
    final result = await Process.run('xcrun', [
      'clang++',
      '-std=c++17',
      '-fobjc-arc',
      '-dynamiclib',
      '-O3',
      '-framework',
      'Foundation',
      '-framework',
      'Metal',
      '../../packages/scene_metal/native/command_stream.mm',
      '-o',
      library,
    ]);
    if (result.exitCode != 0) fail(result.stderr.toString());
  });
  tearDownAll(() => temp.delete(recursive: true));

  for (final cache in [true, false]) {
    group('binding cache $cache', () {
      late MetalBackend backend;
      late gpu.GpuContext context;
      late gpu.RenderPipeline pipeline;
      late gpu.Texture color;
      late gpu.BufferView vertices, small, large;
      late List<gpu.BufferView> views;

      setUp(() async {
        backend = installMetal(
          root: Directory.current,
          engine: Directory('../../packages/scene3d'),
          optimizations: [if (cache) MetalOptimization.bindings],
        );
        await backend.initialize();
        context = backend.context;
        final shaders = await backend.loadShaderLibraryFromBytesAsync(
          ByteData.sublistView(
            await File(
              '../stress_bench/assets/instanced.shaderbundle',
            ).readAsBytes(),
          ),
        );
        pipeline = context.createRenderPipeline(
          shaders['DrawVertex']!,
          shaders['DrawFragment']!,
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
        color = context.createTexture(
          .devicePrivate,
          4,
          1,
          format: .r8g8b8a8UNormInt,
        );
        addTearDown(() => backend.host.releaseTexture(color));
        gpu.BufferView upload(TypedData data, {int offset = 0}) {
          final buffer = context.createDeviceBufferWithCopy(
            ByteData.sublistView(data),
          );
          addTearDown(() => backend.host.releaseBuffer(buffer));
          return gpu.BufferView(
            buffer,
            offsetInBytes: offset,
            lengthInBytes: data.lengthInBytes - offset,
          );
        }

        vertices = upload(
          Float32List.fromList([
            for (final value in [0.0, .25, .5, 1.0]) ...[
              -1,
              -1,
              value,
              0,
              3,
              -1,
              value,
              0,
              -1,
              3,
              value,
              0,
            ],
          ]),
        );
        small = upload(Uint16List.fromList([0, 0, 0, 1, 2]), offset: 4);
        large = upload(Uint32List.fromList([0, 0, 1, 2]), offset: 4);
        views = List.generate(
          4,
          (i) => gpu.BufferView(
            vertices.buffer,
            offsetInBytes: 48 * i,
            lengthInBytes: 48,
          ),
        );
      });

      gpu.RenderPass begin(gpu.CommandBuffer commands) =>
          commands.createRenderPass(
            gpu.RenderTarget.singleColor(
              gpu.ColorAttachment(texture: color, clearValue: Vector4.zero()),
            ),
          )..bindPipeline(pipeline);

      test(
        'mixed draws survive packet boundaries and scissor changes',
        () async {
          for (final capacity in [1, 16]) {
            final stream = MetalCommandStream.open(library, capacity: capacity);
            addTearDown(stream.dispose);
            final commands = context.createCommandBuffer();
            final pass = begin(commands);
            void column(int x) {
              pass.setScissor(gpu.Scissor(x: x, width: 1, height: 1));
              pass.bindVertexBuffer(views[x]);
            }

            final stats = stream.encode(pass, () {
              expect(stream.dispose, throwsStateError);
              expect(() => stream.encode(pass, () {}), throwsStateError);
              expect(() => commands.submit(), throwsStateError);
              column(0);
              pass.draw(3);
              column(1);
              pass.bindIndexBuffer(small, .int16);
              pass.drawIndexed(3, instanceCount: 2);
              column(2);
              pass.bindIndexBuffer(large, .int32);
              pass.drawIndexed(3);
            });
            expect(stats.calls, capacity == 1 ? 6 : 3);
            // Return to the ordinary encoder and its binding cache on this pass.
            column(3);
            pass.draw(3);
            final done = Completer<gpu.CompletionStatus>();
            commands.submit(completionCallback: done.complete);
            expect(await done.future, gpu.CompletionStatus.successful);
            expect(() => stream.encode(pass, () {}), throwsStateError);
            expect(await backend.readTextureAsync(color), [
              255,
              0,
              0,
              255,
              255,
              64,
              0,
              255,
              255,
              128,
              0,
              255,
              255,
              255,
              0,
              255,
            ]);
          }
        },
      );

      test(
        'vertex batches replay across passes and restore the binding cache',
        () async {
          // A replay must begin with a full binding on each new encoder,
          // preserve other pass state and leave the last offset in the cache.
          final batch = MetalVertexBatch.open(
            library,
            pipeline: pipeline,
            capacity: 3,
            vertexCount: 3,
          );
          addTearDown(batch.dispose);
          expect(() => batch.addRange(views.first, 2), throwsArgumentError);
          expect(() => batch.addRange(vertices, 0), throwsRangeError);
          batch.add(views[1]);
          expect(() => batch.add(large), throwsArgumentError);
          batch.addRange(
            gpu.BufferView(
              vertices.buffer,
              offsetInBytes: 96,
              lengthInBytes: 96,
            ),
            2,
          );
          expect(batch.length, 3);
          expect(() => batch.add(views.first), throwsRangeError);

          for (var frame = 0; frame < 2; frame++) {
            final commands = context.createCommandBuffer();
            final pass = begin(commands);
            pass.setPrimitiveType(.line);
            expect(() => batch.execute(pass), throwsStateError);
            pass.setPrimitiveType(.triangle);
            void select(int x) =>
                pass.setScissor(gpu.Scissor(x: x, width: 1, height: 1));

            select(0);
            expect(batch.execute(pass).calls, 1);
            select(1);
            pass.bindVertexBuffer(views[1]);
            pass.draw(3);
            select(2);
            expect(batch.execute(pass).calls, 1);
            select(3);
            // The second batch changed the offset. A stale cache would skip this.
            pass.bindVertexBuffer(views[1]);
            pass.draw(3);

            final done = Completer<gpu.CompletionStatus>();
            commands.submit(completionCallback: done.complete);
            expect(await done.future, gpu.CompletionStatus.successful);
            expect(() => batch.execute(pass), throwsStateError);
            expect(await backend.readTextureAsync(color), [
              255,
              255,
              0,
              255,
              255,
              64,
              0,
              255,
              255,
              255,
              0,
              255,
              255,
              64,
              0,
              255,
            ]);
          }

          final rewritten = context.createCommandBuffer();
          final fresh = begin(rewritten);
          batch.clear();
          expect(batch.execute(fresh).calls, 0);
          batch.add(views[2]);
          batch.execute(fresh);
          final completion = Completer<gpu.CompletionStatus>();
          rewritten.submit(completionCallback: completion.complete);
          expect(await completion.future, gpu.CompletionStatus.successful);
          expect(await backend.readTextureAsync(color), [
            for (var i = 0; i < 4; i++) ...[255, 128, 0, 255],
          ]);

          backend.host.releaseBuffer(vertices.buffer);
          final closed = context.createCommandBuffer();
          final finalPass = begin(closed);
          expect(() => batch.execute(finalPass), throwsStateError);
          batch.dispose();
          expect(() => batch.add(views.first), throwsStateError);
          expect(() => batch.execute(finalPass), throwsStateError);
          final end = Completer<gpu.CompletionStatus>();
          closed.submit(completionCallback: end.complete);
          expect(await end.future, gpu.CompletionStatus.successful);
        },
      );

      test(
        'automatic stream drains each pass and reports every draw',
        () async {
          final stream = MetalCommandStream.open(library, capacity: 3);
          addTearDown(stream.dispose);
          final done = Completer<gpu.CompletionStatus>();
          final timed = backend.timeGpuWork(
            () => stream.encodePasses(backend, () {
              final commands = context.createCommandBuffer();
              final first = begin(commands);
              expect(MetalVertexBatch.pipelineOf(first), same(pipeline));
              first.bindVertexBuffer(views.first);
              first.draw(3);
              first.bindIndexBuffer(small, .int16);
              first.drawIndexed(3);
              final second = begin(commands);
              second.bindVertexBuffer(views[1]);
              second.draw(3);
              second.bindVertexBuffer(views[2]);
              second.draw(3);
              commands.submit(completionCallback: done.complete);
            }),
          );
          expect(await done.future, gpu.CompletionStatus.successful);
          final metrics = timed.timing.metrics;
          expect(metrics['directDraws'], 3);
          expect(metrics['indexedDraws'], 1);
          expect(metrics['maxDirectPerPass'], 2);
          expect(metrics['packetDraws'], 4);
          expect(metrics['packetCalls'], greaterThanOrEqualTo(2));
          expect(await backend.readTextureAsync(color), [
            for (var i = 0; i < 4; i++) ...[255, 128, 0, 255],
          ]);
        },
      );

      test(
        'automatic stream rejects overlapping passes and unwinds on failure',
        () async {
          final stream = MetalCommandStream.open(library);
          addTearDown(stream.dispose);
          final unfinished = context.createCommandBuffer();
          expect(
            () => stream.encodePasses(backend, () {
              final pass = begin(unfinished);
              expect(stream.dispose, throwsStateError);
              expect(
                () => stream.encodePasses(backend, () {}),
                throwsStateError,
              );
              expect(
                () => begin(context.createCommandBuffer()),
                throwsStateError,
              );
              pass.bindVertexBuffer(views.first);
              pass.draw(3);
            }),
            throwsStateError,
          );
          expect(() => unfinished.submit(), throwsStateError);
          // The stream and backend must both be reusable after the error.
          final done = Completer<gpu.CompletionStatus>();
          stream.encodePasses(backend, () {
            final recovered = context.createCommandBuffer();
            final pass = begin(recovered);
            pass.bindVertexBuffer(views.last);
            pass.draw(3);
            recovered.submit(completionCallback: done.complete);
          });
          expect(await done.future, gpu.CompletionStatus.successful);
          expect(await backend.readTextureAsync(color), [
            for (var i = 0; i < 4; i++) ...[255, 255, 0, 255],
          ]);
        },
      );

      test('a failed stream prevents partial submission', () {
        final stream = MetalCommandStream.open(library);
        addTearDown(stream.dispose);
        final rejected = context.createCommandBuffer();
        final bad = begin(rejected);
        expect(
          () => stream.encode(bad, () {
            bad.bindIndexBuffer(small, .int16);
            bad.drawIndexed(4);
          }),
          throwsArgumentError,
        );
        expect(() => rejected.submit(), throwsStateError);
        final next = begin(context.createCommandBuffer());
        expect(
          () => stream.encode(next, () {
            next.bindVertexBuffer(views.first);
            backend.host.releaseBuffer(vertices.buffer);
          }),
          throwsStateError,
        );
        stream.dispose();
        expect(() => stream.encode(next, () {}), throwsStateError);
      });
    });
  }
}
