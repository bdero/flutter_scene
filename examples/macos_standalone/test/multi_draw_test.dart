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
  test(
    'counted Metal draws honor offsets, clamp and discard stale commands',
    () async {
      final backend = installMetal(
        optimizations: MetalOptimization.values,
        root: Directory.current,
        engine: Directory('../../packages/scene3d'),
      );
      await backend.initialize();
      if (!backend.supportsIndexedMultiDraw) {
        markTestSkipped('Requires Apple silicon');
        return;
      }
      final context = backend.context;
      final library = await backend.loadShaderLibraryFromBytesAsync(
        ByteData.sublistView(
          await File(
            '../stress_bench/assets/instanced.shaderbundle',
          ).readAsBytes(),
        ),
      );
      final pipeline = context.createRenderPipeline(
        library['Skyline']!,
        library['Facade']!,
        vertexLayout: const gpu.VertexLayout(
          buffers: [
            gpu.VertexBuffer(
              strideInBytes: 16,
              attributes: [
                gpu.VertexAttribute(name: 'position', format: .float32x4),
              ],
            ),
            gpu.VertexBuffer(
              strideInBytes: 16,
              stepMode: .instance,
              attributes: [
                gpu.VertexAttribute(name: 'instanceData', format: .float32x4),
              ],
            ),
          ],
        ),
      );
      final color = context.createTexture(
        .devicePrivate,
        32,
        16,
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

      final camera = upload(
        Float32List(48)..setAll(0, Matrix4.identity().storage),
      );
      final palette = upload(
        Float32List(128)..setAll(0, [1, 0, 0, 0, 0, 1, 0, 0]),
      );
      final vertices = upload(
        Float32List.fromList([-.4, -.8, .5, 1, .4, -.8, .5, 1, 0, .8, .5, 1]),
      );
      final instances = upload(
        Float32List.fromList([-.5, 0, 1, 0, .5, 0, 1, 1]),
      );
      final indices = upload(
        Uint32List.fromList([99, 0, 1, 2, 1, 2, 3]),
        offset: 4,
      );
      final records = upload(
        Int32List.fromList([99, 3, 1, 0, 0, 0, 3, 1, 3, -1, 1]),
        offset: 4,
      );
      final count = upload(Uint32List.fromList([99, 0]), offset: 4);
      final batch = backend.createIndexedMultiDraw(
        gpu.IndexedDrawList(indices: indices, arguments: records, count: count),
      );
      addTearDown(batch.dispose);

      Future<List<int>> render(int n) async {
        expect(
          count.buffer.overwrite(
            ByteData(4)..setUint32(0, n, Endian.host),
            destinationOffsetInBytes: 4,
          ),
          isTrue,
        );
        final commands = context.createCommandBuffer();
        batch.prepare(commands);
        final pass =
            commands.createRenderPass(
                gpu.RenderTarget.singleColor(
                  gpu.ColorAttachment(
                    texture: color,
                    clearValue: Vector4.zero(),
                  ),
                ),
              )
              ..bindPipeline(pipeline)
              ..bindUniform(
                pipeline.vertexShader.getUniformSlot('Camera'),
                camera,
              )
              ..bindUniform(
                pipeline.vertexShader.getUniformSlot('Palette'),
                palette,
              )
              ..bindVertexBuffer(vertices)
              ..bindVertexBuffer(instances, slot: 1);
        batch.execute(pass);
        final done = Completer<gpu.CompletionStatus>();
        commands.submit(completionCallback: done.complete);
        expect(await done.future, gpu.CompletionStatus.successful);
        final pixels = await backend.readTextureAsync(color);
        return [pixels[(32 * 8 + 8) * 4], pixels[(32 * 8 + 24) * 4 + 1]];
      }

      expect(await render(99), [255, 255]);
      expect(await render(1), [255, 0]);
      expect(await render(0), [0, 0]);
      expect(await render(2), [255, 255]);
    },
  );
}
