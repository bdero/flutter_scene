part of '../scene_metal.dart';

// Convert packed indexed draws to native Metal indirect commands. The
// kernel writes MTLIndirectCommandBufferExecutionRange on the same queue.
// Inactive slots may retain old commands, but are never in the new range.
const _drawSource = r'''
#include <metal_stdlib>
#include <metal_command_buffer>
using namespace metal;
struct Commands { command_buffer list [[id(0)]]; };
struct Draw {
  uint indexCount, instanceCount, firstIndex;
  int baseVertex;
  uint firstInstance;
};
kernel void prepare_draws(constant Commands& commands [[buffer(0)]],
    device const Draw* draws [[buffer(1)]],
    device const uint* indices [[buffer(2)]],
    device const uint& count [[buffer(3)]],
    constant uint2& limits [[buffer(4)]],
    device uint2& range [[buffer(5)]],
    uint i [[thread_position_in_grid]]) {
  uint n = min(count, limits.x);
  if (i == 0) range = uint2(0, n);
  if (i >= n) return;
  render_command command(commands.list, i);
  command.reset();
  Draw d = draws[i];
  if (!d.instanceCount || !d.indexCount || d.firstIndex >= limits.y ||
      d.indexCount > limits.y - d.firstIndex) return;
  command.draw_indexed_primitives(primitive_type::triangle, d.indexCount,
      indices + d.firstIndex, d.instanceCount, d.baseVertex, d.firstInstance);
}
''';

final class _DrawKernel {
  _DrawKernel(MTLDevice device) {
    final function =
        device
            .makeLibrary(source: _drawSource)
            ?.makeFunction(name: 'prepare_draws') ??
        (throw StateError('Cannot compile prepare_draws'));
    pipeline =
        device.makeComputePipelineState(function: function) ??
        (throw StateError('Cannot build indirect command pipeline'));
    encoder = function.makeArgumentEncoder(bufferIndex: 0);
  }
  late final MTLComputePipelineState pipeline;
  late final MTLArgumentEncoder encoder;
}

final class _DrawResources {
  _DrawResources(MTLDevice device, IndexedDrawList list, _DrawKernel kernel) {
    final icb =
        device.makeIndirectCommandBuffer(
          descriptor: MTLIndirectCommandBufferDescriptor(
            commandTypes: .drawIndexed,
            inheritBuffers: true,
            inheritPipelineState: true,
            maxVertexBufferBindCount: 0,
            maxFragmentBufferBindCount: 0,
          ),
          maxCommandCount: list.capacity,
          options: .storageModePrivate,
        ) ??
        (throw StateError('Cannot allocate indirect command buffer'));
    commands = icb;
    final encoder = kernel.encoder;
    arguments = _Buffer(device, .hostVisible, encoder.encodedLength).native;
    encoder
      ..setArgumentBuffer(arguments, offset: 0)
      ..setIndirectCommandBuffer(icb, index: 0);
    final config = _Buffer(device, .hostVisible, 8);
    config.overwrite(
      ByteData.sublistView(
        Uint32List.fromList([list.capacity, list.indices.lengthInBytes ~/ 4]),
      ),
    );
    limits = config.native;
    range = _Buffer(device, .devicePrivate, 8).native;
  }
  late final MTLIndirectCommandBuffer commands;
  late final MTLBuffer arguments, limits, range;
}

final class _MultiDraw extends GpuIndexedMultiDraw {
  _MultiDraw(this.context, this.list, this.kernel)
    : _resources = _DrawResources(context.device, list, kernel);

  final _Context context;
  final IndexedDrawList list;
  final _DrawKernel kernel;
  _DrawResources? _resources;
  _DrawResources get resources =>
      _resources ?? (throw StateError('Disposed draw list'));
  bool _ready = false;

  @override
  void prepare(CommandBuffer commands) {
    final submission = commands as _Commands;
    submission.checkOpen();
    if (submission.context != context) throw StateError('Wrong command queue');
    final r = resources;
    final records = _view(list.arguments, alignment: 4);
    final indices = _view(list.indices, alignment: 4);
    final count = list.count;
    final countBuffer = count == null ? r.limits : _view(count, alignment: 4);
    submission.endPass();
    final encoder = submission.cmd.makeComputeCommandEncoder()!;
    encoder
      ..setComputePipelineState(kernel.pipeline)
      ..useResource(r.commands, usage: .write)
      ..setBuffer(r.arguments, offset: 0, index: 0)
      ..setBuffer(records, offset: list.arguments.offsetInBytes, index: 1)
      ..setBuffer(indices, offset: list.indices.offsetInBytes, index: 2)
      ..setBuffer(countBuffer, offset: count?.offsetInBytes ?? 0, index: 3)
      ..setBuffer(r.limits, offset: 0, index: 4)
      ..setBuffer(r.range, offset: 0, index: 5)
      ..dispatchThreadgroups(
        MTLSizeMake((list.capacity + 63) ~/ 64, 1, 1),
        threadsPerThreadgroup: MTLSizeMake(64, 1, 1),
      )
      ..endEncoding();
    submission._hasWork = true;
    _ready = true;
  }

  @override
  void execute(RenderPass pass) {
    final render = pass as _Pass;
    final r = resources;
    if (!_ready || render.context != context) {
      throw StateError('Prepare on the render queue first');
    }
    if (render.primitive != MTLPrimitiveType.triangle) {
      throw UnsupportedError('Only indexed triangle lists are supported');
    }
    final indices = _view(list.indices, alignment: 4);
    render._prepare(indirectCommands: true);
    render.encoder
      ..useResource(indices, usage: .read)
      ..executeCommandsInBufferWithOffset(
        r.commands,
        indirectBuffer: r.range,
        offset: 0,
      );
  }

  @override
  void dispose() {
    _resources = null;
  }
}
