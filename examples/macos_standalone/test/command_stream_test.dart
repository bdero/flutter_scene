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
    test(
      'mixed draws survive packet boundaries and scissor changes (cache $cache)',
      () async {
        final backend = installMetal(
          root: Directory.current,
          engine: Directory('../../packages/scene3d'),
          optimizations: [if (cache) MetalOptimization.bindings],
        );
        await backend.initialize();
        final context = backend.context;
        final shaders = await backend.loadShaderLibraryFromBytesAsync(
          ByteData.sublistView(
            await File(
              '../stress_bench/assets/instanced.shaderbundle',
            ).readAsBytes(),
          ),
        );
        final pipeline = context.createRenderPipeline(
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
        final color = context.createTexture(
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

        final vertices = upload(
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
        final small = upload(Uint16List.fromList([0, 0, 0, 1, 2]), offset: 4);
        final large = upload(Uint32List.fromList([0, 0, 1, 2]), offset: 4);
        final views = List.generate(
          4,
          (i) => gpu.BufferView(
            vertices.buffer,
            offsetInBytes: 48 * i,
            lengthInBytes: 48,
          ),
        );
        gpu.RenderPass begin(gpu.CommandBuffer commands) =>
            commands.createRenderPass(
              gpu.RenderTarget.singleColor(
                gpu.ColorAttachment(texture: color, clearValue: Vector4.zero()),
              ),
            )..bindPipeline(pipeline);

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
      },
    );
  }
}
