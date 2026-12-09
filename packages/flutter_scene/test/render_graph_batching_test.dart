// Covers RenderGraph command-buffer batching gating via
// GpuBackend.supportsMultiPassCommandBuffers.

import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
// ignore: implementation_imports
import 'package:scene_core/src/gpu/gpu.dart' as gpu;
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/frame_transients.dart';
// ignore: implementation_imports
import 'package:scene_world_3d/src/render/render_graph.dart';

class _ThrowingWriter implements TransientWriter {
  @override
  gpu.BufferView emplace(ByteData bytes) =>
      throw UnimplementedError('not used by these passes');
}

class _FakePass extends RenderGraphPass {
  _FakePass(this.name, this.body);

  @override
  final String name;
  final void Function(RenderGraphContext context) body;

  @override
  void execute(RenderGraphContext context) => body(context);
}

final class _FakeCommandBuffer extends gpu.CommandBuffer {
  _FakeCommandBuffer(this.onSubmit);

  final void Function(_FakeCommandBuffer) onSubmit;
  int submitCount = 0;

  @override
  void submit({gpu.CompletionCallback? completionCallback}) {
    submitCount++;
    onSubmit(this);
    completionCallback?.call(gpu.CompletionStatus.successful);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeGpuContext extends gpu.GpuContext {
  final List<_FakeCommandBuffer> created = [];
  final List<_FakeCommandBuffer> submitted = [];

  @override
  gpu.CommandBuffer createCommandBuffer() {
    final buffer = _FakeCommandBuffer(submitted.add);
    created.add(buffer);
    return buffer;
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

final class _FakeGpuBackend extends gpu.GpuBackend {
  _FakeGpuBackend(
    this.context, {
    required this.supportsMultiPassCommandBuffers,
  });

  @override
  final _FakeGpuContext context;

  @override
  final bool supportsMultiPassCommandBuffers;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

void main() {
  test('submits a separate command buffer per pass when '
      'supportsMultiPassCommandBuffers is false', () {
    final ctx = _FakeGpuContext();
    gpu.installGpuBackend(
      _FakeGpuBackend(ctx, supportsMultiPassCommandBuffers: false),
    );

    final seen = <gpu.CommandBuffer>[];
    final graph = RenderGraph()
      ..addPass(
        _FakePass('first', (context) {
          final cmd = context.beginCommandBuffer();
          seen.add(cmd);
          context.finishCommandBuffer(cmd);
        }),
      )
      ..addPass(
        _FakePass('second', (context) {
          final cmd = context.beginCommandBuffer();
          seen.add(cmd);
          context.finishCommandBuffer(cmd);
        }),
      );

    graph.execute(
      transientsBuffer: _ThrowingWriter(),
      texturePool: TransientTexturePool(),
    );

    expect(ctx.created.length, 2);
    expect(ctx.submitted.length, 2);
    expect(identical(seen[0], seen[1]), isFalse);
  });

  test('batches passes into one shared command buffer when '
      'supportsMultiPassCommandBuffers is true', () {
    final ctx = _FakeGpuContext();
    gpu.installGpuBackend(
      _FakeGpuBackend(ctx, supportsMultiPassCommandBuffers: true),
    );

    final seen = <gpu.CommandBuffer>[];
    final graph = RenderGraph()
      ..addPass(
        _FakePass('first', (context) {
          final cmd = context.beginCommandBuffer();
          seen.add(cmd);
          context.finishCommandBuffer(cmd);
        }),
      )
      ..addPass(
        _FakePass('second', (context) {
          final cmd = context.beginCommandBuffer();
          seen.add(cmd);
          context.finishCommandBuffer(cmd);
        }),
      );

    graph.execute(
      transientsBuffer: _ThrowingWriter(),
      texturePool: TransientTexturePool(),
    );

    expect(ctx.created.length, 1);
    expect(ctx.submitted.length, 1);
    expect(identical(seen[0], seen[1]), isTrue);
  });
}
